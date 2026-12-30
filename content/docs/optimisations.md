---
title: "Optimisations"
description: "Every optimisation eco performs, grouped by the stage of the compiler, backend or runtime that does it, with a short example of each."
section: "Introduction"
sectionOrder: 1
order: 5
---

An optimisation can only use what is known at the point it runs. Some facts are known within one module, some only once types are concrete, some only once the whole program is linked, and some only in the machine code. Each of eco's optimisations therefore runs at the earliest stage that has the fact it needs, and this page lists them in that order, each with a sentence or two and a link to the article that explains it.

> **Background**
> - [Monomorphization](/docs/glossary#monomorphization): making one copy of a generic function for each type it is used at.
> - [Lambda set](/docs/glossary#lambda-set): the set of functions that can reach a particular call through a function value.
> - [Boxed and unboxed](/docs/glossary#boxed-and-unboxed): a value stored behind a pointer to a heap object, or held directly in a register or field.
> - [Nursery and eden](/docs/glossary#nursery-and-eden): the area where new objects are allocated, and collected young.
> - [Write barrier](/docs/glossary#write-barrier): extra code a garbage collector adds to every pointer store.

One principle runs through all of them: we judge an optimisation by the work it removes, not by how clever it is. A copying collector makes short-lived objects almost free and copies only those that survive into the old generation, so an optimisation that saves allocations can still change nothing in run time unless it also reduces what is retained. That lesson took a few experiments to learn.

The examples below are real output from eco 0.3.0, with attributes trimmed, the long numbers in names shortened to `…`, and inlining turned off (`ECO_INLINE_THRESHOLD=0`) so that small functions stay visible. They are what `--optimize` builds. Development mode leaves out several of these optimisations, because in an edit-compile loop the time that counts is the compiler's. [A tour through the compiler](/docs/tour) shows many of them in the context of one whole program.

## Before types are concrete

These run before any function is specialized, on one module at a time or on the linked program, and every rewrite keeps the type the checker recorded. See [Local optimization](/docs/local-optimization).

**Decision trees.** A `case` is compiled into a tree of tests in which each part of the value is examined at most once. A complete match needs no final test, because in a `case` over three constructors the third is whatever is left.

**Tail calls become loops.** A function that calls itself in tail position becomes a loop. `sumTo acc n = if n <= 0 then acc else sumTo (acc + n) (n - 1)` comes out as an `scf.while` loop that carries its arguments as `i64` values, with no call and no stack growth.

**Operator rewrites.** `&&` and `||` become conditionals, so the right-hand side is only evaluated when needed, and `|>` and `<|` become plain calls with no function value in between.

**Merging function boundaries.** `adder a = \b -> a + b` is written as a one-argument function that returns a function. eco merges the two levels into one two-argument function, `BStage_adder_$_… : (i64, i64) -> i64`, so a full call to `adder` builds no intermediate closure. It merges only when that would not repeat costly work.

**Alias forwarding and eta-expansion.** A definition that only names another, such as `dup = twice`, disappears, and references to it go to `twice` directly. A definition that is a partial application, such as `inc = adder 1`, is rewritten to take its missing argument, so `inc` becomes a one-argument function that calls `adder` directly:

```mlir
^bb0(%_eta0: i64):
  %1 = "arith.constant"() {value = 1 : i64} : () -> i64
  %2 = "eco.call"(%1, %_eta0) <{callee = @BStage_adder_$_…}> : (i64, i64) -> i64
  "eco.return"(%2) : (i64) -> ()
```

## Whole program

These need every module linked, starting from `main`. See [Global optimization](/docs/global-optimization).

**Monomorphization.** Every generic function is copied once for each type it is used at, so each copy can be compiled for exactly the values it handles. `add : number -> number -> number`, used only on `Int`, becomes one function of type `(i64, i64) -> i64`. See [Monomorphization](/docs/monomorphization).

**Numbers are never boxed.** An `Int`, `Float` or `Char` is a raw machine value everywhere: in registers, in the fields of records, constructors and list cells, in closures, and in what the runtime carries for tasks and messages. There is no slow path that boxes one, and a program that tried would stop with an error. See [Value representation](/docs/value-representation).

**Constructors without objects.** Many constructor values are stored without a heap object. A wrapper such as `type Id = Id String` is stored as its field. `Just x` can be the word of `x`, with a reserved word for `Nothing`. A constructor of a larger type can be its field's pointer with the constructor's number in spare bits. Here is a function that takes a `Maybe Id` and returns the string inside, or `"none"`:

```mlir
^bb0(%found: !eco.value):
  %1 = "eco.is_word"(%found) {constant = 2, index = 1023} : (!eco.value) -> i1
  %4 = "eco.case"(%1) ({
        %2 = "eco.string_literal"() {value = "none"} : () -> !eco.value
        "eco.yield"(%2) : (!eco.value) -> ()
  }, {
        "eco.yield"(%found) : (!eco.value) -> ()
  }) {case_kind = "bool", tags = array<i64: 1, 0>} : (i1) -> !eco.value
  "eco.return"(%4) : (!eco.value) -> ()
```

Unwrapping `Just (Id s)` is the empty branch: `%found` already is the string. See [Constructor representation](/docs/constructor-representation).

**Lambda-set specialization.** For every call through a function value, eco works out which functions can arrive there, and when only one can, the call goes straight to it. A higher-order function also gets a copy of its own for each known function passed to it. See [Lambda-set specialization](/docs/lambda-set-specialization).

**Inlining and pruning.** After monomorphization, small specializations are inlined into their callers, and those left without references are removed. A function that calls one of its own parameters, such as `twice f x = f (f x)`, gets a larger budget, because inlining it lets the function it was given be called directly.

**Folding a known `case`.** Inlining often leaves a `case` on a value that was built just above it. When the constructor is known, the `case` becomes the one branch that can run, and the value is dropped if nothing else needs it.

**Direct and fast calls.** Each call through a function value is given a call kind. Either the callee is one known function and is called at its fast entry point, or its arity is known, or nothing is known and the call is generic. Even a generic call first compares the closure's header with the arguments it has, and skips the runtime's apply routine when they fit. See [Closures and calls](/docs/closures-and-calls).

**Constant data built once.** A list, tuple, record or constructor made only of literals is moved out of the function that mentions it and built the first time it is needed. A function that returns `[ 1, 2, 3, 4 ]` then contains a reference where the four cells were:

```mlir
%3 = "eco.call"() <{callee = @BSpan_hoist_$_…}> : () -> !eco.value
```

**One hash per key.** When a function hashes the same value more than once, as a dictionary lookup followed by an insert does, the hashes are merged into one. See [Hashing any value](/docs/value-hash).

## Code generation

These happen while the program is written out as MLIR. See [MLIR generation](/docs/mlir-generation).

**Unboxed tuple returns and split parameters.** A function whose result is a tuple, or a small value with one constructor, gets a second entry that returns the fields separately, and one that takes such a value gets an entry that receives its fields as separate arguments. `divMod a b = ( a // b, modBy b a )` and `magnitude ( x, y ) = x * x + y * y` are called like this:

```mlir
%3, %4 = "eco.call"(%1, %2) <{callee = @BAgg_divMod_$_…$sret}> : (i64, i64) -> (i64, i64)
%9 = "eco.call"(%7, %8) <{callee = @BAgg_magnitude_$_…$psplit}> : (i64, i64) -> i64
```

The tuple in between exists only as an SSA value, never on the heap.

**Span fusion.** Strings, lists, arrays and byte buffers all keep their elements in runs, and eco compiles the library's loops over them in place instead of calling a library function that calls back for each element. `String.foldl`, `List.map`, `Array.map` and their relatives become loops with the callback inside, where LLVM can inline it. Shorter operations such as `String.slice`, `String.startsWith` and `++` get an inline path for the common case. See [Span fusion](/docs/span-fusion).

**Bytes fusion.** Encoders and decoders from `elm/bytes` whose shape can be read at compile time become direct reads and writes on a buffer, a [reification](/docs/reification) of the library's opaque types. An encoder of three bytes becomes one allocation and three writes:

```mlir
%4 = "arith.constant"() {value = 3 : i32} : () -> i32
%5, %6 = "eco.span.alloc"(%4) : (i32) -> (!eco.value, !eco.span.cursor<bytes, u8>)
%7 = "eco.span.write"(%5, %6, %1) : (!eco.value, !eco.span.cursor<bytes, u8>, i64) -> !eco.span.cursor<bytes, u8>
%8 = "eco.span.write"(%5, %7, %2) : (!eco.value, !eco.span.cursor<bytes, u8>, i64) -> !eco.span.cursor<bytes, u8>
%9 = "eco.span.write"(%5, %8, %3) : (!eco.value, !eco.span.cursor<bytes, u8>, i64) -> !eco.span.cursor<bytes, u8>
"eco.span.finish"(%5, %9) : (!eco.value, !eco.span.cursor<bytes, u8>) -> ()
```

See [Bytes fusion](/docs/bytes-fusion), and [Performance](/docs/performance) for what it is worth.

**Top-level constants.** A top-level value with no arguments is computed once, on first use, and kept. When its body is a number or small closed arithmetic, it is instead written out at every place that uses it, so LLVM can fold it away entirely.

## Backend

These happen in the C++ backend and LLVM. See [The backend](/docs/backend) and [Lowering passes](/docs/lowering-passes).

**Simplification of eco operations.** Some values are built only to be taken apart. A closure that is created and then completed becomes a direct call, a `case` on the result of `compare` becomes plain comparisons with no `Order` value, and a `case` on `String.uncons` builds neither the `Maybe` nor the pair.

**List loops.** A loop that builds a list with `::` collects its elements on a scratch stack and builds the list once at the end. A loop that walks a list steps through a block of elements by index, without allocating a view for each tail.

**Inline bump allocation.** Allocating a fixed-size object is a pointer bump and one compare, inlined into the compiled code. Neighbouring allocations share one compare, and a caller can make the check on behalf of the functions it calls.

**Functions that never collect.** A function that provably cannot start a garbage collection is marked, and calls to it need none of the bookkeeping that lets the collector find pointers on the stack.

**Fast paths as markers.** The lowering emits allocations, field reads, constructor tests and some other fast paths as calls to marker functions, such as `__eco_alloc_inline`. They are expanded into inline code just before statepoint rewriting, the step that records which stack values are heap pointers. The common case is then not a call at all, and needs no record.

**Parallel LLVM partitions.** A large program is split into partitions that LLVM compiles on separate threads. Small functions that cannot collect are copied into every partition that calls them, so how the program was split does not decide what gets inlined.

**Hot code compiled again.** Under `eco run`, a function is first compiled quickly and without optimisation, when the program first calls it. The functions that turn out to be busy are compiled again in the background with full optimisation, and the running program moves over to them. This is [tiering](/docs/glossary#tiering), and it works on Linux. See [Running without building](/docs/eco-run).

**Guarded inlining.** The first version of a function also records which functions its unknown calls reach. When one or two dominate, the second version tests for them and calls them directly, so LLVM can inline them. The test is made at every call, so a wrong guess costs one comparison and never a wrong answer.

## Runtime

See [The runtime](/docs/runtime), [The garbage collector](/docs/garbage-collector) and [Runtime data structures](/docs/data-structures).

**A generational collector without a write barrier.** In Elm an object never changes after it is built, so an old object can never come to point at a younger one. The generational collector therefore needs no write barrier, and compiled code stores pointers with plain stores.

**Concurrent marking and parallel minor collections.** The old generation is marked on background threads while the program runs, young collections are shared among several threads, and survivors are moved to the old generation in the background. Most pauses therefore do not grow with the size of the old generation.

**Large data stays put.** The contents of a large string or byte buffer are kept apart from its header and never move, so a collection does not copy them. Top-level constants and literals go to a permanent space that the collector never visits.

**String and list forms.** A string can be a flat array, a slice of another string or a rope joining two, so taking a long slice and repeated `++` do not copy. ASCII text is held at one byte per character. A list can mix single cons cells with views over dense arrays, which bulk operations such as `reverse` and `append` produce. Both are [reifications](/docs/reification): the types mean what they always did, but are built differently.

**Search and case mapping without intermediate copies.** `String.contains` and its relatives test a block of positions at once and search a rope piece by piece, copying it flat only if it is searched again. `String.toUpper`, `toLower` and `reverse` allocate one result and fill it straight from the source, whatever form the source has.

**Hashes that are kept.** A long string remembers its hash, and the hash of a joined string can be worked out from the hashes of its parts without reading them again. The `Hash` module in `eco/system` lets a program do the same for any value it uses as a key more than once. See [Hashing any value](/docs/value-hash).

## Further reading

- [A tour through the compiler](/docs/tour) — many of these optimisations, seen in one program's real output.
- [Performance](/docs/performance) — what they add up to on the benchmark suite.
- [Global optimization](/docs/global-optimization) — the whole-program stage, where most of these run.
- [The garbage collector](/docs/garbage-collector) — the generational collector and why it needs no write barrier.
- The full design document: [Global optimization theory](https://github.com/eco-lang/eco-compiler/blob/master/design_docs/theory/compiler/global-optimization.md)
- Source: [`compiler/src/Compiler/PreMono`](https://github.com/eco-lang/eco-compiler/tree/master/compiler/src/Compiler/PreMono) (before monomorphization) and [`compiler/src/Compiler/MonoOpt`](https://github.com/eco-lang/eco-compiler/tree/master/compiler/src/Compiler/MonoOpt) (after it)
