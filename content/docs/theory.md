---
title: "eco at a glance"
description: "The six ideas behind eco's design and a short summary of each part of the system: compiler, back ends, runtime, kernels, test runner, and the checks that hold them together."
section: "Introduction"
sectionOrder: 1
order: 3
---

eco is a compiler split across two languages. The half that understands Elm is written in Elm, and the half that produces machine code is written in C++ on top of MLIR and LLVM. Most of eco's design follows from two facts: Elm's guarantees make a simple runtime and fast code possible, and the two halves must agree on every detail without any type system that sees both.

> **Background**
> - [MLIR](/docs/glossary#mlir) and [dialect](/docs/glossary#dialect): a framework for typed intermediate languages, and one such language.
> - [Monomorphization](/docs/glossary#monomorphization): making one copy of a polymorphic function per concrete type.
> - [Write barrier](/docs/glossary#write-barrier): extra code a generational collector adds to pointer stores.
> - [Fixed point](/docs/glossary#fixed-point): a compiler that rebuilds itself and gets identical output.

## The six ideas

### Values never change, so the collector can be simple

Once an Elm value is built and the program can see it, no pointer in it is written again. A generational collector, which collects young objects often and old ones rarely, normally needs a write barrier to record each time an old object comes to point at a young one. In Elm that cannot happen, because the young object did not exist when the old one was last written. eco's collector therefore has no write barrier. It collects the young generation, the nursery, by copying the survivors out. Because it moves objects, it must know exactly which stack slots hold pointers, and the backend arranges that with LLVM.

What matters is that values never change, not that they never form cycles. A recursive closure captures itself, and the collector traces cycles like any other graph. Nor does it matter that some objects are built in place: the runtime and the C++ kernels do this, but only to objects the program cannot see yet. The one late write is a number: an object may cache its own [hash](/docs/value-hash), which depends only on its content and can be lost without harm.

One thread per process, the eco thread, runs Elm code and owns the heap. Helper threads mark and promote in the background, again with no barrier, and service threads for IO never touch the heap at all.

### The whole program is known, so every function is specialized

Elm has no dynamic loading, so the compiler sees every use of every function. Starting from `main`, it makes a separate copy of each polymorphic function for each concrete type it is used at. The back ends can then use raw machine values for `Int`, `Float` and `Char`, which never become heap objects, and call functions directly.

Knowing the exact type also saves small objects. A custom type that only wraps one field is stored as that field, and `Just "x"` is stored as the string itself. Idiomatic Elm is full of such values, and allocating each one only to take it apart again is a cost we do not think programmers should have to write around. The form is chosen from the type alone, never from how a program uses it, so every part of a program agrees on it. See [Constructor representation](/docs/constructor-representation).

Specialization needs the types that type checking finds, and Elm's optimiser throws them away. Rather than change Elm's optimiser, eco keeps a typed copy of the optimised program alongside it, which leaves Elm's own path untouched. That gives the compiler two paths, chosen by the output format: a typed path for native code and `eco run`, and Elm's own erased path for JavaScript and HTML.

### One value, four representations

The same Elm value takes different forms in different places, and eco names four of them: how it is passed across a call (the ABI form), how it appears in the intermediate code (the SSA form), how it is stored in a heap object (the heap form), and what it means in Elm (the logical form). Keeping them apart matters, because the commonest code-generation bug in eco is a phase assuming that one form implies another.

`Bool` is the standard example. Inside a function it is a one-bit integer, but in heap fields, closures and call arguments it is one of two constant words, never a raw bit. A phase that stores a raw bit in a heap field because a `Bool` is one bit elsewhere corrupts the heap. Only `Int`, `Float` and `Char` are ever stored unboxed, and a value changes form only at a few named places such as calls, captures and construction. See [Value representation](/docs/value-representation).

No type system spans the Elm half and the C++ half, so the rules that link these forms are written down instead, as a catalogue of about 660 numbered invariants at the time of writing. Each phase is written and tested against the rules rather than against what its neighbours happen to do, and each check names the rule it enforces. See [The numbered invariants](/docs/invariants).

### A custom dialect between the compiler and two back ends

Everything that crosses from the Elm compiler to the C++ side is an operation in eco's own MLIR dialect. The compiler is an Elm program and cannot call MLIR's C++ libraries, so it writes the program out as MLIR bytecode, and the backend, linked into the same `eco` process, reads it back in. The dialect speaks of records, constructors, closures and calls, not of memory offsets, so the C++ passes can reason in eco's terms before LLVM sees anything. It is also what lets a second back end, for the Java virtual machine, read the same program, although its target has no raw memory at all.

The compiler decides cross-cutting facts once, such as a value's memory layout or how each call is made, and attaches each decision to the operations as an attribute. The C++ passes read these decisions and never work them out again. We think a fact should be decided in one place, because two halves that each derive it drift apart. See [The eco dialect](/docs/eco-dialect).

### The compiler compiles itself

The compiler is a large Elm program that allocates heavily, which makes it the best test of the whole stack. A staged chain starts from the stock Elm compiler, which can only build JavaScript, builds a JavaScript eco, then a native eco, and checks twice that the compiler rebuilt by itself is byte-for-byte identical. That is why the JavaScript backend stays: it is the first link of the chain and the reference for correct behaviour. See [The compiler compiles itself](/docs/bootstrap).

### Reuse must not change the output

Whole-program compilation sounds like the opposite of incremental compilation, but it does not have to be. eco reuses work from earlier builds by content: a result is taken again only when everything it was computed from is the same. The rule is that a build that reuses old work writes exactly the bytes a clean build writes. Otherwise a bug would depend on what had been built before, and nobody could reproduce it.

The rule reaches into every phase. A generated name comes from what the thing is, never from a counter, because with counters one added function would rename thousands of others. A choice comes from the function or type itself, not from which definition was found first. And a phase that reads a fact about another module records that it did. See [Incremental builds](/docs/incremental-builds).

## The parts

![How eco turns Elm source into a native program](/images/docs/overview-pipeline.svg)

**The compiler** turns Elm source into eco-dialect MLIR in two halves with a cache between them. The first half handles each module on its own: parsing, name resolution, type checking and the optimisations that need no concrete types. The second half links every module into one typed program and runs a fixed list of whole-program steps over it: specialize, choose how each type is stored, inline, prune, optimise, then write MLIR. See [The compiler](/docs/compiler).

**The backend** turns that MLIR into native code in one fixed sequence. A stack of small passes lowers the eco dialect to LLVM's dialect; LLVM records, at every point where the collector might run, which stack slots hold heap pointers; LLVM optimises and emits object files in parallel; and a link step joins them with the prebuilt runtime and kernels. `eco run` uses the same lowering code but skips the link. On Linux it starts the program early, compiling each function when it is first called, and compiles the busy ones again with full optimisation while the program runs. See [The backend](/docs/backend) and [Running without building](/docs/eco-run). The second back end shares the dialect and then goes its own way to Java class files, leaving memory and optimisation to the Java runtime. See [The JVM backend](/docs/jvm-backend).

**The runtime** is linked into every native program. It holds the garbage collector described above, the heap forms of strings, lists and bytes, one hash that works for every value, and a cooperative scheduler that runs Elm's tasks, effect managers, timers, HTTP and ports on the eco thread. When eco code is embedded in a host program, ports carry typed Elm values between the two, with no JSON text. See [The runtime](/docs/runtime) and [Ports and embedding](/docs/ports-and-embedding).

**The kernels** are Elm's built-in functions and eco's IO libraries, written in C++ to work directly on eco's heap. Elm's own kernels are ported from their JavaScript originals so that unmodified Elm packages run; the public `eco/system` library adds files, processes, sockets and an HTTP server. The compiler alone decides how each kernel is called, and the C++ decides only what it does. See [Kernels](/docs/kernels).

**Closures and calls** cut across the compiler, back ends and runtime. Every Elm function value is a closure on the heap whose header records everything needed to apply it, so the runtime can apply any closure to any number of arguments without knowing anything else about it. The compiler emits a faster call only where it can prove the faster call correct, so the general path is always there to fall back on. See [Closures and calls](/docs/closures-and-calls).

**The test runner**, `eco test`, compiles a project's tests into one program and runs several copies of it as separate processes. Native Elm code cannot catch a crash, so a process is the smallest thing that can fail alone: a bad test costs one worker and one failed result, and the rest of the run goes on. See [Running Elm tests](/docs/eco-test).

**Verification** layers checks so that each kind of bug meets the cheapest check that can catch it: structural checks on the compiler's intermediate forms, whole Elm programs with their expected output, expected-text tests for generated MLIR and each lowering pass, unit and property tests for the runtime, and TLA+ models of the collector's concurrency. See [How we know it works](/docs/verification).

## Shipping one tool

eco is distributed as one bundle per platform: Linux x86_64, macOS on Apple Silicon and Windows x86_64. The user sees one command, `eco`, and under `eco make` the Elm front end and the native back end run in one process. We think users should install one tool, not cooperating programs piped together. `eco run` and `eco test` do hand over to programs installed beside `eco`, because otherwise the compiler would have to carry a just-in-time engine and every kernel.

Generated code targets a fixed CPU model for each architecture (x86-64-v3 on Intel and AMD, Apple M1 on Apple Silicon) rather than the machine doing the compiling. The compiler is itself a binary that eco builds, so tuning it to the build machine would make it crash on any machine without the same instructions. On Linux the toolchain is statically linked against the musl C library and carries its own linker, so it depends on neither the host's C library nor its linker.

## Further reading

- [Why eco](/docs/why-eco) — what eco is for, in brief.
- [A tour through the compiler](/docs/tour) — one program followed through every stage shown here.
- [Optimisations](/docs/optimisations) — every optimisation eco does.
- [Glossary](/docs/glossary) — the terms used across these pages.
- The full design document: [eco theory](https://github.com/eco-lang/eco-compiler/blob/master/THEORY.md)
- Source: [`compiler`](https://github.com/eco-lang/eco-compiler/tree/master/compiler), [`runtime`](https://github.com/eco-lang/eco-compiler/tree/master/runtime)
