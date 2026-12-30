---
title: "Why eco"
description: "What eco is, what it lets you build with Elm outside the browser, why Elm is a good language to compile to native code, and where the project stands."
section: "Introduction"
sectionOrder: 1
order: 1
---

Elm is a language for web pages, but very little about it ties it to the browser. Its values never change, its functions have no side effects and its programs never load code at run time. Those are the guarantees a native compiler most wants. eco takes ordinary Elm and compiles it to native executables, shared libraries and Node addons, and it still produces JavaScript as stock Elm does.

> **Background**
> - [Kernel](/docs/glossary#kernel): a built-in function with no Elm body, implemented in the host language.
> - [JIT and AOT](/docs/glossary#jit-and-aot): compiling in memory just before running, or ahead of time to a file.
> - [Write barrier](/docs/glossary#write-barrier): extra code a garbage collector adds to every pointer store.

## What eco is

eco is a compiler and runtime for Elm. It is one command, `eco`, used the way you use `elm`: `eco make src/Main.elm --output=main` builds a native program. The name you give the output chooses what comes out. A name with no extension gives an executable, `.o` an object file, `.so` a shared library and `.node` a Node addon (both on Linux only), while `.js` and `.html` give JavaScript and web pages, as `elm make` does. `eco run` compiles a program and runs it in memory without writing a file ([Running without building](/docs/eco-run)), and `eco test` runs a project's Elm tests as native code ([Running Elm tests](/docs/eco-test)).

The language is unchanged, and we think that matters more than any feature we could add: a new compiler is only useful if existing code runs on it. eco's front end is a fork of Guida, a port of the official Elm compiler into Elm, so existing Elm source, packages and error messages carry over. We removed Guida's own syntax extensions, so the language eco accepts is exactly Elm 0.19. Elm's built-in functions, which stock Elm implements in JavaScript, are rewritten in C++ so that unmodified packages from the Elm ecosystem run natively.

Native results differ from Elm's in a few places. Where the JavaScript behaviour is inconsistent or depends on the platform, eco makes a choice of its own: an `Int`, for example, is always a 64-bit integer. The [Performance](/docs/performance) page lists the differences a program is likely to meet.

## What you can build

Without a browser, an Elm program needs some way to talk to the outside world. eco ships a package, `eco/system`, that gives Elm programs files and directories, child processes, standard input and output as streams, TCP, UDP, TLS and Unix sockets, an HTTP server with HTTPS, HTTP/2 and WebSockets, and streaming HTTP bodies on top of `elm/http`. It also has dictionaries that accept any value as a key, not only a comparable one ([Hashing any value](/docs/value-hash)). The whole of hello world is this:

```elm
module Hello exposing (main)

import Stream
import System


main : Platform.Program System.Environment () ()
main =
    System.simpleProgram
        (\env -> Stream.logLine "Hello World!" env.stdout)
```

That makes room for command-line tools, servers and batch jobs written in Elm. Through the shared library and Node addon outputs, Elm code can also sit inside a larger program written in another language. The two exchange typed Elm values through ports, with no JSON in between ([Ports and embedding](/docs/ports-and-embedding)). The largest Elm program eco builds today is eco itself: the compiler is about 300,000 lines of Elm, and the `eco` you download is that compiler compiled to native code by an earlier copy of itself.

## Why Elm suits native compilation

Three of Elm's guarantees do most of the work. Each one removes a problem that compilers for other languages spend much of their effort on, which is why, in our view, Elm is an easier language to compile well than its browser origins suggest.

**Values never change.** Once a program can see a value, no pointer in it is written again. A generational garbage collector normally needs a write barrier to notice when an old object comes to point at a young one; OCaml, for example, sends every store of a pointer into a mutable field through one. In Elm that cannot happen, because the young object did not exist when the old one was written. eco's collector has no write barrier, and the same fact lets it mark the old generation and promote survivors on background threads without any barrier at all. See [The garbage collector](/docs/garbage-collector).

**Effects go through the runtime.** Elm code does not perform IO. It returns commands and tasks, and the runtime carries them out. eco's runtime can therefore run all Elm code on one thread that owns the heap, and do the waiting (timers, sockets, HTTP) on other threads that never touch it. See [Scheduler and services](/docs/scheduler-and-services).

**The whole program is known.** There is no dynamic code loading, so the compiler sees every use of every function. eco makes one copy of each polymorphic function for each type it is used at, which lets it keep integers and floats in machine registers and never box them. Knowing the exact type also lets it store small values without allocating: `Just "x"` is stored as the string itself. And it works out which functions can reach each call through a function value, so that a call only one function can reach becomes a direct call. See [Monomorphization](/docs/monomorphization), [Constructor representation](/docs/constructor-representation) and [Lambda-set specialization](/docs/lambda-set-specialization).

Elm's custom types help in one more way. A library can export a type without its constructors, which separates its API from its implementation, and many of Elm's own libraries do. eco uses that separation to implement some of them differently, which we call [reification](/docs/reification): strings in several layouts, lists built in chunks, and `elm/bytes` encoders compiled into code that writes the buffer directly.

## How fast it is

On a suite of 62 benchmark workloads, eco's native code was 2.5 times faster in total than stock Elm's JavaScript, and it was faster on 59 of them. The best cases are list pipelines and tight numeric and bit-twiddling loops: a random number generator went from 315 ms to 16 ms, and CRC-32 from 207 ms to 22 ms. The losses are real too: decoding JSON can take up to 1.4 times as long as in JavaScript, and splitting strings about 1.1 times. The [Performance](/docs/performance) page gives the wins, the losses and how both were measured.

## Where the project stands

The stable release is 0.2.0. Version 0.3.0 is published as nightly builds, and it is the version these pages describe. Both come as one bundle per platform, for Linux x86_64, macOS on Apple Silicon and Windows x86_64. Expect bugs, and expect the IO libraries to change. A second back end, which compiles the same programs to `.jar` files for a Java virtual machine, is in the source tree but not in the bundles ([The JVM backend](/docs/jvm-backend)).

eco is built by Rupert Smith. Work began in November 2025, and the repository has about 2,400 commits at the time of writing. Besides the compiler, it holds about 200,000 lines of C++ for the back ends and the runtime (the garbage collector, the scheduler and the in-memory compiler behind `eco run`), the C++ kernels, and the tests: around 2,000 end-to-end Elm programs, hundreds of fixtures for the code generator, and eight formal models of the collector's concurrency written in TLA+. Every full build of eco checks that the compiler can rebuild itself and get byte-for-byte identical output, which we treat as the strongest single test of the whole stack. See [The compiler compiles itself](/docs/bootstrap).

## Further reading

- [Getting started](/docs/getting-started) — install a release and build your first program.
- [eco at a glance](/docs/theory) — the six ideas behind the design and the parts of the system.
- [A tour through the compiler](/docs/tour) — one small program followed through every stage.
- [Performance](/docs/performance) — the benchmark results, wins and losses, with caveats.
- The full design document: [eco theory](https://github.com/eco-lang/eco-compiler/blob/master/THEORY.md)
- Source: [`compiler`](https://github.com/eco-lang/eco-compiler/tree/master/compiler)
