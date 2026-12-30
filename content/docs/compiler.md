---
title: "The compiler"
description: "An overview of eco's compiler: a per-module half that checks and caches typed code, a whole-program half that specializes it, and the parts that make up each half."
section: "The compiler"
sectionOrder: 2
order: 1
---

eco's compiler works in two halves with a cache between them. The first half looks at one module at a time and keeps everything the type checker learned about it. The second half sees the whole program at once and uses those types to turn polymorphic, higher-order Elm into code where every value has one concrete layout and most calls go straight to a known function.

> **Background**
> - [Monomorphization](/docs/glossary#monomorphization): making one copy of a polymorphic function for each concrete type it is used at.
> - [Lambda set](/docs/glossary#lambda-set): the set of functions that can reach a place that holds a function value.
> - [MLIR](/docs/glossary#mlir): a compiler framework for building intermediate languages; eco's own is the eco [dialect](/docs/glossary#dialect).

## Two halves

The per-module half parses a module, resolves its names, type checks it, runs Elm's pattern checks and applies the optimisations that do not need concrete types. Its output is one typed graph per module, which the build caches on disk. It depends only on the module's source and on what the module asks of its imports, so a module is compiled again only when one of those changes.

The whole-program half links the cached graphs into one typed program rooted at `main` and runs a fixed list of steps over it. It specializes every function to the concrete types it is used at, works out which functions can reach each call, chooses how each type is stored, inlines, removes what nothing reaches any more, settles how each call is made, and writes the result as eco-dialect MLIR for the [backend](/docs/backend).

![The parts of the eco compiler and what passes between them](/images/docs/compiler-pipeline.svg)

Two properties of Elm make the whole-program half safe. Elm has no side effects, so inlining, deleting unreachable code or copying a function for one type changes nothing a program can observe. The one exception is `Debug.log`, and every pass that could move or repeat a call to it follows an explicit rule. And the whole program is known, so the second half can start from `main` and see every use of every function. Languages with separate compilation and mutable state, such as C++ or OCaml, have to be more conservative on both counts.

## Compute each fact once, where it can be computed

Each fact is computed once, at the step that can compute it, and passed forward as data. That rule shapes the whole compiler. The type of every expression is a fact about one module, so the front end records it. The concrete types a function is used at, the functions that can reach a call and how each call is made are facts about the whole program, so the second half decides them. Later steps read these decisions and never derive them again, so two steps cannot disagree about the same fact. The backend follows the same rule one boundary further on: it reads the compiler's decisions as attributes on the dialect's operations.

## Typed or erased, chosen once per build

Stock Elm's optimiser throws types away, because JavaScript does not need them. eco's native path does need them. Rather than change Elm's optimiser, eco keeps a typed form of the optimised program beside Elm's erased one. MLIR files, native outputs, jars and `eco run` take the typed path. JavaScript and HTML take the erased path, Elm's own optimiser and generator, so the JavaScript eco writes for Elm code is what Elm writes. No output needs both forms, so a build makes only one.

Both paths share one constraint generator, which records each expression's solver variable only in typed mode. In our view one generator with a mode is the only safe arrangement. Two near-identical generators drift apart, until they report the same mistake at different places in the source.

## The parts

The typed path has these parts, roughly in the order a program passes through them.

- **[The front end](/docs/front-end)** is Elm's own parser, name resolution, type checker and pattern checks, kept faithful to Elm's error messages. Its one addition is that it keeps the type of every expression.
- **[Local optimization](/docs/local-optimization)** improves the program's shape before types are concrete: pattern matches become decision trees, self-recursion becomes loops, and calls are pointed at the function they really reach.
- **[Monomorphization](/docs/monomorphization)** starts from `main` and makes one specialization of each function for each concrete type it is used at, typing each one with the type checker's own unifier.
- **[Lambda-set specialization](/docs/lambda-set-specialization)** works out which functions can reach each call. It is not a separate pass: it runs inside monomorphization, in the same solver.
- **[Constructor representation](/docs/constructor-representation)** decides which constructor values need no object of their own. A wrapper around one field can be stored as that field.
- **[Global optimization](/docs/global-optimization)** inlines, regroups curried functions by the arguments they take, and records how every call is made.
- **[MLIR generation](/docs/mlir-generation)** writes the finished program out in the eco dialect. Staging, call kinds and constructor forms have been decided by then, so it only reads them.
- **[Bytes fusion](/docs/bytes-fusion)** and **[span fusion](/docs/span-fusion)** are fast paths inside MLIR generation. The first compiles `elm/bytes` encoders and decoders into direct buffer code, and the second does the same for library loops over strings, lists, arrays and bytes. Both are uses of [reification](/docs/reification).

Beside them sit [JavaScript output](/docs/javascript-output), Elm's original generator, and [the build driver](/docs/build-driver), which runs everything over a project. What a build takes over from the one before cuts across all the parts and has [a page of its own](/docs/incremental-builds).

## The build and the tests run the same steps

The whole-program half is a list of pure functions: number every variable, apply the pre-monomorphization rewrites, monomorphize, choose representations, inline and prune, then globally optimise, with checkers between the steps. The build and the test suites call the same functions in the same order, because a harness with its own copy of the pipeline drifts and ends up checking output the real compiler never produces.

## A build mode is only a set of defaults

eco has a development mode, where compile time matters most, and an optimised mode, where the program's speed does. The two differ only in the values the compiler's settings start from. Development mode leaves out steps whose only product is a faster program, such as lambda-set specialization and bytes fusion, and keeps everything that correctness needs. No pass asks which mode it is in, because then each pass would have two behaviours to test.

Only the whole-program half reads settings at all. A cached module therefore never depends on one, and both modes can share the same compiled packages.

## Compiler code must also run as JavaScript

The compiler is itself an Elm program, and before a native binary exists it runs under Node (see [The compiler compiles itself](/docs/bootstrap)), so the JavaScript engine's stack and heap limits apply to it. Recursion that grows with program size would overflow the stack on thousands of specializations, so graph algorithms use explicit work stacks and long chains such as `let` sequences are walked in tail-recursive loops that Elm compiles to plain loops.

The compiler's own source is the largest program we compile with it. Compiled natively, eco takes that source to MLIR in a little over a minute ([Performance](/docs/performance)).

## Further reading

- [A tour through the compiler](/docs/tour) — one small program followed through every stage.
- [The front end](/docs/front-end) — where the types come from.
- [Optimisations](/docs/optimisations) — every optimisation in one list.
- The full design document: [The compiler theory](https://github.com/eco-lang/eco-compiler/blob/master/design_docs/theory/compiler/compiler.md)
- Source: [`compiler`](https://github.com/eco-lang/eco-compiler/tree/master/compiler)
