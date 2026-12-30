---
title: "Scheduler and services"
description: "How eco runs Elm's tasks, processes, effect managers and ports natively: an event loop on one thread that owns the heap, with timers, HTTP and child processes waiting on worker threads that only ever see plain data."
section: "The runtime"
sectionOrder: 4
order: 7
---

When an Elm program calls `Process.sleep 500`, something has to wait half a second without stopping every other task. In eco that wait happens on a timer thread, but the timer thread never sees an Elm value: it holds a deadline and a 64-bit token, and nothing else. Only the eco thread touches the heap. This article follows that one sleep through the scheduler, then shows that HTTP, child processes, sockets and ports all work the same way.

> **Background**
>
> - [eco thread](/docs/glossary#eco-thread): the one thread that runs Elm code and owns the heap.
> - [Mutator](/docs/glossary#mutator): the code that allocates and builds objects, as opposed to the collector. eco has one per heap.
> - [Kernel](/docs/glossary#kernel): a built-in function implemented in C++ rather than in Elm, such as `Process.sleep`.
> - A *task* is a description of work; a *process* is a task that is running.

## Why only one thread touches the heap

eco's [garbage collector](/docs/garbage-collector) allows one mutator per heap, and it needs no write barrier because no object changes once the program can see it. A second thread that ran Elm code, or a worker that allocated its own result, would break both assumptions: an allocation on the worker could trigger a collection that moves an object the eco thread is reading.

The scheduler is therefore an event loop on the eco thread, and every service that blocks has the same shape. A plain request goes in, a token comes out, and all heap work happens later, back on the eco thread. Timers show what goes wrong otherwise. A thread per sleep that resumed the Elm task from its own thread would allocate off the eco thread and corrupt the collector's state.

## Tasks and processes are heap values

A task is an ordinary heap object with the six constructors of elm/core's scheduler. `Succeed` and `Fail` carry a result. `AndThen` and `OnError` carry a callback and the inner task to run first. `Binding` carries the callback that does real work, such as starting a timer. `Receive` waits for a message. A process is a running task: an id, a root task, a stack of pending callbacks and a mailbox.

We keep both as Elm heap values because that follows elm/core closely. In our view a scheduler built from reference-counted C++ objects would fight the collector and drift from elm/core's behaviour.

A process is never changed in place. Each step that changes its root, stack or mailbox allocates a fresh process with the same id, and the scheduler keeps a table from id to the latest version. The reason is the collector again. A long-lived process sits in the old generation, and the task written into it is usually brand new. Writing a young pointer into an old object is exactly what the barrier-free collector cannot see. Replacing the process costs one allocation per step, and it means that anything that must find a process later (a kill, a message an effect manager sends itself) holds its id, not a pointer to it. Ids are full 64-bit words from a counter that never wraps, and a process's entry leaves the table when it finishes.

## Following one sleep

Take this program fragment:

```elm
Process.sleep 500
    |> Task.andThen (\_ -> Task.succeed "done")
```

![Process.sleep round trip between the eco thread and the timer thread](/images/docs/sleep-sequence.svg)

**Step 1: the kernel builds a Binding and nothing else.** Calling `Process.sleep` does not start a timer. The C++ kernel takes the bits of the delay and wraps a body function as an asynchronous binding (comments trimmed):

```cpp
HPtr Elm_Kernel_Process_sleep(double time) {
    uint64_t bits;
    std::memcpy(&bits, &time, sizeof bits);
    return HPtr::fromBits(encode(
        Elm::Platform::makeAsyncBindingRaw<sleepBindingBody>(bits, Elm::PK_Float)));
}
```

`makeAsyncBindingRaw` allocates a closure that captures the delay as a raw float, marked as one so that the collector does not take it for a pointer, and returns a `Binding` task holding that closure. This is the rule for every kernel that returns a task: building it does no input or output. A task is a value; it may be built and never run, or run many times. The [Kernels](/docs/kernels) article gives the reasons in full.

**Step 2: the scheduler steps the process and reaches the Binding.** The `AndThen` is pushed onto the process's stack first. When the scheduler then finds the `Binding` at the root, it allocates a *resume closure* that captures the current snapshot of the process, and calls the binding's callback with it. The process stops there, waiting. The kill handle that the callback returns goes into a copy of the `Binding` made for this run, never into the task itself, because the same task may be running somewhere else at the same time.

**Step 3: the body parks the resume closure and hands the timer a token.** This is the sleep's body, run on the eco thread (comments trimmed):

```cpp
static HPointer sleepBindingBody(uint64_t bits, HPointer resume) {
    double millis;
    std::memcpy(&millis, &bits, sizeof millis);

    uint64_t resumeToken = Elm::Platform::Scheduler::instance().parkResume(
        resume, Elm::Platform::HoldKind::Task, "Process.sleep");
    Elm::Platform::TimerService::instance().schedule(
        Elm::Platform::TimerService::sanitizeDelayMs(millis), resumeToken);

    HPointer kill = Elm::alloc::allocClosureK(&sleepKillEval, /*max_values=*/2, Elm::PK_Boxed);
    void* p = Allocator::resolveFast(kill);
    Elm::alloc::closureCapture(p, Elm::alloc::unboxedInt(static_cast<int64_t>(resumeToken)),
                               Elm::PK_Int);
    return kill;
}
```

`parkResume` does two things in one call. It stores the resume closure in the scheduler's table of pending resumes, which the collector scans as a root, and returns a fresh token for it. And it takes a *hold*, which keeps the program alive while the sleep is outstanding (more on holds below). The timer receives only the delay and the token; a delay that is not a sensible number, such as infinity, becomes one millisecond, as it does in Node. The body returns a kill handle, a small closure that captures the token, so that `Process.kill` can cancel the sleep.

**Step 4: the timer thread fires the token.** The timer service keeps deadlines in order. Its thread waits until the earliest one passes, removes it, pushes the token onto a queue of fired tokens and wakes the event loop:

```cpp
{
    std::lock_guard<std::mutex> rlk(readyMutex_);
    readyTokens_.push(token);
}
Scheduler::instance().notifyWorkAvailableFromAsync();
```

That is the only thing the timer thread ever does to the scheduler. It never sees a pointer.

**Step 5: the eco thread turns the token back into Elm.** Each turn of the event loop collects finished outside work. For timers (trimmed):

```cpp
while (TimerService::instance().tryPopReadyToken(token)) {
    HPointer resumeClosure = takePendingResume(token);
    if (alloc::isNil(resumeClosure)) {
        releaseHold(token);
        continue;
    }
    HPointer succeedTask = listNil();
    {
        StackRootGuard guard(&resumeClosure, &succeedTask);
        succeedTask = taskSucceed(unit());
        callClosure1(resumeClosure, succeedTask);
    }
    releaseHold(token);   // after the resume is published
}
```

The token finds the resume closure, which may have moved since step 3; the table always holds its current address. The loop builds `Succeed ()` and calls the closure. The resume closure builds a new process from the snapshot it captured, with `Succeed ()` as its root, and puts it on the run queue. Only then is the hold released, so there is no moment at which the program looks idle while the result is still in flight.

**Step 6: the process runs on.** The next drain of the run queue steps the new process. It finds `Succeed ()`, pops the `AndThen` frame, and calls `\_ -> Task.succeed "done"`.

If the sleep is killed instead, the kill handle withdraws the pending resume and cancels the timer. It releases the hold only if the timer had not yet fired; if it had, step 5 finds no resume closure and does the release. Either way the hold is released exactly once.

## The event loop

The loop has the familiar shape of libuv or Node's event loop. Putting a process on the run queue never runs it: enqueuing takes a lock, pushes and wakes the loop. The loop repeats three steps:

1. Drain the run queue, stepping processes until it is empty.
2. Collect finished outside work: fired timers as above, then every other registered source.
3. Wait or exit. If nothing is queued, no holds remain and no source has anything ready, the program is finished. Otherwise sleep until a process is queued, a token fires, a source has results, or the last hold is released.

Just before it exits, the loop gives code that asked for it a last chance to act. The [system libraries](/docs/system-libraries) use this to tell a program that it has gone idle.

The run queue, the latest-process table and the pending resumes live in C++ containers the collector cannot otherwise see, so the scheduler registers one scanner that visits them all.

## A failure nobody handles

A process whose task fails, with no handler left on its stack, ends there. Nothing else stops: the other processes run on and the exit status is unchanged. Take a program that spawns `Task.fail "lost"`, sleeps for a moment and then writes a line:

```text
[eco-runtime] unhandled top-level Task.fail (no surrounding Task.onError) — failure value dropped
still here
```

Elm's own scheduler ends such a process in silence, and a program that works under Elm has to work under eco, so we do not make the failure fatal. We do print the line, to stderr, because an error that vanishes without a trace is hard to find.

## Holds: why a program is still running

An Elm worker has no obvious end. eco's rule is that a program runs exactly while it is waiting for something it asked for. Each such wait takes one hold, and the scheduler's count of holds changes only through one small interface. A task in flight holds the program, and so does a subscription to a timer. A listener nobody is waiting on holds nothing, and neither does a subscription to signals or to an incoming port: those sources exist whether or not the program is doing anything, so counting them would keep it running for ever.

We prefer this to deciding liveness resource by resource, with counters spread through the code. Such counts disagree about lifetimes and cancellation, and a program that never exits has no way to say why. With one interface, debug builds abort on a release of an unknown hold or a second release of the same one, and a diagnostic report lists the holds still open by the code that took them.

## Workers and other sources

Three services in the runtime own worker threads, and each follows the sleep's shape: plain data in, a token out, a mutex-guarded queue back.

- The **timer service** described above.
- The **HTTP service** runs one worker thread that performs requests in turn through libcurl. A request therefore waits behind the one that is running.
- The **wait service** blocks one thread per running child process until that child exits. A single thread waiting for *any* child would be cheaper, but it would also collect the exit status of children that somebody else started, such as a host program that eco is embedded in.

Anything else joins the loop by registering a pair of functions: a drain that does the heap work on the eco thread, and a readiness test the loop's wait reads. The [System libraries](/docs/system-libraries)' sockets, signals and file watches, and the queue of port messages from a host program, all join this way, so the loop knows nothing about any of them.

## Effect managers and ports

An effect manager turns commands and subscriptions into work: Time, Http, Task and Random from elm/*, the system library's managers, and one pseudo-manager per port. After each `update`, eco gathers the commands and subscriptions, hands each leaf to its manager, and runs every manager's handler, even one with nothing to do, so that a manager whose subscription list became empty can drop its timers. (The manager for Random is in the source, but a nightly bundle may lack it. There, `Random.generate` does nothing and gives no message, while `Random.step` works.) This dispatch finishes inside the same drain that ran the update. That matters for holds: every hold a new subscription takes exists before the run queue can empty, so the loop never sees a false moment with nothing to do.

A port is a manager keyed by its name, as in elm/core's JavaScript. When eco is embedded in a host program, an outgoing port calls the host's subscribers on the eco thread, with the Elm value itself rather than a JSON encoding of it. The host may send an incoming value from any thread: the value goes into a queue under a hold, and the eco thread copies it into the heap and delivers it. [Ports and embedding](/docs/ports-and-embedding) describes both directions.

## Start-up and child processes

An executable, a library inside a host, a program under [`eco run`](/docs/eco-run) and a test all start through the same function. It does no Elm work itself. It starts one thread with a 64 MB stack, and that thread becomes the eco thread: it sets up the heap, tells the collector how to read compiled stack frames, registers the elm/* managers and calls the compiled program, which ends in the event loop. The order lives in one place because a step out of order fails silently, at some later collection. The stack is large because compiled Elm recurses deeply, most of all when the compiler compiles itself; the size matches what the JavaScript build gets under Node.

Child processes are started with a spawn call, never a fork. A fork would copy the whole eco heap and the collector's helper threads' state, only to throw it away when the child starts its program.

> **Designs we didn't use.** We rejected parallel Elm by locking the stepper, so that several threads share one heap, because the collector and every service assume one mutator per heap. A heap per thread is the direction we would take instead. It is not built.

## Further reading

- [The runtime](/docs/runtime) — the threads in a running program and how work leaves and re-enters the eco thread.
- [The garbage collector](/docs/garbage-collector) — why one mutator and frozen objects mean no write barrier.
- [Ports and embedding](/docs/ports-and-embedding) — how a host program exchanges values with this event loop.
- [Kernels](/docs/kernels) — why a kernel that returns a task does nothing until the scheduler steps it.
- [System libraries](/docs/system-libraries) — the reactor and worker pool that join this event loop.
- The full design document: [Scheduler and services theory](https://github.com/eco-lang/eco-compiler/blob/master/design_docs/theory/runtime/scheduler-and-services.md)
- Source: [`runtime/src/platform`](https://github.com/eco-lang/eco-compiler/tree/master/runtime/src/platform)
