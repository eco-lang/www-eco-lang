---
title: "Running without building"
description: "How eco run starts a program before most of it has been compiled, by making machine code for each function at its first call and compiling the busy ones again with full optimisation."
section: "The backend"
sectionOrder: 3
order: 4
---

A program normally calls only some of its functions. `eco run` takes advantage of that: it starts the program with almost none of it compiled, and makes the machine code for a function when the program first calls it. There is no interpreter. Every function runs as native code, made by the same steps as `eco make` uses. The first version is made quickly and runs slowly, and the few functions that turn out to be busy are compiled again with full optimisation while the program runs.

> **Background**
>
> - [JIT and AOT](/docs/glossary#jit-and-aot) — compiling in memory and running at once, versus writing a binary to disk.
> - [Tiering](/docs/glossary#tiering) — starting a function in quickly made code and replacing it with optimised code once it proves busy.
> - [Statepoint and stack map](/docs/glossary#statepoint-and-stack-map) — the record of where heap pointers are when the collector runs.
> - [Fragment](/docs/glossary#fragment) — the generated code of a group of functions from one source module, which a later build can use again.

## A session

This program can do two things, and its `main` asks for one of them:

```elm
type Mode
    = Count
    | Decode


tally : String -> Dict String Int
tally source =
    source
        |> String.words
        |> List.foldl (\w -> Dict.update w (\n -> Just (Maybe.withDefault 0 n + 1))) Dict.empty


decode : String -> Result D.Error (List Int)
decode source =
    D.decodeString (D.field "values" (D.list D.int)) source


run : Mode -> String -> String
run mode source =
    case mode of
        Count ->
            Debug.toString (Dict.toList (tally source))

        Decode ->
            Debug.toString (decode source)


main =
    let
        _ =
            Debug.log "result" (run Count "to be or not to be")
    in
    text "done"
```

One command compiles and runs it, and leaves no executable behind:

```text
$ eco run src/Words.elm
result: "[(\"be\",2),(\"not\",1),(\"or\",1),(\"to\",2)]"
```

On our machine that takes a little over a tenth of a second. `eco` prints nothing of its own unless compiling fails, so the output is the program's. Anything after `--` goes to the program as its arguments, and the exit status is the program's own, or 125 if the running itself failed.

The program that does the work, `eco-run`, is installed beside `eco` and can be used directly on an `.mlir` file. It will then report what it compiled (trimmed to the rows about functions):

```text
$ eco make src/Words.elm --output=words.mlir
$ eco-run --report-lowering words.mlir
  eco-run: functions                               0.00 µs      -       37
  eco-run: functions lowered after main            0.00 µs      -       18
  eco-run: functions lowered before main           0.00 µs      -        4
```

Of 37 functions, 4 were compiled before `main` started and 18 while the program ran, some of them slightly ahead of need. The other 15, the JSON decoding among them, were never compiled.

## What is put off, and what is not

Only LLVM's part of the work can wait. Some facts need the whole program: which functions can be reached, which can never trigger a collection, which constants can be folded. A function compiled without them would be different code, and slower. `eco run` therefore lowers the program as a whole first, through the same [passes](/docs/lowering-passes) as an executable, and those facts are written onto each function. After that the lowered program never changes, and any function can be compiled alone, on any thread, in any order.

LLVM's work is most of the cost, so putting that off is enough. It also keeps a promise we care about: the code you try is made by the same routine as the code you ship. JIT code differs only in a few named ways, such as how one function finds another.

## The first call

How does a function get called before it exists? Each one has a permanent *stub*, a single jump through one word of memory, its *slot*:

```text
stub i        jmp *slot_i(%rip)             the function's address for the whole run
lazy entry i  mov $i, %r11d
              jmp *resolver_cell(%rip)      what slot i holds at first
slot i        one 8-byte word               the lazy entry, then the compiled body
```

At first the slot leads to a resolver. It saves the arguments, has the function compiled and linked on another thread, stores the address of the new code in the slot, and jumps there. From then on the slot leads straight to the compiled body.

The stub is what makes this simple. By the time a function is compiled, its address may already be in closures, in the heap or in tables. That address is the stub's and it never changes, so there is nothing to find and patch. One word changes.

The program waits during a first call, which has a useful side effect. The collector runs only on the program's own thread, so no collection can happen while the arguments sit in the resolver's hands, and they need no special treatment.

Each first call is a short pause. To avoid some of them, idle threads compile functions the program is likely to need soon: the ones that the functions called so far refer to, and what those call directly. The reach is limited on purpose. Following every reference would reach nearly the whole program and spend the machine on code that never runs.

## Compiling the busy functions again

Quickly made code has a price. We ran a loop over three million numbers that finds the longest Collatz sequence, with each function compiled exactly once. Without optimisation it took a little over three seconds, and with full optimisation about half a second. For a long run, full optimisation wins easily. For a short one its pauses would dominate, and nothing says in advance which kind of run this is. No single level serves both.

eco therefore uses two. Every function starts in unoptimised code, which also counts: each call and each turn of a loop adds one to a counter. A monitor thread reads the counters every few milliseconds. When a function passes about a hundred thousand, a background thread compiles it again with full optimisation, and one store into its slot sends every later call to the new code. When eco compiles its own source this way, about one function in eight is compiled a second time, and a run with nothing cached takes roughly three quarters of the time it takes with full optimisation from the first call.

The program keeps running throughout. Three rules make that safe:

1. **Old code is never changed or freed.** A call already under way finishes in the old version, which is just as correct.
2. **New code is complete before the slot names it.** Its stack maps are registered and every processor core has been told to drop stale instructions, and the store comes last.
3. **Each stack frame belongs to one version.** The collector reads a stack that holds frames of both without knowing that there are two.

A function moves up at most once and never comes back down. The optimised code may use what the slow code observed, for example that an unknown closure is nearly always the same function, but it tests that at every call. A wrong guess costs one comparison, so there is never a reason to return to the slow version.

This second compilation is in the source, but a nightly bundle may lack it. If `eco-run --help` lists a `--tier` option, you have it. We ran the session and the timings above with a bundle that does not, where every function stays at the level it was first compiled at.

## A loop that is already running

Changing the slot does nothing for a loop that is running inside one call, and in many programs one such loop is the whole run. So the unoptimised loop also looks at a word of memory at the end of each turn. Normally the word is zero and the loop goes on. Once the function is busy and the loop has shown that it is long, a compile thread makes an optimised copy of the function that begins at the *top of the loop*, and puts its address in the word.

At the end of its next turn the loop stores the values it is carrying in a small fixed area and makes a tail call to that address. The old frame is gone before the new code starts, so the stack gets no deeper and a backtrace shows one frame.

The values have to be the loop's own, not the function's arguments. A loop can carry more than its parameters, such as a flag that says it is done or a position in a list, and restarting the function from its arguments would lose that.

> **Designs we didn't use.** The usual way to move a running loop is to rebuild its stack frame in the new code's shape from the stack maps. Ours describe heap pointers at calls, and nothing else: not integers, not floats, and not the end of a loop's turn. Passing the live values through memory needs no such description.

## What is kept between runs

`eco run` keeps its work in the project's `eco-stuff` folder, at three levels:

- **The lowered form of each fragment.** After an edit, only the fragments the edit reaches are lowered again.
- **Machine code, one entry per function.** A run of an unchanged program can link what it needs without compiling it.
- **A short record of recent runs.** It names the functions that became busy and the order in which functions were first needed. A function that was busy last time moves up sooner, and the first ones needed are prepared first.

A cache of machine code is dangerous in one way: a stale entry is a wrong program. The key of each entry therefore covers everything that went into it, by content, and an input we have not examined counts as one that matters. The record of recent runs is only a hint. It never supplies code, so a wrong or missing one costs time and nothing else. `eco run --no-cache` uses none of this. [Incremental builds](/docs/incremental-builds) describes the caches the compiler itself keeps.

## Where it works, and where to be careful

**The early start is Linux only**, on x86-64. On macOS and Windows `eco run` compiles the whole program before it starts, and nothing is compiled a second time.

**On Windows, do not use it for anything that matters.** JIT code there does not register the information the collector needs to walk past the innermost frame. A collection can miss heap pointers further up the stack and corrupt the program's memory. Use `eco make` on Windows and run the executable.

A few differences from an executable remain everywhere. A deep recursion reaches less far in unoptimised code, whose stack frames are larger. A program that asks for its own path is told the path of `eco-run`, so it cannot start itself again. And a program that needs a host for its [ports](/docs/ports-and-embedding) cannot run this way.

## Further reading

- [The backend](/docs/backend) — the routine that compiles each function, and how LLVM finds the heap pointers.
- [Lowering passes](/docs/lowering-passes) — the whole-program work that happens before the start.
- [Closures and calls](/docs/closures-and-calls) — what a call to an unknown closure does.
- [Running Elm tests](/docs/eco-test) — the test runner.
- The full design document: [eco run theory](https://github.com/eco-lang/eco-compiler/blob/master/design_docs/theory/backend/eco-run.md), and for the second compilation, [JIT tiering theory](https://github.com/eco-lang/eco-compiler/blob/master/design_docs/theory/backend/jit-tiering.md)
- Source: [`runtime/src/jit`](https://github.com/eco-lang/eco-compiler/tree/master/runtime/src/jit)
