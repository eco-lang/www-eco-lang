---
title: "MLIR generation"
description: "How eco writes the fully specialized program out as eco-dialect MLIR, one function per specialization, reading every decision from the program graph and converting values between their boxed and unboxed forms only where two forms meet."
section: "The compiler"
sectionOrder: 2
order: 8
---

By the time MLIR generation runs, every decision that changes what the program means has been made: which function each call reaches, how its arguments are grouped, what each closure captures. Generation reads those decisions and spells them out, one MLIR function per specialization. Its own job is representation: where a value lives as a raw machine number, where it is a pointer to a heap object, and where two such forms meet and one must be converted to the other.

> **Background**
>
> - [MLIR](/docs/glossary#mlir) is a compiler framework built from [dialects](/docs/glossary#dialect), families of operations. eco's own dialect is described in [The eco dialect](/docs/eco-dialect).
> - [SSA](/docs/glossary#ssa) (static single assignment) is the style of MLIR code: each value is defined exactly once.
> - [Boxed and unboxed](/docs/glossary#boxed-and-unboxed): an unboxed value is a raw number in a register; a boxed value is a pointer to a heap object.

[A tour through the compiler](/docs/tour) shows the output for a small `case` over shapes. This article starts from something the tour does not cover: a tuple that never touches the heap.

## A tuple that stays in registers

```elm
gcdSteps : Int -> Int -> Int -> ( Int, Int )
gcdSteps a b steps =
    if b == 0 then
        ( a, steps )

    else
        gcdSteps b (modBy b a) (steps + 1)

magnitude : ( Int, Int ) -> Int
magnitude ( x, y ) =
    x * x + y * y

main =
    let
        ( divisor, steps ) = gcdSteps 1071 462 0
        point = ( divisor, steps )
    in
    text (String.fromInt (magnitude point))
```

Read naively, this program allocates two tuples: the one returned by `gcdSteps`, and `point`. With `--optimize`, eco allocates neither. This is the output (trimmed: operand types and most function attributes are removed, and the long number that ends each name is shortened to `…`):

```mlir
  "func.func"() ({
        %1 = "arith.constant"() {value = 1071 : i64} : () -> i64
        %2 = "arith.constant"() {value = 462 : i64} : () -> i64
        %3 = "arith.constant"() {value = 0 : i64} : () -> i64
        %4, %5 = "eco.call"(%1, %2, %3) <{callee = @EAgg_gcdSteps_$_…$sret}> : (i64, i64, i64) -> (i64, i64)
        %6 = "eco.make.tuple2"(%4, %5) : (i64, i64) -> !eco.tuple2<i64, i64>
        %9 = "eco.project.tuple2"(%6) {field = 0} : (!eco.tuple2<i64, i64>) -> i64
        %10 = "eco.project.tuple2"(%6) {field = 1} : (!eco.tuple2<i64, i64>) -> i64
        %11 = "eco.call"(%9, %10) <{callee = @EAgg_magnitude_$_…$psplit}> : (i64, i64) -> i64
        ...
  }) {sym_name = "EAgg_main_$_…"}
  "func.func"() ({
      ^bb0(%a: i64, %b: i64, %steps: i64):
        ...
        "eco.return"(%10, %11) : (i64, i64) -> ()
  }) {function_type = (i64, i64, i64) -> (i64, i64), sym_name = "EAgg_gcdSteps_$_…$sret"}
  "func.func"() ({
      ^bb0(%_v0_s0: i64, %_v0_s1: i64):
        %2 = "eco.int.mul"(%_v0_s0, %_v0_s0) : (i64, i64) -> i64
        %3 = "eco.int.mul"(%_v0_s1, %_v0_s1) : (i64, i64) -> i64
        %4 = "eco.int.add"(%2, %3) : (i64, i64) -> i64
        "eco.return"(%4) : (i64) -> ()
  }) {function_type = (i64, i64) -> (i64), sym_name = "EAgg_magnitude_$_…$psplit"}
```

Three things carry the idea.

- `gcdSteps` has a worker, `$sret`, that returns the tuple's two fields as two results rather than as a pointer to a heap tuple. The lowering passes the worker a pointer to a slot in the caller's stack frame, the worker stores the fields there, and the caller reads them back. No aggregate crosses the call, and nothing reaches the heap.
- `magnitude` has a worker, `$psplit`, that takes the tuple's fields as separate parameters. It qualifies because its body only ever takes the tuple apart.
- `point` is an `eco.make.tuple2`, whose result type `!eco.tuple2<i64, i64>` is an SSA value, not a heap pointer. Its two projections read the fields straight back.

The original `gcdSteps` and `magnitude` are still emitted as small shims that build or unpack a real heap tuple and call the worker, for any route that needs the boxed form, such as passing `gcdSteps` as a function value. Results are promoted for tuples and for single-constructor values of two or three fields; parameters for tuples and for single-constructor values of two to six fields.

Whether a function gets a worker depends on its own body and on the functions it calls, never on who calls it. If callers had a say, a new use of a function in one module would change the code of that function, and of its other callers, somewhere else.

A tuple carried round a loop is different. In

```elm
minMax xs =
    List.foldl (\x ( lo, hi ) -> ( min lo x, max hi x )) ( 999, -999 ) xs
```

the accumulator crosses the loop as a boxed value, so every step builds a new heap tuple (trimmed):

```mlir
%39 = "eco.construct.tuple2"(%34, %38) {unboxed_bitmap = 5} : (i64, i64) -> !eco.value
```

`eco.construct.tuple2` allocates, and `unboxed_bitmap = 5` records that both fields are stored as raw integers inside it. In the same program, `pair = ( 3, 4 )`, which is only taken apart, stays an `eco.make.tuple2`.

## Reading decisions, not making them

Every fact that could change behaviour arrives on the program graph. A call carries its call kind and the grouping of its callee's parameters, decided by [Global optimization](/docs/global-optimization). A closure carries its captures. A constructor carries its shape. Generation never works these out again. We hold to this because two places deriving the same fact will sooner or later disagree, and the symptom then surfaces in the verifier or in LLVM, far from the cause.

Generation crashes on a mismatch it cannot convert rather than patching it. Its conversion function knows exactly two kinds of conversion: between a primitive and a boxed value, and between a boxed tuple and its SSA form. A 64-bit integer meeting a 64-bit float is not converted, because two primitive types that disagree mean an earlier phase produced a wrong type, and converting here would hide it.

![How MLIR generation walks the specialized graph](/images/docs/mlir-generation-flow.svg)

Generation has two halves. The first builds the tables that need a view of the whole program: every function's signature, the shape of every constructor, which functions have a worker, what a reference to a constant becomes. They are decided from a short record of facts about each specialization, not from its code. The second half writes code for one small part of the program at a time, reading the tables and its own functions and nothing else.

## Three forms of a value

A value has three forms, and they differ on purpose.

- The **ABI form** is how a value crosses a function boundary or sits in a closure. Int is a 64-bit integer, Float a 64-bit float and Char a 32-bit integer holding one Unicode code point. Everything else, Bool included, is a pointer-sized boxed value.
- The **SSA form** is whatever an operation actually produced. Generation carries that type with every value.
- The **heap form** is how a value is stored in an object's field. Int, Float and Char may sit unboxed there, and each field has a two-bit kind saying which.

Conversions happen only where two forms meet: at a call, a capture, a field store or read, and a return. Tracking the real SSA type, rather than recomputing one from the Elm type at each use, is what keeps those conversions right.

In a correct program, the values converted this way are Bools and aggregates such as tuples. An Int, Float or Char is never put in a box of its own: a call through an unknown closure passes it raw, and a kernel whose type variable turns out to be a number has a variant for numbers.

Inside a function a Bool is a single bit, because a bit can drive a branch directly. It is turned into a word, one of two constants, when it is passed, captured or stored, and back into a bit when it is read. [Value representation](/docs/value-representation) has the full rules.

## What each kind of Elm code becomes

- **Constructors** become small functions that build a heap object with its tag, size and field kinds. A constructor with no fields becomes a constant. Some types need no object at all, and a `Maybe` around a record is one of them ([Constructor representation](/docs/constructor-representation)).
- **Closures** that capture variables get a function, named with a `$cap` suffix, that takes the captures and then the parameters, all with their real types. Closures in one `let` block that refer to each other are allocated together by one operation, so every sibling's pointer exists before any capture is written.
- **Calls** take the form their call kind dictates: a direct `eco.call`, or an `eco.papExtend` that applies a closure, carrying the kind so that the lowering can pick the fast path or the generic one.
- **Pattern matches** become nested `eco.case` operations that yield values, each branch a single block, so that a later pass can turn each into structured control flow.
- **Tail-recursive functions** become an `scf.while` loop whose body is a case. A branch that makes a tail call yields the next arguments; a branch that returns yields its result and a flag that ends the loop.
- **Kernel calls** register the kernel's types from the specialized Elm types at that call. The first registration fixes them, and a later call that disagrees crashes the compiler, because the lowering must never guess a kernel's types from how it is used.

The recursion in `gcdSteps` shows a branch and a tail call together. This is the case inside its loop (trimmed as before):

```mlir
%27 = "eco.int.eq"(%21, %26) : (i64, i64) -> i1
%38, %39, %40, %41, %42, %43 = "eco.case"(%27) ({
      %28 = "eco.make.tuple2"(%20, %22) : (i64, i64) -> !eco.tuple2<i64, i64>
      %29 = "eco.project.tuple2"(%28) {field = 0} : (!eco.tuple2<i64, i64>) -> i64
      %30 = "eco.project.tuple2"(%28) {field = 1} : (!eco.tuple2<i64, i64>) -> i64
      %31 = "arith.constant"() {value = true} : () -> i1
      "eco.yield"(%20, %21, %22, %31, %29, %30) : (i64, i64, i64, i1, i64, i64) -> ()
}, {
      %32 = "eco.int.modby"(%21, %20) : (i64, i64) -> i64
      %33 = "arith.constant"() {value = 1 : i64} : () -> i64
      %34 = "eco.int.add"(%22, %33) : (i64, i64) -> i64
      %35 = "arith.constant"() {value = false} : () -> i1
      %36 = "arith.constant"() {value = 0 : i64} : () -> i64
      %37 = "arith.constant"() {value = 0 : i64} : () -> i64
      "eco.yield"(%21, %32, %34, %35, %36, %37) : (i64, i64, i64, i1, i64, i64) -> ()
}) {case_kind = "bool", tags = array<i64: 1, 0>} : (i1) -> (i64, i64, i64, i1, i64, i64)
```

Each branch yields six values: the three arguments, the flag, and the two fields of the result. The first branch is `b == 0`. It sets the flag and fills in the result. The second is the recursive call, which supplies new arguments and leaves the result at zero, because nobody reads it until the flag is set.

A few constructs get more than a direct translation. Encoders and decoders of `Bytes` become code that works on the buffer itself ([Bytes fusion](/docs/bytes-fusion)), and library loops over strings, arrays and lists become single operations that the back end expands in place ([Span fusion](/docs/span-fusion)).

## Arithmetic has one meaning

LLVM leaves some arithmetic undefined, such as dividing by zero or shifting a 64-bit number by 64. Elm code can do both, and the same expression may be computed by inline code, folded by an optimiser or evaluated in a C++ kernel. If those disagreed, inlining a function could change what the program prints.

Every arithmetic operation in the eco dialect therefore has a defined result for every input. Integer division by zero gives 0, a shift count is taken modulo 64, and rounding a Float that is too large for an Int gives the nearest Int there is. Generation emits the same typed operation whatever the operands are, and the lowering and the kernel both implement its rule.

## Top-level constants: folded or remembered

A top-level value with no arguments compiles to a function of no arguments. Generation shortens the route to some of them.

A small closed body, such as a numeric literal, `pi`, or a little arithmetic on literals, is folded: each reference emits the body itself in place of the call, and LLVM does the arithmetic. The compiler does not evaluate the body itself, because it may be running as JavaScript, whose bitwise operations, maths library and float printing differ from native code, so a value it computed could differ from the one the program computes.

Other constants get a memo slot: a global that holds the value once the first use has computed it. Elm's `Bytes.Decode.unsignedInt8` is one: a program that uses it gets a slot declared as `"eco.global"() {sym_name = "__eco_caf$Bytes_Decode_unsignedInt8_$_3450928118247236"}`. A top-level Int, Float or Char gets a slot only if computing it makes a call, because repeating anything less is cheaper than checking whether it has been done. The slots for numbers are kept apart from the others. The collector follows the word in a filled slot as a heap pointer, and a raw number there would send it to an arbitrary address.

## Describing types to the runtime

A heap object records its tag, its size and its field kinds, but no names. `Debug.log` and `Debug.toString` must still print constructor and field names, and ports and program flags convert values according to their type. The compiler therefore emits a description of each type that such code can ask about, instead of storing type information in every object. They also tell apart values the heap cannot, such as unit and `[]`, which are the same word. A program pays only for the types that these places reach.

## Many small modules instead of one

The output is not one large MLIR module. It is a bundle of fragments, each a complete module in MLIR's binary format, holding a share of one Elm module's specializations. Which share a function belongs to is decided by a hash of its name, so adding a function does not move the others.

The reason is reuse. In one large module, every function refers to shared tables of strings and types by index, so one more string in one function changes the bytes of all the functions after it. A fragment has its own tables, so an edit changes only the fragments it touches, and a build can skip the rest ([Incremental builds](/docs/incremental-builds)).

Names follow the same rule. The number at the end of `Bytes_Decode_unsignedInt8_$_3450928118247236` is a hash of the definition and the types it was specialized to, so it is the same in every program that uses that specialization, whatever else is in it. A nightly bundle may lack this: if the names in your output end in small numbers such as `_5`, that bundle counts instead.

Fragments also bound the compiler's memory, because each one is encoded and dropped before the next is generated.

A text form exists for reading, and it is what most listings in these docs are. You can get it for your own program with `eco make src/Main.elm --optimize --text-mlir --output=main.mlir`.

Neither writer checks what it writes. Correctness rests on the dialect's verifiers in the C++ back end, which check each operation and compare every direct call with the signature of the function it names, and on the numbered rules that tie the two halves together ([The numbered invariants](/docs/invariants)).

> **Designs we didn't use.** Numbering specializations in the order the compiler meets them gives short names, which are far easier to read. But one added function would then renumber thousands of unrelated ones, and a function whose name has changed is a function that has to be compiled again. We hash instead, and put up with the long names.

## Further reading

- [A tour through the compiler](/docs/tour) — the shapes program, followed through every stage.
- [Global optimization](/docs/global-optimization) — where the call kinds and closure types read here are decided.
- [The eco dialect](/docs/eco-dialect) — the operations this phase emits and what their verifiers check.
- [Value representation](/docs/value-representation) — the ABI, SSA and heap forms in full.
- [Span fusion](/docs/span-fusion) and [Bytes fusion](/docs/bytes-fusion) — the specialised emitters layered on this one.
- [Lowering passes](/docs/lowering-passes) — what happens to this output next.
- The full design document: [MLIR generation theory](https://github.com/eco-lang/eco-compiler/blob/master/design_docs/theory/compiler/mlir-generation.md)
- Source: [`compiler/src/Compiler/GenerateMlir`](https://github.com/eco-lang/eco-compiler/tree/master/compiler/src/Compiler/GenerateMlir)
