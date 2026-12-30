---
title: "The numbered invariants"
description: "Why eco keeps a catalogue of more than six hundred numbered rules linking its Elm-written compiler to its back ends and runtime, and how one rule, that integer division is total, is traced from its catalogue row to the lowering, the kernels and the tests that enforce it."
section: "Getting it right"
sectionOrder: 5
order: 4
---

eco is two programs that must agree on everything: a compiler written in Elm that emits MLIR, and a back end, runtime and kernels written in C++ that consume it. No type system spans that boundary. If the compiler and the runtime disagree about how a closure stores a `Bool`, both sides still compile and the program fails at run time. We therefore write the agreements down as numbered rules, about 660 of them at the time of writing, and code, tests and error messages quote a rule by its number.

> **Background**
>
> - [Lowering](/docs/glossary#lowering): rewriting high-level operations into lower-level ones, here from eco's own MLIR dialect towards LLVM.
> - [Kernel](/docs/glossary#kernel): a function with no Elm body, implemented in C++ by the runtime.

## One line per rule

The catalogue is a single flat file with one rule per line: its number, the phase it belongs to, a category, a status, the rule itself, and the sources that implement or check it. A number is a family prefix and three digits. `CGEN_` rules constrain code generation, `HEAP_` rules the heap layout and collector, `MONO_` and `LSS_` rules the specialization passes, and so on. Code generation and the heap are the largest families, with more than a hundred rules each. A back end that stores values differently states its own rules under its own prefixes, as [the JVM backend](/docs/jvm-backend) does, so that a rule about native code keeps its meaning.

The status says what stands behind a rule. At the time of writing about 400 are marked *enforced* by a check, 180 *tested* and 60 *documented* but not yet checked, and the remaining thirty or so are implemented, implied, structural, experimental or retired. A number is not to be reused, because numbers are quoted in commit messages, code comments, test names and crash messages, and a reader holding an old number must land on the rule it meant. A retired rule keeps its row and says why it was retired.

A rule's check lives wherever it is cheapest to write: an Elm checker over the compiler's intermediate forms, a verifier on an MLIR operation, an MLIR fixture, a runtime unit test, an end-to-end program, a script that searches the source, a comparison of two builds or a TLA+ model. No table maps rules to checks. Either the check quotes the rule's number, or the rule's row names the check.

## One rule, traced

Here is how one rule runs through the system. Elm says integer division never crashes: `7 // 0` is `0`. In LLVM, signed division by zero, or of the smallest integer by −1, is undefined behaviour, and on x86 it traps. Rule `CGEN_084` closes that gap. Its row begins (trimmed):

```text
CGEN_084;MLIR_Codegen;IntegerDivision;tested;Integer division and remainder are total
on all of Int, with wrapping two's-complement results: x // 0 = 0,
x // -1 = 0 - x wrapping (MIN_INT // -1 = MIN_INT), remainderBy 0 x = remainderBy -1 x = 0,
modBy -1 x = 0 and modBy 0 x = 0 in the inline lowering. ...
```

The source column then names the lowering, the kernel and four MLIR fixtures. The definition of the division operation in [the eco dialect](/docs/eco-dialect) quotes the rule's number beside its example of `MIN_INT // -1`. The **lowering** of that operation keeps both bad divisors away from the hardware instruction:

```cpp
        // A divisor in {-1, 0} (tested with one unsigned compare, rhs + 1 <=u 1) divides by 1 instead, and the
        // result is then rhs * lhs, which is the wrapping negation or 0.
        auto one = arith::ConstantIntOp::create(rewriter, loc, 1, /*width=*/64);
        auto rhsPlus1 = arith::AddIOp::create(rewriter, loc, rhs, one);
        auto isSpecial = arith::CmpIOp::create(rewriter, loc, arith::CmpIPredicate::ule,
                                                         rhsPlus1, one);
        auto safeRhs = arith::SelectOp::create(rewriter, loc, isSpecial, one, rhs);
```

From the integer-arithmetic lowering pass. One unsigned comparison catches both divisors, and a select then picks `rhs * lhs`: `0` for a zero divisor, the wrapping negation for −1.

Division does not always go through the inline lowering. Where the compiler emits a call to the kernel function instead of the inline operation, the C++ **kernel** must give the same answers:

```cpp
long long idiv(long long a, long long b) {
    // `a / -1` is undefined for the smallest Int. Negating in unsigned arithmetic wraps instead.
    return b == 0 ? 0 : b == -1 ? static_cast<long long>(0ULL - static_cast<unsigned long long>(a)) : a / b;
}
```

From the core kernel's `Basics` module. The JVM backend has a third version, in Java, where only the zero divisor needs care because Java's division already wraps. The rule also records where eco departs from Elm on purpose. In Elm `modBy 0` crashes, and in eco it is `0`, like the other divisions by zero. A small program in the suite of deliberate differences pins that answer.

Two kinds of test pin the two native paths. An **MLIR fixture** runs the three operations on `MIN_INT` and −1 in the JIT and checks each printed result on its own line; [How we know it works](/docs/verification) shows it and the gap in an older test that it closed. A **kernel unit test**, registered under the name "K14 kernel integer division is total (CGEN_084)", calls the exported kernel functions with operands the C++ compiler cannot fold away:

```cpp
    volatile int64_t minInt = INT64_MIN, neg1 = -1, zero = 0, seven = 7;
    TEST_ASSERT(Elm_Kernel_Basics_idiv(minInt, neg1) == INT64_MIN);
    TEST_ASSERT(Elm_Kernel_Basics_idiv(seven, neg1) == -7);
    TEST_ASSERT(Elm_Kernel_Basics_idiv(seven, zero) == 0);
```

From the kernel export tests (trimmed). The unit test's failure names the rule, and the rule's row names the native code and the fixtures that must change together. The Java version is found only by searching for the number, which is why quoting it matters.

## What the catalogue does not do

No tool reads the file. It is a discipline, not a mechanism, and a rule normally lands in one commit with the code it governs and the check that tests it. That keeps most rows accurate, but not all: when we compared the catalogue with the code, about one row in thirty was out of date or claimed more than its check does. When a row and the code disagree, the code is right and the row needs fixing.

A status is likewise the author's claim at the last edit. More than a third of the rules marked enforced or tested have a number that appears in no source or test file. Often their row names the check or a verifier covers them unnamed, and sometimes nothing does. A checker that turns out to inspect nothing is rewritten, and its row amended to say what it does check, rather than left to promise coverage it does not give.

We think a file that a person can search and a diff can show is still the right form. A parsed catalogue could catch a file name that no longer exists, but it could not say whether a rule still holds, and that is the part a reader depends on.

## Further reading

- [How we know it works](/docs/verification) — the test layers that carry these checks.
- [The eco dialect](/docs/eco-dialect) — the operations many of the rules constrain, and their verifiers.
- [The JVM backend](/docs/jvm-backend) — a second back end, with rules of its own.
- [Kernels](/docs/kernels) — why every kernel must agree with the inline lowering of the same function.
- The full design document: [Invariants theory](https://github.com/eco-lang/eco-compiler/blob/master/design_docs/theory/invariants/invariants.md)
- Source: [`design_docs`](https://github.com/eco-lang/eco-compiler/tree/master/design_docs), where the catalogue lives
