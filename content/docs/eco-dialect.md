---
title: "The eco dialect"
description: "The eco dialect is the set of typed MLIR operations in which eco's Elm-written compiler hands a program to its backends, and its verifier is the check made on that hand-over."
section: "The backend"
sectionOrder: 3
order: 2
---

eco is written in two languages: the compiler in Elm, the backend and runtime in C++. No type system spans the gap between them. The eco dialect is the contract that does: a set of typed operations in which the compiler describes the program, and a verifier that checks the description when a program is loaded whole. The compiler describes values; only a backend decides how they sit in memory. That is why two quite different backends, one for native code and one for the JVM, can read the same program.

> **Background**
>
> - [MLIR](/docs/glossary#mlir) — a compiler framework in which a program is a list of typed operations, grouped into [dialects](/docs/glossary#dialect).
> - [SSA](/docs/glossary#ssa) — each value is defined once and named, like `%k` or `%shape` below.
> - [Boxed and unboxed](/docs/glossary#boxed-and-unboxed) — a boxed value is one word that points at the heap or holds a small constant; an unboxed value is a plain machine number.
> - [Lowering](/docs/glossary#lowering) — rewriting operations into simpler ones closer to the machine.

## A small function

This Elm function scales a shape:

```elm
type Shape
    = Circle Float
    | Rect Float Float

scale : Float -> Shape -> Shape
scale k shape =
    case shape of
        Circle r ->
            Circle (k * r)

        Rect w h ->
            Rect (k * w) (k * h)
```

Compiled with `eco make --optimize --text-mlir`, its body comes out as follows (trimmed: the `_operand_types` attributes and the function wrapper are removed):

```mlir
^bb0(%k: f64, %shape: !eco.value):
  %2 = "eco.get_tag"(%shape) : (!eco.value) -> i32
  %3 = "arith.constant"() {value = 0 : i32} : () -> i32
  %4 = "arith.cmpi"(%2, %3) {predicate = 0 : i64} : (i32, i32) -> i1
  %16 = "eco.case"(%4) ({
        %6 = "eco.project.custom"(%shape) {field_index = 0} : (!eco.value) -> f64
        %7 = "eco.float.mul"(%k, %6) : (f64, f64) -> f64
        %8 = "eco.construct.custom"(%7) {constructor = "Circle", size = 1,
               slot_kinds = array<i8: 2>, tag = 0} : (f64) -> !eco.value
        "eco.yield"(%8) : (!eco.value) -> ()
  }, {
        %10 = "eco.project.custom"(%shape) {field_index = 0} : (!eco.value) -> f64
        %12 = "eco.project.custom"(%shape) {field_index = 1} : (!eco.value) -> f64
        %13 = "eco.float.mul"(%k, %10) : (f64, f64) -> f64
        %14 = "eco.float.mul"(%k, %12) : (f64, f64) -> f64
        %15 = "eco.construct.custom"(%13, %14) {constructor = "Rect", size = 2,
               slot_kinds = array<i8: 2, 2>, tag = 1} : (f64, f64) -> !eco.value
        "eco.yield"(%15) : (!eco.value) -> ()
  }) {case_kind = "bool", tags = array<i64: 1, 0>} : (i1) -> !eco.value
  "eco.return"(%16) : (!eco.value) -> ()
```

Most of the dialect is visible here. The scale factor `k` is a plain `f64`, because monomorphization has fixed it as a Float. The shape is `!eco.value`, one opaque word. With only two constructors, the compiler tests the tag against 0 and switches on the resulting `i1`; a type with more constructors, like the `area` function in [the tour](/docs/tour), gets a constructor case instead. Each branch reads the Float fields straight out of the object with `eco.project.custom`, multiplies them unboxed, and builds a new object with `eco.construct.custom`, whose `slot_kinds` say that every field is a Float (kind 2). Each branch ends in `eco.yield`, which hands its value back as the result of the case.

Nothing in the listing says how big a `Rect` is or how a Float is stored. Those are the backend's decisions.

## The compiler describes values, the backend decides memory

The dialect keeps the program's functional structure until a backend chooses a memory layout. Data types, closures and pattern matches stay as operations instead of becoming loads, stores and branches. We think layout belongs with the collector, which has to read every object, so the backend decides it. Raw allocation operations exist in the dialect, but only the lowering creates them.

The verifier follows from the same split. Whatever it proves, a lowering may assume. Because it looks at every operation of a large program, it is kept to checks that look at one operation, or at most at one symbol found through MLIR's cached symbol table. A check that needs the whole module belongs in a pass.

## Types

There are four kinds of type.

- **The boxed value**, `!eco.value`, is one machine word: either the address of a heap object or an embedded constant, told apart by a bit. True, False, the empty list and every constructor with no fields are embedded constants. [Value representation](/docs/value-representation) describes the encoding.
- **Primitives** are plain MLIR types: Int is `i64`, Float `f64`, Char `i32` (a Unicode code point), and Bool a single bit, `i1`. The single-bit Bool exists only in the intermediate code. In heap fields, in closures and at call boundaries a Bool is always boxed, as one of its two constants.
- **Six aggregate types** hold a small group of values outside the heap: a pair, a triple, a record, a custom-type value, a list cell and a closure environment. In native code they lower to LLVM struct values held in registers, never to heap pointers.
- **A cursor**, `!eco.span.cursor`, is a position in a run of elements inside one heap object, such as the bytes of a buffer, together with the end of the run. It is what [span fusion](/docs/span-fusion) loops over.

None of these types carries a heap layout. A constructor's tag is an attribute of the operation that builds the value, as `tag = 1` is above, not part of a type.

## Operations

There are about two hundred operations at the time of writing, and they group by what they describe.

| Group | What it holds | Why it has this shape |
|-------|---------------|------------------------|
| Control | Value-producing case, its yield, return, crash | Elm's case is an expression, and a value-producing case lowers directly to structured if and switch |
| Heap objects | One construction and one projection per runtime layout (list cell, pair, triple, record, custom type), tag reads, embedded constants, boxing and unboxing, globals | Each one commits to a single runtime layout |
| Closures and calls | Partial applications, groups of mutually recursive closures, extending a partial application, direct and indirect calls | A call states whether its target is a named function or a closure, and how many arguments remain, so the lowering works out neither |
| Arithmetic | About 75 operations on Int, Float, Char and Bool | Elm defines results the machine does not, such as integer division by zero giving 0, so each operation names the Elm meaning |
| Tagged words | Putting a constructor's number into a pointer's spare bits, reading it and removing it | Some small constructors have no object of their own ([Constructor representation](/docs/constructor-representation)) |
| Typed library operations | Operations on strings, lists and arrays, structural equality, comparisons returning an `Order` | Each replaces a call to a generic kernel function with one the lowering can specialise by type |
| Templates | Map, fold, filter and their relatives over arrays, strings and lists | The loop and the callback stay visible to the compiler, which a C++ loop calling back through a closure would hide |
| Spans | Placing a cursor, checking it, loading, storing, stepping | Byte codecs and loops over strings and arrays share one vocabulary, and one analysis that keeps them safe under the collector |
| Aggregates | Building aggregates, moving values between aggregate and heap form, building a closure | The compiler keeps short-lived values out of the heap and says where they must be boxed |

A value-producing case cannot jump out of one of its branches, so a function that calls itself in tail position cannot be a jump inside one. The compiler writes it as a structured loop instead, with MLIR's own `scf.while`, and each branch of the case yields the arguments for the next turn.

## What the verifier checks

The verifier guarantees a short list of facts, each visible on one operation and cheap to test:

- **Each field's kind matches its operand's type.** Constructions carry one small number per field: 0 for boxed, 1 for Int, 2 for Float, 3 for Char. The verifier works the kind out from each operand's type and requires the attribute to equal it.
- **No single-bit Bool goes into a heap or closure slot.** The collector reads every kind-0 slot as a boxed word, and a bare 0 or 1 is not one.
- **A case is well formed**: one tag per alternative, a matched value whose type fits the case kind, and every alternative a single block ending in a yield of the right types.
- **Objects fit the header.** The verifier reads the size limits from the runtime's own heap header definitions, so the two cannot disagree.
- **A direct call matches the function it names**, operand by operand and result by result.
- **A constructor with no fields is never built as a heap object.**
- **Calls and closures agree with themselves**, for example an indirect call's remaining arity equals the number of arguments it passes.
- **Every referenced symbol exists.**

Here is the field-kind check, from the verifier (trimmed):

```cpp
static uint8_t fieldKind(Type t) {
  if (t.isInteger(64)) return 1;
  if (t.isF64()) return 2;
  if (eco::isEcoCharType(t)) return 3;
  return 0;
}
...
  for (unsigned i = 0; i < slots.size(); ++i) {
    Type t = slots[i];
    if (t.isInteger(1))
      return op->emitOpError(what) << " " << i
             << " has i1 type: Bool must be boxed to !eco.value before construction";
    const uint8_t k = fieldKind(t);
    ...
    if (uint8_t(want) != k)
      return op->emitOpError("slot_kinds[") << i << "] = " << int(want)
             << " does not match operand type " << t << " (kind " << int(k) << ")";
  }
```

The lowering never reads `slot_kinds`. It derives every layout from operand types, so the attribute is a cross-check on the compiler, never a second source of truth.

The kinds are a list of small integers rather than one packed word because the compiler can run as JavaScript, where an Int is exact only up to 2^53. Two bits per field are needed, not one: a single "unboxed" bit assumes every unboxed field is an Int, and corrupts Floats and Chars when they are boxed again. The pairs, triples and list cells, being small, do carry a packed mask, and the verifier compares that with the operand types as well, because the lowering copies it into the object's header.

The types at a direct call must be equal, not convertible. A missing box or unbox is a bug in the compiler, and here it is reported at the call. Left to LLVM, it would surface as "Calling a function with a bad signature!", with nothing to say where the call came from.

The size limits come from the header. A custom-type object records the kinds of 24 fields in its header, and can add up to 63 extra words of kinds, 32 to a word. That gives a custom type at most 2040 fields. A record, with 32 in its header, could reach 2048 but is capped at 2047, because its constructor is also a function taking one argument per field, and a closure can take at most 2047. With the cap, every constructor can be used as a function value.

A constructor with no fields has one representation because of equality. The equality fast path answers "not equal" as soon as two words differ and either is an embedded constant, so a heap copy of `Nothing` would compare unequal to `Nothing`.

## What the verifier leaves to the compiler

Some facts the lowering relies on have no complete check behind them.

Arguments supplied to a closure are checked when the verifier can walk back, through earlier partial applications, to the operation that created the closure. When the closure came from a parameter, a field or a call, the verifier says nothing. It never guesses, so it never reports a false error, and the compiler is responsible for the rest.

Whether a call marked as safe to merge is really pure cannot be seen on one operation either, so the compiler's own tests have to check it.

`eco make` verifies the program once, when the backend loads it, and skips verification between passes, since compile time shapes the whole backend. [`eco run`](/docs/eco-run) does not verify by default: it reads the program in [fragments](/docs/glossary#fragment), and a fragment names functions it does not define. A malformed program, which would mean a bug in the compiler, fails later there and with a less helpful message.

## Effects and folds

Two permissions are easy to confuse here. An operation that may be *deleted* when its result is unused need not be one that may be *merged* with an identical operation. Most constructions, projections and arithmetic operations are marked pure, and the fixed-size constructions are pure even though they allocate, so MLIR may delete one whose result is unused. But merging two identical constructions can change the answer of `==` ([Lowering passes](/docs/lowering-passes) shows how). The pipeline therefore does not run MLIR's common subexpression elimination; that, not the purity mark, keeps allocations apart. List and string append and the templates carry no traits at all, so MLIR neither merges nor deletes them.

A call declares its memory effects explicitly. A direct call may carry a marker, `eco.cse_safe`, that lets it be merged or deleted, but never moved ahead of the condition that guards it. The pass that prepares for garbage collection strips the marker, so no later pass can act on it.

Folds rely on immutability. A projection from a construction earlier in the same function folds to the operand that was stored, and a tag read folds to the constant tag. eco heap objects are written once, so the field read back is always the one written.

No operation lists the boxed values live across it. LLVM finds the collector's roots itself, as [the backend](/docs/backend) explains.

## Aggregates

With `--optimize`, the compiler writes a pair, triple or custom-type value as an aggregate where it can and boxes it where it escapes. A pair of Ints built this way has the type `!eco.tuple2<i64, i64>`, which says that it is not a heap object. [MLIR generation](/docs/mlir-generation) follows such a pair through a whole program.

The dialect supplies only the mechanism. Which values stay out of the heap is the compiler's decision. Development builds do not use aggregates, and neither do builds for the JVM.

> **Designs we didn't use.** Byte codecs and span loops could have a dialect of their own, which would keep this one small. We keep them here because their lowering has to know which eco operations may collect, so a separate dialect would need a second verifier and a second safety analysis that always agreed with the first.

## Further reading

- [The backend](/docs/backend) — what happens to the module after it is verified.
- [Lowering passes](/docs/lowering-passes) — how these operations become LLVM code.
- [The JVM backend](/docs/jvm-backend) — the dialect's second reader.
- [MLIR generation](/docs/mlir-generation) — how the compiler produces these operations.
- [Value representation](/docs/value-representation) — the encoding behind `!eco.value`.
- The full design document: [The eco dialect theory](https://github.com/eco-lang/eco-compiler/blob/master/design_docs/theory/backend/eco-dialect.md)
- Source: [`runtime/src/codegen/dialect`](https://github.com/eco-lang/eco-compiler/tree/master/runtime/src/codegen/dialect)
