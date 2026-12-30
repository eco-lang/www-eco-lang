---
title: "The backend"
description: "How eco's C++ backend turns the compiler's eco-dialect module into a native executable, or code run in memory, with exact garbage-collector roots and parallel code generation."
section: "The backend"
sectionOrder: 3
order: 1
---

The backend takes the program the Elm-written compiler hands over and turns it into machine code. It makes no decisions about what a value means; the compiler has settled that. What it decides is how to make the code safe for a collector that moves objects, and how to produce code fast when the program is the eco compiler itself, a single module of tens of thousands of small functions.

> **Background**
>
> - [MLIR](/docs/glossary#mlir) — a compiler framework in which a program is a set of typed operations grouped into [dialects](/docs/glossary#dialect).
> - [Lowering](/docs/glossary#lowering) — rewriting operations into simpler ones closer to the machine.
> - [Safepoint](/docs/glossary#safepoint) — a point where the collector may run; [statepoints and stack maps](/docs/glossary#statepoint-and-stack-map) record where the heap pointers are at each one.
> - [JIT and AOT](/docs/glossary#jit-and-aot) — compiling in memory and running at once, versus writing a binary to disk.

## One fixed sequence

Every module takes the same path, whichever tool asked for it.

![The path of one module through the backend](/images/docs/backend-pipeline.svg)

The compiler writes the module as MLIR bytecode and, for `eco make`, calls the backend inside the same `eco` executable. The backend loads the module and checks it against [the eco dialect](/docs/eco-dialect), the typed contract between the two halves. About twenty [lowering passes](/docs/lowering-passes) then rewrite it into LLVM's own dialect, each placed where the fact it needs becomes decidable. The module is split into partitions, LLVM compiles each partition on its own thread, and a link step joins the objects with the prebuilt runtime and kernel libraries.

`eco make`, `eco run`, the bootstrap compiler, a developer tool and the test runner all compile through one shared routine, so the program you try with `eco run` is made by the same steps as the one you ship. We keep one routine because separate copies drift. If one tool sets the data layout before rewriting statepoints and another sets it after, the same program behaves differently depending on which tool built it. The tools differ only in how much they hand over at a time and in what they do with the finished code.

A second backend starts from the same dialect and takes none of this path: [the JVM backend](/docs/jvm-backend) writes Java class files and leaves memory and machine code to the Java runtime. The rest of this page is about native code.

## Finding every heap pointer

eco's collector moves objects. At every call that might collect, it must know each stack slot and register holding a heap pointer, and be able to replace it with the object's new address. eco gets this from LLVM rather than computing it by hand, using the statepoint mechanism LLVM provides for collectors that relocate objects. Every boxed value is lowered to a pointer in a separate address space, which eco's collector strategy marks as garbage-collected memory, and LLVM's statepoint pass works out from liveness which of those pointers survive each call.

A test fixture shows the effect (trimmed). `%root` is live across two calls that may allocate:

```mlir
func.func @test_loop_root(%root: !eco.value, %other: !eco.value) -> !eco.value {
  %r1 = "eco.call"(%root) <{callee = @alloc_thing}> : (!eco.value) -> !eco.value
  %r2 = "eco.call"(%r1) <{callee = @alloc_thing}> : (!eco.value) -> !eco.value
  "eco.return"(%root) : (!eco.value) -> ()
}
```

Nothing in the input mentions roots. This is the LLVM code that comes out (trimmed: the types and most constant arguments of the calls are replaced by `…`):

```llvm
define ptr addrspace(1) @test_loop_root(ptr addrspace(1) %0, ptr addrspace(1) %1) gc "eco-gc" {
  %statepoint_token = call token … @llvm.experimental.gc.statepoint.p0(… @alloc_thing, … ptr addrspace(1) %0, …) [ "gc-live"(ptr addrspace(1) %0) ]
  %3 = call ptr addrspace(1) @llvm.experimental.gc.result.p1(token %statepoint_token)
  %4 = call coldcc ptr addrspace(1) @llvm.experimental.gc.relocate.p1(token %statepoint_token, …) ; (%0, %0)
  %statepoint_token1 = call token … @llvm.experimental.gc.statepoint.p0(… @alloc_thing, … ptr addrspace(1) %3, …) [ "gc-live"(ptr addrspace(1) %4, ptr addrspace(1) %3) ]
  %5 = call coldcc ptr addrspace(1) @llvm.experimental.gc.relocate.p1(token %statepoint_token1, …) ; (%4, %4)
  ret ptr addrspace(1) %5
}
```

Each call has become a `gc.statepoint` with a list of the pointers live across it, and the root comes back from each through `gc.relocate`: `%0` becomes `%4`, then `%5`, so the value returned is the twice-relocated pointer. The stack maps go into a section of each object file that the collector reads from the running image, so every link step must keep it.

One danger follows. Compiled code sometimes reads a heap pointer as an integer, to test a tag bit, and if that integer is used after a statepoint, it is stale. eco therefore places statepoints *before* LLVM's optimiser, not after it as LLVM intends, and until then writes such conversions in a form LLVM cannot fold away.

## Fast paths without calls

A statepoint is not free: live pointers have to be stored around it and described in the stack map. If every small runtime service were a call, allocating a list cell or reading a string's length would each cost one. The lowering therefore writes the commonest operations as calls to *markers*, functions that are declared but have no body. Just before statepoints are placed, the backend replaces each marker with inline code that does the work on the spot.

Allocation, field reads, constructor tags, steps along a list and the first tests of an equality are all handled this way. The price is that this inline code repeats what the runtime knows about object headers and the nursery, so the two have to change together.

## Whole-program facts first, then split

Some facts need the whole program: which functions can ever run, which can never trigger a collection (so their calls need no statepoint), and where a callee's allocation check can move into its caller. All three are decided in MLIR, before the split, and travel into each partition as attributes that the partition checks again. They must be decided in MLIR because an MLIR context can be shared between threads and an LLVM context cannot: deciding them after translation would need every worker to see every other partition.

The splitter gives each function one owner, balancing partitions by operation count. Elsewhere it appears as a declaration, with one exception. A small function that can never collect, and the direct entry of a closure, are also copied into every partition that calls them, so that LLVM can inline them there. Without the copies, a call would be inlined or not depending on which partition its callee landed in, and an edit in one module could change the speed of hot code in another. What inlining is still lost between partitions measures within noise on the compiler's run time. The analyses assume a closed world: an executable exposes only its entry point, so no outside caller can break them.

## What comes out

The output of `eco make` follows the file name: `.o` stops after code emission, `.so` or `.node` gives a shared library or Node addon that a host program can start and exchange values with ([Ports and embedding](/docs/ports-and-embedding)), and any other native name links an executable. Shared libraries and addons are built on Linux only.

Users unpack a bundle and run `eco make` with no toolchain installed, so the link uses nothing from the host. On Linux, executables link statically against musl with a bundled LLVM linker; shared libraries use a second set of archives built for glibc, since a static musl object cannot load into a Node process. macOS and Windows link through the platform's own tools, which have to be installed.

The link also puts the runtime's code ahead of the program's. Linkers place code in the order they are given it, and with the program first, every byte of generated code would shift the runtime behind it and change the alignment of its hot loops. Two builds could then run identical runtime code at noticeably different speeds.

`eco run` skips the link. It lowers the program as a whole to the LLVM dialect, then makes machine code for one function at a time, when the program first calls it. [Running without building](/docs/eco-run) describes how. The end-to-end tests run on the same engine, which is how thousands of them finish without linking anything.

## Built for compile time

On the compiler's own source the backend takes about twenty seconds. Four choices keep it there: no symbol is looked up by a repeated linear search, partitions compile in parallel, splitting happens in MLIR so that translation also runs per partition, and MLIR passes run in parallel. The total CPU time is several minutes, spread across many cores.

Memory is the other limit, since a large program exists at once as MLIR, as LLVM code and as machine code. The rule is to move and not to copy: a partition takes its functions out of the source program, and there are more partitions than workers, so that finished pieces free their memory sooner.

A development build turns off LLVM's optimiser and the inlining that serves it, and nothing else. A shorter sequence of passes for such builds would save little, and it would be a path that nothing else exercises.

> **Designs we didn't use.** Escape analysis as a pass over the lowered MLIR, to keep values out of the heap, allocates more, not less, because at that level nearly everything looks as if it escapes. The compiler decides which values stay out of the heap instead, while it still knows the program's structure.

## Further reading

- [The eco dialect](/docs/eco-dialect) — the operations and types the backend accepts, and what its verifier checks.
- [Lowering passes](/docs/lowering-passes) — the twenty or so passes, and why each sits where it does.
- [Running without building](/docs/eco-run) — the same backend, one function at a time.
- [The JVM backend](/docs/jvm-backend) — the other way out of the dialect.
- [Value representation](/docs/value-representation) — how a boxed value is encoded in one word.
- [The garbage collector](/docs/garbage-collector) — the collector that reads the stack maps.
- The full design document: [The backend theory](https://github.com/eco-lang/eco-compiler/blob/master/design_docs/theory/backend/backend.md), and for the drivers, [native drivers theory](https://github.com/eco-lang/eco-compiler/blob/master/design_docs/theory/backend/native-drivers.md)
- Source: [`runtime/src/codegen`](https://github.com/eco-lang/eco-compiler/tree/master/runtime/src/codegen)
