---
title: "System libraries"
description: "What eco's own libraries give a program, from files and child processes to sockets, an HTTP server and hashed collections, and how their C++ kernels do slow work off the thread that runs Elm."
section: "The runtime"
sectionOrder: 4
order: 10
---

Elm was built for the browser, and has no way to read a file, start a process or listen on a socket. eco adds one: `eco/system`, an Elm package for command-line programs and servers, whose functions end in C++ kernels for native code and JavaScript kernels for Node. Its API is a port of the Node library of Gren, a language close to Elm. A program written with it is still an ordinary Elm program: it describes work as tasks and commands, and the runtime does the work. The largest program that uses it is the eco compiler.

> **Background**
>
> - [Kernel](/docs/glossary#kernel): a function with no Elm body, implemented by the platform.
> - [eco thread](/docs/glossary#eco-thread): the one thread that runs Elm code and owns the heap.
> - A *stream* is a source or sink of bytes that can be read or written a piece at a time.

## A small program

This is the `cat` from eco's examples, which copies each file named on the command line to standard output, or standard input when none is named (module header and imports trimmed):

```elm
main : Platform.Program System.Environment () ()
main =
    System.simpleProgram run


run : System.Environment -> Task Never ()
run env =
    -- The first entry of args is the program itself, not an argument.
    case List.drop 1 env.args of
        [] ->
            Stream.pipeTo env.stdout env.stdin
                |> Task.onError (\err -> fail env ("cat: stdin: " ++ Stream.errorToString err))

        paths ->
            paths
                |> List.map (catFile env)
                |> Task.sequence
                |> Task.map (\_ -> ())


catFile : System.Environment -> String -> Task Never ()
catFile env path =
    FileSystem.readFile (Path.fromPosixString path)
        |> Task.andThen (\contents -> Stream.log contents env.stdout)
        |> Task.onError (\err -> fail env ("cat: " ++ FileSystem.errorToString err))


fail : System.Environment -> String -> Task Never ()
fail env message =
    Stream.logLine message env.stderr
        |> Task.andThen (\_ -> System.setExitCode 1)
```

It builds and runs like any native program, or runs without being built, through [`eco run`](/docs/eco-run):

```text
eco make src/Cat.elm --output=cat
./cat elm.json

eco run src/Cat.elm -- elm.json
```

Three things in it are typical. The environment arrives as the program's flags: arguments, environment variables, the platform, and the standard streams, so the runtime needs no special entry point for system programs. `System.simpleProgram` makes a one-shot program that runs a task; a long-running program, such as a server, is an ordinary `Platform.worker` with a model, `update` and subscriptions. And every failure is an Elm custom type with its own `errorToString`, never a bare string. For a file that is not there, `cat` prints this and exits with status 1:

```text
cat: ENOENT: no such file or directory, open 'nope'
```

## What the library covers

- **Files and directories**, through `FileSystem` and `Path`.
- **Child processes**, with their pipes as streams.
- **Streams**: standard input, output and error, files, pipes, sockets and WebSockets all appear as readable and writable streams, so piping, text codecs and closing one direction work the same way on each of them.
- **Sockets**: TCP, Unix domain sockets, UDP datagrams and TLS.
- **An HTTP server** with HTTP/1.1, HTTPS and HTTP/2 over TLS, and **WebSockets** as client and server. A response can be a page built with elm/html, written out as HTML text.
- **The terminal**, signals and file watches.
- **Collections** that take any value as a key.

The collections do no input or output. They are here because the package holds all of eco's settled public API. Elm's `Dict` needs keys that are `comparable`, which rules out records and custom types. `SeqDict` and `SeqSet` accept any value that `==` can compare, and keep their entries in the order they were added; `Kv` gives up that order. All of them rest on one hash function that works on every Elm value, and `HashedDict`, `HashedSet` and `Interned` build on it for keys that are large and used often. [Hashing any value](/docs/value-hash) explains how that hash works.

There is no HTTP client. Elm's own `elm/http` already runs natively through [Elm's kernels](/docs/kernels), so `eco/system` adds only streaming request and response bodies on top of it. The examples folder that ships with eco has an `ls`, TCP and UDP echo servers, a TLS client, an HTTP echo server and a WebSocket chat room. [Getting started](/docs/getting-started) shows how to build them.

## Doing slow work off the eco thread

Reading a file, waiting on a socket or running a TLS handshake is too slow to do on the eco thread, which runs every Elm task. Yet only the eco thread may touch the heap, because the [garbage collector](/docs/garbage-collector) allows one mutator and any allocation can move objects. An `eco/system` kernel that returns a task therefore follows the same pattern as `Process.sleep` in [Scheduler and services](/docs/scheduler-and-services). Calling it only builds a task binding. When the scheduler runs the binding, its body:

1. copies every argument it needs out of the heap into plain C++ data, first, because the later steps can allocate and move the heap objects;
2. parks the waiting task with the scheduler, which returns a token and takes a hold that keeps the program alive;
3. hands the plain data and the token to a service thread, which never receives a heap pointer;
4. returns a kill handle.

Later, on the eco thread, the service's drain builds the Elm result or error from the plain result, resumes the parked task, and releases the hold, exactly once per token. If the task was killed in the meantime, the drain only releases the hold. A body that is quick and never blocks skips all of this and returns its result directly.

Two kinds of integer cross between the eco thread and the services, and they are kept distinct. A *handle id* names a resource such as an open file or a socket, indexes a table on the C++ side, and lives as long as the resource; no C++ object ever lives inside the heap. Closing a file waits until no worker is still using it, because the operating system may give the same descriptor number to the next file at once. A *token* names one wait, and lives only until its result is delivered.

## The services

The services are long-lived objects on their own threads, started on first use and never torn down, so the process can exit without destructors racing those threads.

- A **worker pool** runs short blocking system calls such as opening or reading a file.
- A **stream poller** gives each descriptor-backed stream (standard streams, pipes, file streams) a thread that waits on it.
- One **reactor** thread, built on epoll on Linux and kqueue on macOS, serves every socket, TLS session, HTTP server connection and WebSocket.
- **Signal** and **file-watch** services each wait for their operating system events.
- Each streaming HTTP transfer has a thread of its own, driving libcurl. Ordinary `elm/http` requests go through the runtime's HTTP service instead, one at a time.

Sockets share one reactor rather than a thread per connection, the same choice libuv makes for Node. In our view it is the right one: one readiness thread scales to many connections, and it gives TLS, HTTP/1.1, HTTP/2 and WebSocket a single connection abstraction, with each protocol layered on top. The reactor files each readiness event under a slot and a generation number rather than the file descriptor, so an event meant for a closed handler is dropped even if the operating system reuses the descriptor number. A listener accepts connections into a queue even before Elm asks for the next one; accepting only on demand would leave a window in which a connection could be lost.

## When a program exits

A program runs exactly while it is waiting for something it asked for: a sleep, a pending read, a listener whose next connection someone has requested. Each wait is one hold, and when the last hold is released and no Elm work is left, the program exits. A listener nobody is waiting on keeps nothing alive. A program that wants to know when it has gone idle can ask to be told once; it must ask again explicitly for the next notice, so a handler that does its own IO cannot keep re-arming itself forever.

## The compiler's own IO library

The compiler is written in Elm, and it reads files, runs processes and downloads packages through `eco/system` and elm/http, as any program would. A private IO layer beside the public one would mean two error models and two sets of kernels for the same operations. Sharing one also means that a fault in the public library shows up when eco builds itself.

What is left for a private sibling, `eco/kernel`, is what no application should have or need: control of the garbage collector, the call into the native back end, and variables shared between the compiler's own concurrent tasks. Its API changes with the compiler, so programs cannot rely on it, and `eco/system` does not depend on it.

## Three targets, one Elm layer

Each module of both libraries has an Elm wrapper with the public API and three kernels, in C++, in JavaScript for Node and in Java for [the JVM backend](/docs/jvm-backend). All three return the same shapes, so one wrapper serves every target. One end-to-end test suite runs on all of them, and that suite is the library's specification. The JavaScript stream implementation is a port of the C++ stream state machine rather than a wrapper over Node's streams, because only the same state machine gives the same answers to the same tests. Where the targets do differ, the test says so, rather than the difference being hidden in an Elm wrapper.

The JavaScript kernels have a second job. The first eco compiler in [the bootstrap](/docs/bootstrap) is built by the stock Elm compiler and runs under Node, and these kernels are linked into it.

The library is tested on Linux and macOS. On Windows it builds, and the operations the compiler needs work there, but its tests do not run and most IO functions report that they are not supported.

## The experimental package

`eco/experimental` is a separate package that comes with eco, and its name is meant literally: the design of its modules is not settled, and any of them may change or move. We keep it apart so that `eco/system` promises only what programs can rely on.

`Dynamic` is a value of any type carried together with its type, and `Json.Auto` turns any value into JSON and back with no hand-written encoder or decoder. Elm has no types at run time, so both need the compiler's help. After [specialization](/docs/monomorphization) the compiler knows the concrete type at every use, and it passes a number for that type to the kernel and ships a description of the type in the program. Take this type and value:

```elm
type Shape
    = Circle Float
    | Polygon { sides : Int, label : Maybe String }


shapes : List Shape
shapes =
    [ Circle 1.5, Polygon { sides = 6, label = Nothing } ]
```

`Encode.encode 0 (Json.Auto.encode shapes)` gives this text, and `Json.Auto.decoder` reads it back:

```text
[{"tag":"Circle","contents":1.5},{"tag":"Polygon","contents":{"label":null,"sides":6}}]
```

The open question is privacy. Both modules see through a module's hidden constructors, and the automatic decoder can build a value of a type whose author meant to control every construction. Until that has an answer, they stay here. There are plainer gaps as well: encoding a `UserId` or a `Maybe UserId`, where `type UserId = UserId Int`, crashes a native program when the JSON is written out, although a `UserId` inside a list or a record is fine. Compiled to JavaScript, both modules only report that they are not supported.

`Tensor` holds numeric arrays of any number of dimensions, each one flat object that the collector never looks inside. Its operations are plain loops that take the same steps in the same order on every target, so that the targets agree on the results. That excludes tuned numeric libraries, and the price is speed.

> **Designs we didn't use.** Starting child processes with `fork` would copy the whole heap into a child that only wants to run another program, so eco uses `posix_spawn`.

## Further reading

- [Kernels](/docs/kernels) — the kernel mechanism these libraries are built on.
- [Hashing any value](/docs/value-hash) — the hash behind the collections.
- [Scheduler and services](/docs/scheduler-and-services) — the event loop, tokens and holds the services plug into.
- [Getting started](/docs/getting-started) — installing eco and building the example programs.
- The full design documents: [System libraries theory](https://github.com/eco-lang/eco-compiler/blob/master/design_docs/theory/kernels/system-libraries.md) and [Dynamic values and tensors theory](https://github.com/eco-lang/eco-compiler/blob/master/design_docs/theory/kernels/dynamic-and-tensor.md)
- Source: [`system-kernel`](https://github.com/eco-lang/eco-compiler/tree/master/system-kernel) and [`experimental-kernel`](https://github.com/eco-lang/eco-compiler/tree/master/experimental-kernel)
