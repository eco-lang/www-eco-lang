---
title: "How we know it works"
description: "How eco is tested, from checkers that walk the compiler's intermediate forms to whole programs, hand-written MLIR fixtures, property tests on random heaps and weak-memory model checking, each layer aimed at the bugs the others cannot see."
section: "Getting it right"
sectionOrder: 5
order: 1
---

A compiler bug is cheapest to find with the check closest to where it was made. A phase that breaks its contract can still produce a program that prints the right answer, a wrong lowering of one operation can hide among the hundreds a real program uses, and a race between collector threads may show up once in a million runs. eco therefore has no single test suite. Each class of bug gets the cheapest check that can catch it, and no layer tries to catch everything.

> **Background**
>
> - [MLIR](/docs/glossary#mlir): the compiler framework whose textual form sits between eco's Elm-written front end and its C++ back end.
> - [SSA](/docs/glossary#ssa): the form in which every value is defined exactly once and referred to by name.
> - [JIT and AOT](/docs/glossary#jit-and-aot): running compiled code straight from memory, or producing a native executable first.
> - [Fixed point](/docs/glossary#fixed-point): a compiler that, rebuilt with itself, produces itself again byte for byte.
> - [Model checking](/docs/glossary#model-checking): exploring every interleaving of a small concurrent system to see whether a property can fail.

## What each layer can see

The useful question about a test is what it can see and what it cannot. This table is how we decide where a new test belongs.

| Layer | Catches | Misses |
|---|---|---|
| Checkers over the compiler's intermediate forms | A broken intermediate form, at the phase that broke it | Anything about the running program |
| Whole programs with expected output | Wrong output, crashes, collector bugs under real code | Contract violations that happen to give the right output; rare thread schedules |
| Agreement between back ends and bootstrap stages | Divergence between two compilers or two back ends; nondeterminism | Bugs that every stage shares identically |
| Agreement between a build that reuses earlier work and a clean one | Stale results; output that depends on the order of work | Bugs a clean build has too; kinds of edit nobody listed |
| Hand-written MLIR fixtures | A wrong lowering of one operation; inputs no Elm program can produce | Whether the compiler ever emits that MLIR |
| Property tests on random heaps | Values lost, moved or corrupted by a collection | Races between threads |
| ThreadSanitizer, GenMC and the formal models | Data races, wrong memory orders, protocol races at small sizes | Bugs outside the modelled code; code too large for the checker |

Most of these tests are compiled by the compiler they check, so a bug present in every stage of the compiler could pass all of them, which is why agreement between stages counts as a layer of its own.

## Checkers that walk the compiler's output

The compiler is written in Elm, and its tests are too. A shared corpus of small Elm programs, built as syntax trees rather than source text, is compiled through the same list of whole-program steps that an optimised `eco make` runs. Then one checker per rule walks the form a phase produced: the canonical syntax tree, the typed graph, the monomorphic graph, the globally optimised graph, or the Elm data structure the compiler builds just before printing MLIR. A checker never runs the program. It asks a question that must hold for every program, such as whether any SSA name is defined twice.

```elm
expectSsaUniqueness : Src.Module -> Expectation
expectSsaUniqueness srcModule =
    case runToMlir srcModule of
        Err err ->
            Expect.fail ("Compilation failed: " ++ err)

        Ok { mlirModule } ->
            violationsToExpectation (checkSsaUniqueness mlirModule)
```

From the compiler's test suite, the check that no generated function redefines a visible name. The check knows nothing about the corpus, so a program written to test one rule is checked against all of them. A program that fails to compile fails the check; it does not count as a pass with nothing to inspect.

The rule that makes this suite worth running is that it compiles exactly as production does. A harness that assembled its own pipeline could skip a pass, and would then vouch for code no user runs. A small script fails the test run if the harness calls a compiler pass directly. Fuzzing varies only the structure of programs: the compiler treats the literal `42` and the literal `7` alike, so random leaf values reach no new code.

A second, negative corpus holds programs the compiler must reject. Each names the stage that has to reject it and the report it has to give, because a program turned away by the wrong stage for the wrong reason proves little.

## Whole programs that carry their own answer

The representation rules, such as which values a closure stores unboxed, are broken at the boundary between the generated code and the runtime, and that boundary is exercised only when a real program runs. A whole-program test is an ordinary Elm program that logs values with `Debug.log` and lists the lines it must print in comments:

```elm
module CaseTupleTest exposing (main)

{-| Test case expression on tuples.
-}

-- CHECK: pair1: "both zero"
-- CHECK: pair2: "x is zero"
-- CHECK: pair3: "y is zero"
-- CHECK: pair4: "neither zero"

import Html exposing (text)


describePair pair =
    case pair of
        (0, 0) -> "both zero"
        (0, _) -> "x is zero"
        (_, 0) -> "y is zero"
        _ -> "neither zero"


main =
    let
        _ = Debug.log "pair1" (describePair (0, 0))
        _ = Debug.log "pair2" (describePair (0, 5))
        _ = Debug.log "pair3" (describePair (3, 0))
        _ = Debug.log "pair4" (describePair (1, 2))
    in
    text "done"
```

A test from the language corpus. The file is the whole test: no C++ names it, and the runners find it by its directory. Because the expected output lives in the source, no reference implementation is needed and the same file runs unchanged on every back end. Programs that use eco's system library can also state the exit status they must return and text to feed on standard input.

Several runners share this corpus and differ in what a pass proves. The JIT runner checks behaviour. The AOT runner compiles each program to a native executable, so it also covers the linker and the start-up code. Another runs the programs under [`eco run`](/docs/eco-run), where functions are compiled as they are first called, and one runs them on [the JVM backend](/docs/jvm-backend). A JavaScript runner runs the system-library programs under Node, because that library promises the same Elm interface on both back ends. A stress runner scales programs up with start-up flags for size and duration, so the collector runs for a long time under real code. Conformance scripts point the third-party Autobahn WebSocket and h2spec HTTP/2 suites at an example server.

An expected line written by hand can itself be wrong, and the only authority on what Elm does is Elm. The programs that say what Elm does are therefore kept apart from those that test what only eco has, and the stock Elm compiler can run the first kind to check the tests. Where eco differs on purpose, as with 64-bit integers, the program goes into a suite of deliberate differences with eco's answer as the expected one.

Every program runs in its own freshly spawned child process, under a watchdog. A crash, a hang or a corrupted heap then fails one test and not the run.

## MLIR fixtures for one operation at a time

A fixture is a small hand-written MLIR file fed straight into the back end, with no Elm compiler involved. It names the stage at which the back end stops and the text the output must or must not contain, in the style of LLVM's FileCheck. A division has to be run, while the fact that a small tuple allocates nothing shows only in the lowered code. Here is the heart of one:

```mlir
    %d = eco.int.div %min_int, %neg1 : i64
    eco.dbg %d : i64

    %r = eco.int.remainderby %neg1, %min_int : i64
    eco.dbg %r : i64

    %m = eco.int.modby %neg1, %min_int : i64
    eco.dbg %m : i64

    %zero = arith.constant 0 : i64
    return %zero : i64
  }
}

// CHECK: [eco.dbg] 4242{{$}}
// CHECK-NEXT: [eco.dbg] -9223372036854775808{{$}}
// CHECK-NEXT: [eco.dbg] 0{{$}}
// CHECK-NEXT: [eco.dbg] 0{{$}}
```

From the fixture that divides the smallest 64-bit integer by −1 (trimmed: the constants and the marker print are omitted). In LLVM, signed division of `MIN_INT` by −1 is undefined behaviour, and on x86 it traps. The fixture also shows how an expected line can fool its author. An older fixture computed `MIN_INT // -1`, printed garbage and passed, because its expected text was satisfied by an *earlier* line of output. Here each line is tied to the one before with `CHECK-NEXT` and anchored at its end, so every result is checked where it is printed. [The numbered invariants](/docs/invariants) follows the rule behind it, that integer division never fails, through the code.

Fixtures reach what no Elm program can. The front end checks a program before it becomes MLIR, so no source can produce a record one field past the heap's limit, a closure with too many arguments, or a malformed operation the dialect's verifier must reject. Each limit has a fixture at the limit that must compile and a twin one past it that must be rejected. The cost is that a fixture says nothing about whether the compiler ever emits its MLIR, so a new lowering gets both a fixture and an Elm program that reaches it from source.

## The runtime: random heaps, races and weak memory

Most runtime unit tests are properties, checked with the RapidCheck library: generate a random graph of heap objects, root it, collect, and compare a snapshot of the reachable graph before and after.

```cpp
Testing::TestCase testMinorThenMajorGCSequence("Roots survive minor then major GC sequence", []() {
    Testing::rcCheck([](const HeapGraphDesc& graph) {
        auto& alloc = initAllocator();
        std::vector<void*> objects = allocateHeapGraph(graph.nodes);
        RC_ASSERT(!objects.empty());
        GraphRoots roots = setupRootsFromGraph(alloc, graph, objects);
        RC_ASSERT(!roots.empty());

        HeapSnapshot snapshot;
        snapshot.capture(objects, roots.ptrs);

        for (u32 i = 0; i <= PROMOTION_AGE; i++) {
            alloc.minorGC();
        }
        alloc.majorGC();

        bool valid = snapshot.verify(roots.ptrs);
        RC_ASSERT(valid);
    });
});
```

From the allocator's property tests (trimmed: one line of test set-up removed). Heap layout is a combinatorial space of object kinds, unboxed-field bitmaps and shapes, and hand-written cases cover little of it. The snapshot is the oracle, so no separate model of the heap is needed.

Property tests almost never produce a rare thread schedule, so three more tools cover concurrency, each filling a gap in the one before:

- **ThreadSanitizer** compiles the real allocator, with only stack unwinding stubbed out, and drives it with a synthetic program while background markers and helpers run. Some harnesses force one known interleaving, so that the race shows on every run.
- **The [formal models](/docs/concurrency-models)** explore every interleaving of each collector protocol at small sizes, but they assume every thread sees writes in one global order.
- **GenMC** closes that gap for small pieces of code. It explores every execution that the C11 memory model allows of a small program built from the real allocator headers. This matters on ARM, where a relaxed atomic can be seen out of order.

GenMC found no new defect in eco's code, and it confirmed two races that the models and code reading had already found.

Every concurrency defect any tool finds gets a guard that replays it. While the defect is open the guard is an expected failure, and one that starts passing fails the run. Each fix is checked by reverting it and watching the guard fail again.

## Agreement instead of answers

Some checks need no expected output at all. An equivalence check compiles a set of test programs with two builds of the compiler, one running as JavaScript and one native, and compares the MLIR byte for byte. Any difference is a bug in one of them. The bootstrap adds two fixed points, one for the JavaScript-hosted compiler and one for the native one, described in [The compiler compiles itself](/docs/bootstrap).

Reuse between builds is checked the same way. Nobody can write down the bytes a build with a cache should produce, but a clean build defines them. So each check prepares some history of edits, builds, and compares the result with a clean build. It also requires that the cache was used, because a build that reused nothing would pass without showing anything. [Incremental builds](/docs/incremental-builds) explains the rule being checked.

## Every check must be able to fail

A check that cannot fail is worse than none, because it reports success without evidence. We hold every layer to the same rule:

- Each formal model and each GenMC driver comes with mutants, deliberately broken variants that must be rejected with a named failure.
- An unknown `CHECK-` directive in a fixture or a program is an error, because skipping a misspelled one would leave a test that asserts nothing.
- A replay guard that never reaches its scenario reports "not reached" rather than passing.
- A test that expects a rejection must match the actual error, not just any failure.

Not every test meets the rule. A review of our own tests found some that would pass with the fault they are named after, such as a test that a value survives a collection in which nothing has to survive one. Such a test has to be rewritten, and until then its name claims more than it checks.

## How much there is

At the time of writing: about 2,200 whole-program tests (about 690 of them in the language corpus, 300 for the system library, 225 that the compiler must reject and 115 stress programs), about 550 MLIR fixtures, about 177,000 lines of compiler tests in Elm, eight formal models of the collector and 62 GenMC driver rows.

## What runs by itself, and what we run by hand

A large suite says little if nobody runs it, so here is what continuous integration does on its own:

| Platform | Runs automatically |
|---|---|
| Linux | The compiler's tests, the runtime's tests, the MLIR fixtures, the whole programs through the JIT and as native executables, the stress programs, and the full bootstrap |
| macOS | The compiler's tests, the runtime's unit tests, the programs that must be rejected, and the bootstrap up to building `eco` |
| Windows | The compiler's tests, the runtime's unit tests, and the bootstrap up to building `eco` |

A fault that shows only on macOS or Windows is therefore caught there if it breaks a unit test or the compiler's build of itself, and otherwise not.

Several checks run on no platform until one of us asks for them:

- the formal models, GenMC and the ThreadSanitizer builds;
- most of the checks on reuse between builds, though the Linux bootstrap ends with one edit and rebuild of the compiler;
- the whole corpus under `eco run`, of which only a short list runs every time;
- everything for the JVM backend;
- the comparison of two compilers' MLIR, the corpus under stock Elm, and the WebSocket and HTTP/2 suites.

They stay out because of cost: a deep model check takes hours, and most reuse checks need a native compiler that only the bootstrap builds. The price is that a change can break what they guard while every automatic run stays green, so we keep a table of which kinds of change need which check. For the collector, a cheap hash check in every build also says when code that a formal model describes has changed ([Model-checking the collector](/docs/concurrency-models)).

> **Designs we didn't use.** We did not compare compiler output against golden copies. A correct change to one phase would break every later phase's tests, so the checkers test rules about the output instead.

## Further reading

- [Running Elm tests](/docs/eco-test) — `eco test`, for the tests of your own projects.
- [Model-checking the collector](/docs/concurrency-models) — the TLA+ models, their mutants and the canary that ties them to the code.
- [The numbered invariants](/docs/invariants) — the rules these checks enforce, with one traced from rule to test.
- [The compiler compiles itself](/docs/bootstrap) — the bootstrap chain and its two fixed-point checks.
- [The eco dialect](/docs/eco-dialect) — the operations the MLIR fixtures exercise and the verifiers that reject malformed ones.
- The full design document: [Verification theory](https://github.com/eco-lang/eco-compiler/blob/master/design_docs/theory/verification/verification.md)
- Source: [`test`](https://github.com/eco-lang/eco-compiler/tree/master/test) and [`compiler/tests`](https://github.com/eco-lang/eco-compiler/tree/master/compiler/tests)
