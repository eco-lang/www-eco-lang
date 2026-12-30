---
title: "The build driver"
description: "How eco's build driver takes a project on disk to a finished program: the output name picks the form, a mode picks the defaults, modules compile in parallel, and the same Elm source runs on every host."
section: "The compiler"
sectionOrder: 2
order: 12
---

The build driver decides what has to be built and leaves how to build it to the compiler's phases. It is written in Elm, a language that cannot open a file or start a process, and it has to run in four different places: built by stock Elm, as eco's own JavaScript, as native code, and on a Java virtual machine. It also has to compile a program as large as the compiler without running out of memory. Those facts shape most of its design.

> **Background**
>
> - A [kernel](/docs/glossary#kernel) is a built-in library function implemented in JavaScript or C++ rather than Elm; host facilities reach the driver through kernels.
> - A [fixed point](/docs/glossary#fixed-point) is the state where a compiler, rebuilt from its own source by itself, produces identical output; it is how the self-compile is checked.
> - [Monomorphization](/docs/glossary#monomorphization) is the first of the whole-program steps that run after the per-module compile.

## The output name chooses the form

One argument decides what a build is, the name of its output:

| Output | What is built |
|---|---|
| `main.js`, `index.html` | JavaScript, from Elm's own generator |
| `main.mlir` | the program in eco's intermediate language |
| `main.o`, `main.so`, `main.node` | an object file, a shared library, a Node addon |
| `main.jar` | a runnable jar, by an `eco` with the [JVM backend](/docs/jvm-backend) |
| any other name | a native executable |
| none, with `eco run` | no executable; the program starts at once |

The first row uses the untyped form of every module and package, and all the others use the typed form ([The compiler](/docs/compiler)). A build writes only the form its output needs, because the other would never be read. The price is a rule for every reuse decision: a cached module counts only if the form this build needs is there.

## Two modes, and what a mode is

*Development mode* is for the edit loop, where the compile must be fast. *Optimised mode*, chosen with `--optimize`, is for releases, where the program must be. For typed output, a mode is only a set of defaults. These are the main ones:

| | Development | `--optimize` |
|---|---|---|
| LLVM optimisation level | 0 | 2 |
| [Lambda-set specialization](/docs/lambda-set-specialization) | off | on |
| [Bytes fusion](/docs/bytes-fusion) | off | on |
| Eta-expansion ([Local optimization](/docs/local-optimization)) | off | on |
| Uses of `Debug` | allowed | refused in the project's own modules, unless `--debug` is given too |
| Caches kept for the next build | yes | no |

The settings are decided in layers, each changing only what it names: the mode's defaults, then an `eco-config.json` file beside `elm.json`, then environment variables, then command line flags. A user can therefore take one setting of the other mode, such as `--opt-level=2` in a development build. A jar always starts from the optimised defaults.

No pass asks which mode it is in. If passes did, each would have two behaviours to test. A mode may change how fast a program runs and never what it does, so steps that correctness depends on are on in both. Refusing `Debug` is a rule of the command, as in Elm, and not a difference inside a pass.

JavaScript output does not read these settings. It keeps Elm's three modes, described in [JavaScript output](/docs/javascript-output).

## How a build runs

![How the build driver runs a build](/images/docs/build-driver-pipeline.svg)

The driver finds the project's root, settles the mode and the settings, and then passes through three stages.

**Project details.** This is the cached record of everything outside the project's own modules: the solved dependency versions, the built packages, and the last known state of each local module. It is made again when `elm.json`, the settings or the compiled form changes. eco's own library packages are not in the public package registry. The driver finds them beside the installed compiler, or in a directory named with `--local-package`, copies each into the user's package cache under a fingerprint of its source, and builds it there. A changed package therefore gets a directory of its own, and a build still reading the old one is not disturbed.

**Crawl and compile.** The driver follows imports outward from the entry modules and starts a task per module. Every task waits on the results of the modules it imports and proceeds as soon as they are ready. Independent modules compile in parallel without a separate scheduler, because the import graph already is one. A module whose source and imports have not changed is taken from the cache.

**Generation.** For JavaScript the driver hands the untyped graphs to the Elm generator. For every other output it loads the typed graphs of all modules and packages, runs the whole-program steps, and writes MLIR. The list of steps lives in the compiler and not in the driver, so the compiler's tests run the same ones. An MLIR file is then finished. For a native output the driver calls the C++ [backend](/docs/backend) inside the same process to lower and link. For [`eco run`](/docs/eco-run) it writes a hand-off file and, on Linux and macOS, replaces its own process with the program.

What each stage may reuse from an earlier build, and why the answer can never change the output, is the subject of [Incremental builds](/docs/incremental-builds).

## One collection before linking

By the time the front end hands over to the backend, most of its heap is garbage, but the runtime does not return freed memory to the operating system on its own. Just before the native backend starts, the driver therefore asks for one major collection that hands freed memory back. Without it, compiling the compiler comes close to exhausting a machine with 15 GB.

The collection only helps if nothing still points at the dead data, so the driver takes care not to hold any. Progress messages carry results without their payloads, per-module slots are dropped after their last read, and MLIR is written in batches.

> **Designs we didn't use.** Collections at the boundaries between front-end phases would lower resident memory between phases. They do not lower the peak and each costs seconds, so the driver makes none.

## The cache on disk

Everything cached for a project lives in its `eco-stuff` folder, under a directory named after the compiler version, so a compiler never reads another version's cache. Development mode has a directory of its own inside that, because switching modes would otherwise rebuild everything each time. Compiled packages live under the user's home directory and serve both modes, since compiling a module reads no settings.

Files are written under a temporary name and renamed into place, so a crash never leaves half a file. Nothing locks the cache, however. Two builds of one project running at the same time must each be given a directory with `--builddir`:

```bash
eco make src/Server.elm --output=server --builddir=server &
eco make src/Client.elm --output=client --builddir=client &
```

Each directory is a complete cache, so the first build in a new one compiles every module of the project. eco's own end-to-end tests work this way, compiling many programs side by side.

## Several hosts, one source

Stock Elm builds the compiler first, and that build runs under Node. The compiler then builds itself as JavaScript and after that as native code ([The compiler compiles itself](/docs/bootstrap)), and it can also be built as a jar. Fixed-point checks compare what successive compilers produce, so all hosts have to behave alike.

Every host facility therefore goes through an eco package whose functions end in a kernel for each host. Files, the console, the environment, processes and HTTP come from the same [system library](/docs/system-libraries) that any eco program can use, so the compiler exercises what users get. A small private package supplies what no ordinary program needs, such as the explicit collection above and the call into the backend.

Stock Elm is the awkward host, because it refuses to compile kernel code outside Elm's own packages. For that one build we generate copies of the modules with placeholders where the kernels belong, and a script links the same JavaScript kernels into Elm's output. That is less tidy than a second implementation written in plain Elm, but there is nothing to keep in step.

Errors cross the kernel boundary as a plain tuple, such as a tag, a path and a message. The compiler decides how records are laid out, so hand-written kernel code cannot build a structured error that is sure to match.

## Further reading

- [Incremental builds](/docs/incremental-builds) — what is reused from one build to the next.
- [The compiler](/docs/compiler) — the phases the driver calls, and the typed and erased paths.
- [The backend](/docs/backend) — what the in-process native handoff runs.
- [The compiler compiles itself](/docs/bootstrap) — why the driver must run on several hosts.
- The full design document: [Build driver theory](https://github.com/eco-lang/eco-compiler/blob/master/design_docs/theory/compiler/build-driver.md)
- Source: [`compiler/src/Builder`](https://github.com/eco-lang/eco-compiler/tree/master/compiler/src/Builder)
