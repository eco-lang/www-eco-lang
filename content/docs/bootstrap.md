---
title: "The compiler compiles itself"
description: "How eco's Elm-written compiler is carried from the stock Elm compiler, through JavaScript builds of itself, to a single native eco binary, with two fixed-point checks that the compiler rebuilds itself byte for byte."
section: "Getting it right"
sectionOrder: 5
order: 5
---

The eco compiler is an Elm program, and before eco exists the only thing that can compile Elm is the stock Elm compiler, which produces JavaScript. Every native `eco` binary therefore descends from a JavaScript one. The bootstrap is the chain of nine stages that makes that journey, and twice along the way it asks the compiler to rebuild itself and checks that the result is identical, byte for byte.

> **Background**
>
> - [Fixed point](/docs/glossary#fixed-point): a compiler that, compiled with itself, produces itself again unchanged.
> - [MLIR](/docs/glossary#mlir): the intermediate form eco's front end emits and its C++ back end lowers to machine code.
> - [Kernel](/docs/glossary#kernel): code in JavaScript or C++ that implements what Elm itself cannot express, such as reading a file.
> - [Monomorphization](/docs/glossary#monomorphization): making a separate copy of each polymorphic function for every type it is used at.

## The chain

![The bootstrap chain from the stock Elm compiler to one native eco binary, with the JavaScript fixed-point check at stage 4 and the native one at stage 8](/images/docs/bootstrap-chain.svg)

| Stage | Built by | Produces |
|---|---|---|
| 1 | Stock Elm 0.19.1, then a script that links in eco's kernels | The compiler as JavaScript |
| 2 | Stage 1 | The compiler as JavaScript, written by eco's own JavaScript generator |
| 3 | Stage 2 | The compiler as JavaScript again |
| 4 | Stage 3 | The compiler as JavaScript again, **which must equal stage 3's output** |
| 5 | Stage 3's compiler, after stage 4 passes | The compiler as MLIR, with lambda-set specialization switched off |
| 6 | The native back end | The first native compiler, lowered from stage 5's MLIR |
| 7 | Stage 6 | The compiler as MLIR with the default settings, and a native compiler lowered from it |
| 8 | Stage 7 | The same again, **which must equal stage 7's compiler** |
| 9 | The native back end, after stage 8 passes | One `eco` binary: stage 7's MLIR linked with the back end |

Each stage declares its inputs and outputs, and each check writes a stamp file that the next stage depends on. Building any stage builds everything before it, and editing any compiler or kernel source reruns the chain from the first stage that reads it. The compiler has exactly one prebuilt ancestor: the stock Elm compiler, downloaded at a pinned version and checked against a recorded hash. No prebuilt eco compiler is ever fed back in.

## Stages 1 and 2: escaping stock Elm

The compiler reads files and writes to the console through two of eco's own packages, whose functions end in kernels: JavaScript in the JavaScript stages and C++ in the native ones. Stock Elm accepts kernel code only from the Elm project's own packages, so it refuses these two as they stand.

Stage 1 gets round that with placeholders. A script writes copies of the modules the compiler imports, in which every kernel reference is a stub, and stock Elm compiles those. A second script then puts the real JavaScript kernels where the stubs were, and fails if a stub is left. We prefer this to a second, plain-Elm version of the input and output modules for stage 1 alone. That would be another implementation to keep in step, and stage 1 would exercise code that no later stage runs.

Stage 2 has that compiler build the compiler again, this time from the two packages themselves. Its output is the first written by eco's own JavaScript generator and not stock Elm's. Two compiler features exist mainly for this hop: compiling a package whose kernel code belongs to an author other than the Elm project, and taking a package from a directory on disk instead of the package registry.

Stage 1 is the only stage built without optimisation. The stubs use Elm's placeholder for unfinished code, `Debug.todo`, which optimised builds forbid. Nothing that ships contains its output, so the lost speed costs only build time.

## The JavaScript fixed point

Stages 3 and 4 each have the newest compiler build itself once more, and stage 4 compares the two results:

```cmake
# -- Stage 4b: JS fixed-point check (eco-boot-2.js == eco-boot-3.js)
set(ECO_BOOT_VERIFY_STAMP "${CMAKE_CURRENT_BINARY_DIR}/eco-boot-verify.stamp")

add_custom_command(
    OUTPUT ${ECO_BOOT_VERIFY_STAMP}
    COMMAND ${CMAKE_COMMAND} -E compare_files ${ECO_BOOT_2_OUTPUT} ${ECO_BOOT_3_OUTPUT}
    COMMAND ${CMAKE_COMMAND} -E touch ${ECO_BOOT_VERIFY_STAMP}
    DEPENDS ${ECO_BOOT_2_OUTPUT} ${ECO_BOOT_3_OUTPUT}
    COMMENT "Stage 4b: JS fixed-point check (eco-boot-2.js == eco-boot-3.js)"
)
```

From the compiler's build file. If two generations are identical, the compiler's output no longer depends on which compiler built it. This check covers everything written in Elm: parsing, type checking, optimisation and JavaScript generation. Stage 5 depends on the stamp, so no MLIR is produced by a JavaScript compiler that has not reproduced itself. Without that explicit edge the build tool would be free to start stage 5 as soon as stage 3's output existed, racing past the check.

## Stage 5: staying inside Node's heap

Where does the first MLIR come from? Every part of eco that emits it is Elm source, so the first MLIR the compiler ever produces has to come from the compiler running as JavaScript under Node. That self-compile is the heaviest step of the Node half of the chain. Every Node-hosted stage gets a heap of 16 GB, and with the compiler's default settings this step would need nearly all of it.

A compile that is short of heap does not always crash. As it nears the limit, V8 spends more and more of its time collecting garbage, and the compile can slow until it never finishes. A build that looks hung is harder to diagnose than one that fails, and more than once an optimisation that improved the native compiler has pushed this stage to that edge.

We keep it inside the limit in two ways. Stage 5 switches off [lambda-set specialization](/docs/lambda-set-specialization), the analysis that works out which functions can reach each call. It gives the best code, but with it a compile under Node needs about the whole heap and may not finish. Stage 5's only job is to produce a *correct* first native compiler, and nothing that ships is built from its output. And any new optimisation has to leave this stage under 16 GB, even if that means switching the optimisation off here. It is a real constraint, but we think bootstrapping from stock Elm is worth keeping: it means the compiler can be rebuilt from its own source without trusting an earlier eco.

Stage 5 also deletes the cached typed module files that specialization reads, because the JavaScript stages neither write nor invalidate them, and a stale one crashes specialization.

## The native fixed point

Stage 6 lowers stage 5's MLIR into the first native compiler. Stage 7 has it emit the compiler again, on the native host where Node's heap limit does not apply, so it uses the default settings, lambda sets included, and lowers that MLIR into a second native compiler. Stage 8 repeats the step and compares.

The native rounds see what the JavaScript ones cannot: the MLIR generator, the lowering passes, the runtime, the garbage collector and the C++ kernels all take part in a native self-compile. The bootstrap's failure log records bugs found there that no JavaScript stage could reach, such as stale nursery pointers after a change to the pass that rewrites calls so the collector can find roots, and heap corruption while encoding bytes.

On Linux stage 8 compares the two executables. On macOS and Windows the linkers embed timestamps or build identifiers, so the stage compares the two compilers' MLIR output instead, which states the same fact without depending on the linker. Either way the check needs every step to be deterministic: the compiler, its MLIR output and, on Linux, the linker must produce the same bytes from the same input.

A fixed point also means nothing unless both compiles really happen. eco can keep results from one build and [reuse them in the next](/docs/incremental-builds), and with that switched on, a stage that is run again could take its output from what it wrote earlier. The check would then compare a file with itself. The native self-compiles therefore run with the reuse caches for specialization and generated code turned off. Reuse has a check of its own at the end of the bootstrap: the compiler is edited and rebuilt with caches on, and the result must equal a clean build's.

The [JVM backend](/docs/jvm-backend) has a separate chain that makes the same check on a third host. The compiler is built as a jar, the jar compiles the compiler again, and the two must be identical. The nine stages don't include it, so it runs only when we ask for it.

## Stage 9: one binary, checked by use

Until stage 9, compiling a program takes two tools: the native compiler, which emits MLIR, and the back end, which lowers MLIR to an executable. Stage 9 lowers stage 7's MLIR, the version whose compiler passed stage 8, and links it with the back end into one `eco` binary, so a user installs one tool. It starts only after stage 8 has passed.

`eco` then compiles the compiler once, and the stage succeeds if that works. It does not compare the result with `eco` itself. Only `eco` embeds the LLVM and MLIR back end, so it and any compiler it produces differ by construction, and a byte comparison could never pass. The real native fixed point is stage 8's, on compilers that do not embed the back end.

## Tests inside the chain

Two end-to-end test suites run at the earliest stage that can run them. The JIT suite needs only the stage 1 compiler. The AOT suite needs the stage 3 compiler and the native back end, so it can run right after the JavaScript fixed point. The chain does not run either suite by itself. A self-compile takes tens of minutes, so when the suites are run in this order, a back-end regression is reported before the expensive native rounds start, and is pinned to the few stages before the gate that caught it. A separate check, run by hand, compiles the test programs of a fixed list of packages with the stage 2 JavaScript compiler and the stage 6 native compiler and compares the MLIR byte for byte; any difference is a bug in one of them.

> **Designs we didn't use.** We did not check a prebuilt eco compiler into the repository to start from: the chain would then trust a binary nobody can rebuild from source, which is the weakness Ken Thompson described in *Reflections on Trusting Trust*.

## Further reading

- [Incremental builds](/docs/incremental-builds) — the reuse that the self-compiles switch off, and how it is checked.
- [The build driver](/docs/build-driver) — what `eco make` does at each of these stages.
- [The backend](/docs/backend) — the native back end that lowers MLIR from stage 6 on.
- [Kernels](/docs/kernels) — the paired JavaScript and C++ kernels that let the same compiler run on both hosts.
- [How we know it works](/docs/verification) — the other test layers, and how the fixed points fit among them.
- The full design document: [Bootstrap theory](https://github.com/eco-lang/eco-compiler/blob/master/design_docs/theory/workflow/bootstrap.md)
- Source: [`compiler`](https://github.com/eco-lang/eco-compiler/tree/master/compiler)
