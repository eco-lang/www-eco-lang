---
title: "Roadmap"
description: "Track the evolution of eco from first commit to stable release."
statuses:
  v0.1.0: released
  v0.2.0: released
  v0.3.0: current
  v0.4.0: planned
  v1.0.0: planned
  v1.1.0: planned
---

## v0.1.0: Genesis

The initial release establishing the foundation of the eco compiler infrastructure.

- [x] Forked from Guida compiler port.
- [x] eco bytecode dialect established, compilation via LLVM to x86 binaries.
- [x] Standard library scaffolding (core, json, bytes, http, regex, url, parser, time)
- [x] Internal eco kernel providing the IO the compiler needs (files, http, console)
- [x] Innovative bytes fusion DSL compilation.
- [x] Full program optimisation and monomorphisation pass.
- [x] Extensive test suite confirming compiler correctness.
- [x] Simple garbage collector.
- [x] Self-compilation.
- [x] NodeJS embedding of Platform.Worker with JS ports.
- [x] Linux only.
- [x] Tidy ups (strip debug symbols, don't link unused stuff).

## v0.2.0: Platforms, Compiler and Runtime

Support the platforms that Elm developers use.

- [x] Support for Mac.
- [x] Support for Windows.
- [x] New eco Kernel packages suited to CLI and server-side environments (files, webserver, sockets, posix).
- [x] Completion of all standard libraries (browser, virtual-dom)
- [x] CI nightly builds with extensive testing.

Core compiler techniques establishing the optimising compiler architecture.

- [x] Closure elimination, lambda set specialization.
- [x] Optimizations (UTF-8 String support, chunked lists, inlining and fast calls)
- [x] New monomorphizer engine based on the type solver.

Runtime 

- [x] Garbage collector performance, lower pause times and concurrent collection work.
- [x] Runtime modelling and testing with TLA+ to help verify threaded GC algorithms.

## v0.3.0: Platform Coverage, Compiler and Optimizations

The remaining Elm standard libraries under elm-explorations/.

- [x] Support for elm-explorations/webgl and elm-explorations/linear-algebra.
- [x] Support for elm-explorations/test. New eco-test runner support very large test suites.
- [x] Support for elm-explorations/benchmark.
- [x] Support for elm-explorations/markdown.

New data structures in eco/system.

- [x] Hashing that works over all Elm values, HashedDict and HashedSet
- [x] SeqDict and SeqSet from Lamdera added with hashing.
- [x] Kv and Interned for optimized content based lookups.

Compiler optimizations.

- [x] Separate dev and optimized modes. Faster builds in dev mode.
- [ ] JIT and `eco run` avoiding up-front cost of ahead of time compilation.
- [ ] Incremental compilation.

Runtime optimizations.

- [x] Typed values over ports and flags. Ports can write directly into eco heap for zero copy transfers.
- [x] Zero boxed primitives on heap. No more Int, Float or Char boxed heap values at all.
- [x] Optimized constructors: single-field wrapper types erased, Maybe stored without a box, and known-constructor case folding. 
Self-compile allocations down ~25%.
- [x] String speed ups cached hashes, SIMD search, rope search done in place.
- [x] New span dialect for faster String, Bytes, List and Array
- [x] Most kernel calls removed, replaced with MLIR templates and intrinsics. Optimizations flow through kernels.
- [x] Faster compiles with reduced memory.



## v0.4.0: Optimize and Threads

First true multi-threaded Elm.

- [ ] Multi-threading support (actors, typed mail boxes, Task spawning)

Advanced optimizations, and production-grade output quality.

- [ ] Escape analysis as borrow inference.
- [ ] Functional but in-place opportunistic mutation.

## v1.0.0: Stable

The first stable release with long-term support commitment.

- API stability guarantee and migration tooling
- Comprehensive test suite with 95%+ coverage
- Full documentation with interactive examples
- Production deployment guides and best practices

## v1.1.0: Beyond

Community-driven features, and enterprise-grade tooling.
