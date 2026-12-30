---
title: "Performance"
description: "Measured run times of eco's native code against stock Elm's JavaScript, including the workloads where eco is slower, plus how fast the compiler builds itself and how short its garbage-collector pauses are, with how each was measured."
section: "Introduction"
sectionOrder: 1
order: 6
---

On 62 benchmark workloads, eco's native code is 2.5 times faster in total than stock Elm's JavaScript, and faster on 59 of them. The gap is widest in list pipelines and in tight numeric and bit-level loops, where native code is often ten times faster. eco is slower than JavaScript on some JSON decoding and on splitting strings. This page shows both ends, how fast the compiler builds itself, and how short the collector's pauses are.

> **Background**
> - [JIT and AOT](/docs/glossary#jit-and-aot): the JavaScript engine compiles Elm's output just in time; eco compiles ahead of time.
> - [Nursery and eden](/docs/glossary#nursery-and-eden): the young part of the heap, collected often by a short pause.
> - [Fixed point](/docs/glossary#fixed-point): the compiler rebuilding itself and getting identical output.

## Run time against stock Elm

The suite lives in the compiler repository under `examples/benchmarks`, and you can run it yourself (see [Getting started](/docs/getting-started)). It has grown to well over 100 workloads, and we compare the 62 general ones here. Seventeen are the original set: recursion, allocation, lists, `Dict`, floats and sorting, plus standard programs such as nbody, spectral-norm and fannkuch-redux. The other 45 cover `Dict`, `Set`, `Array`, `String`, `Bitwise`, `elm/bytes`, `elm/json` and `elm/parser`, using standard benchmarks where they exist (the Benchmarks Game, plb2, kostya/benchmarks, nativejson-benchmark, Embench, FIPS test vectors). Every workload checks its own result.

These are medians in milliseconds for a selection of the workloads, from the fastest speed-up to the slowest. The last three rows are every workload where eco was slower. We show the losses in full because a total hides them, and they are where the work remains.

| Workload | What it stresses | Elm (JS) | eco native | Speed-up |
|---|---|---:|---:|---:|
| prng | xorshift random numbers, `Bitwise` | 315 | 16 | 20x |
| list-map | map over a long list, then a sum | 333 | 23 | 14x |
| nbody | planet orbits, `Float` arithmetic | 346 | 28 | 12x |
| bytes-static | `elm/bytes` decoding, fused | 244 | 20 | 12x |
| sha256 | SHA-256 hash chain | 240 | 24 | 10x |
| crc32 | table-driven CRC-32, `Bitwise` | 207 | 22 | 9.4x |
| matmul | matrix multiply, `Array` | 256 | 35 | 7.3x |
| fib | recursive calls | 264 | 87 | 3.0x |
| string-append | repeated `++` onto a long string | 234 | 80 | 2.9x |
| sort | `List.sort` of 600,000 `Int`s | 250 | 87 | 2.9x |
| sudoku | constraint search, `Set` | 250 | 111 | 2.2x |
| dict-int | `Dict` with `Int` keys | 187 | 89 | 2.1x |
| word-freq | word counts, `Dict` | 224 | 119 | 1.9x |
| csv-parser | a CSV parser in `elm/parser` | 198 | 131 | 1.5x |
| json-encode | writing JSON | 198 | 151 | 1.3x |
| json-shapes | decoding typical JSON documents | 167 | 141 | 1.2x |
| mandelbrot | `Float` arithmetic on a grid | 268 | 225 | 1.2x |
| csv-split | CSV with `String.split` | 201 | 224 | 0.90x |
| json-decoders | wide and deep decoder combinators | 181 | 224 | 0.81x |
| json | decoding coordinates (kostya/benchmarks) | 186 | 255 | 0.73x |

The 2.5 is the time all the workloads take together on one side divided by the time they take on the other. The middle workload, with half of the others above it and half below, runs 2.4 times faster.

List pipelines do well because eco stores a long list of numbers in contiguous chunks and runs the whole pipeline over the raw numbers ([Runtime data structures](/docs/data-structures)). `Dict`, `Set` and parser code gains about a factor of two: it follows pointers and compares keys, which a JavaScript engine also does well. JSON decoding is the weak spot. Two of the five JSON workloads are slower than in JavaScript, whose engine brings a highly tuned JSON parser of its own. We have not profiled how much of the gap that explains.

`elm/bytes` shows one of eco's own optimisations at work. The workloads bytes-static and bytes-dynamic do the same decoding, but only the first is written in the shape that [Bytes fusion](/docs/bytes-fusion) recognises. On native code the fused version is about twice as fast (20 ms against 42 ms), while on JavaScript it is no faster (244 ms against 219 ms).

Speed is not free. A native program reserves room for its nursery and lets it fill before it collects, so on 43 of the 62 workloads eco used more memory at its peak than Node did. A typical figure is around 300 MB, against 250 MB for JavaScript.

## How fast the compiler builds itself

The compiler is the largest Elm program we have, about 300,000 lines, so the time the native compiler takes to compile its own source is our main measure of compile speed. These figures move from week to week and from run to run, so we give them only roughly.

The native self-compile from Elm to MLIR takes about a minute and peaks at about 7 GB of memory. Two things keep it there. The cached, typed module files store each distinct string and type once, so they are small and quick to read. And the compiler is written to allocate little, so little data survives into the collector's old generation.

The backend then turns that MLIR into a native executable in about twenty seconds on a machine with many cores. Most of that speed comes from avoiding repeated linear symbol lookups and from compiling the program in partitions that LLVM handles in parallel ([The backend](/docs/backend)).

## Collector pauses

A *pause* is a stretch during which Elm code is stopped while the collector works; *collection time* is all the work the collector does, paused or not. Keeping pauses short means moving work off the eco thread. On the self-compile, the longest pause is under 100 ms, and only 1 in 100 lasts longer than about 20 ms. That is because the old generation is marked on background threads, minor collections run in parallel and survivors are promoted concurrently. A collector doing all of this on the eco thread would stop the program for a full collection of the old generation, which on the same compile takes nearly three seconds.

None of this needs a write barrier, because an Elm object can never point at a younger one. Concurrent collectors in other runtimes, such as the JVM's, rely on barriers to keep the mutator and the collector consistent; eco's relies on immutability instead. See [The garbage collector](/docs/garbage-collector) and [Model-checking the collector](/docs/concurrency-models).

## How we measure, and the caveats

- **Run-time benchmarks.** The figures come from one full run, and a second gave the same total to within 1%, with the same three losses. They compare the public 0.3.0 nightly with Elm 0.19.1, built with `--optimize` and run on Node 26, on a Linux desktop with an Intel Core i7-14700K. Each workload runs on each side in a process of its own, with 3 warm-up runs and then 11 timed runs, and we report the median. eco times itself with `Time.now`, which has a resolution of 1 ms, so the fastest workloads carry a few per cent of timing granularity. The suite's other workloads, each written to watch one eco optimisation, are left out because they would flatter eco.
- **Compile-time and pause figures** come from the compiler compiling itself on one Linux workstation. The machine drifts (an unchanged binary has measured 10% apart in a single session), and the compiler's own source changes between measurements, so treat them as rough.
- **What we do not publish.** We have no fair comparison of the native compiler against the JavaScript-hosted compiler, because they have never been measured on the same engine and date. We make no claim about it.

## Where native results differ from Elm

eco aims to give the answers stock Elm gives. In a few places it does not, and a program moved from the browser can meet them:

- **`Int` is a 64-bit integer.** In Elm an `Int` is a JavaScript number, exact up to 53 bits. In eco `9007199254740993` stays itself, where JavaScript rounds it to `9007199254740992`, and arithmetic wraps at 64 bits. An `Int` is also always a whole number: `2 ^ -1` is 0 in eco and 0.5 in Elm, which does not stop to ask whether 0.5 is an `Int`.
- **`Bitwise` works on 64 bits.** Elm defines it on 32-bit integers, so `Bitwise.shiftRightZfBy 0 -1` is 4294967295 in Elm and -1 in eco, and `Bitwise.shiftLeftBy 31 1` is negative in Elm and positive in eco. Hashing and crypto code that relies on 32-bit wrap-around needs explicit masks. For the same reason `elm/random` produces a different sequence from the same seed.
- **Case mapping goes one character to one character.** `String.toUpper "ß"` is `"SS"` in Elm and `"ß"` in eco. Letters with a single-character counterpart, such as é and É, behave the same.
- **Running out of stack ends the program.** Deep recursion that is not a tail call goes further in eco than in a JavaScript engine, but where JavaScript throws an exception, eco crashes.

The compiler repository keeps [the full list](https://github.com/eco-lang/eco-compiler/blob/master/design_docs/elm-divergence.md), including cases still to be decided, such as how `compare` should order NaN.

## Further reading

- [Optimisations](/docs/optimisations) — what eco does to get these numbers.
- [The garbage collector](/docs/garbage-collector) — how the barrier-free collector works.
- [Bytes fusion](/docs/bytes-fusion) — the optimisation behind the bytes-static result.
- [Why eco](/docs/why-eco) — the project in brief.
- The full design document: [Garbage collector theory](https://github.com/eco-lang/eco-compiler/blob/master/design_docs/theory/runtime/garbage-collector.md)
- Source: [`examples/benchmarks`](https://github.com/eco-lang/eco-compiler/tree/master/examples/benchmarks), [`benchmarks`](https://github.com/eco-lang/eco-compiler/tree/master/benchmarks)
