---
title: "Bytes fusion"
description: "How eco compiles elm/bytes encoders and decoders whose shape it can read at compile time into code that writes or reads the buffer directly, and falls back to the elm/bytes kernel for everything else."
section: "The compiler"
sectionOrder: 2
order: 10
---

In elm/bytes an encoder is a value: a tree that describes what to write. The library builds that tree, walks it once to find the total size, and walks it again to write the bytes. When eco can read the shape of an encoder from the program, it skips the tree: it works out the exact size, allocates the buffer once, and writes each value straight into it. Decoders get the same treatment. Anything eco cannot read stays a call to the elm/bytes kernel, which is always correct.

> **Background**
>
> - [Reification](/docs/glossary#reification) is implementing a library's opaque type in a different way from the library itself. Bytes fusion is eco's largest example ([Reification](/docs/reification)).
> - A [kernel](/docs/glossary#kernel) is a built-in library function implemented in C++ rather than Elm; elm/bytes' encode and decode are kernels on the native path ([Kernels](/docs/kernels)).
> - A [span](/docs/glossary#span) is a run of elements inside a heap object. Fused code is written in the span operations that eco also uses for loops over strings, arrays and lists ([Span fusion](/docs/span-fusion)).
> - [Lowering](/docs/glossary#lowering) turns operations into lower-level ones, here into loads, stores and calls to runtime helpers.

## An encoder, fused

```elm
encodeRgb : Int -> Int -> Int -> Bytes
encodeRgb r g b =
    E.encode (E.sequence [ E.unsignedInt8 r, E.unsignedInt8 g, E.unsignedInt8 b ])
```

This is the MLIR eco emits for it with `--optimize` (trimmed: operand types removed):

```mlir
      ^bb0(%r: i64, %g: i64, %b: i64):
        %3 = "arith.constant"() {value = 3 : i32} : () -> i32
        %4, %5 = "eco.span.alloc"(%3) : (i32) -> (!eco.value, !eco.span.cursor<bytes, u8>)
        %6 = "eco.span.write"(%4, %5, %r) : (!eco.value, !eco.span.cursor<bytes, u8>, i64) -> !eco.span.cursor<bytes, u8>
        %7 = "eco.span.write"(%4, %6, %g) : (!eco.value, !eco.span.cursor<bytes, u8>, i64) -> !eco.span.cursor<bytes, u8>
        %8 = "eco.span.write"(%4, %7, %b) : (!eco.value, !eco.span.cursor<bytes, u8>, i64) -> !eco.span.cursor<bytes, u8>
        "eco.span.finish"(%4, %8) : (!eco.value, !eco.span.cursor<bytes, u8>) -> ()
        "eco.return"(%4) : (!eco.value) -> ()
```

The size, 3, is a constant. One allocation gives a buffer of exactly that size, together with a *cursor*, a position in the buffer, placed at its start. Each write takes the cursor and returns the advanced one, so the order of the writes is explicit in the data flow. `eco.span.finish` marks the point where the buffer becomes an ordinary immutable value. The `Encoder` tree of the source is nowhere in the output.

By the time LLVM has finished, each write is one store. These are the three (from the LLVM IR, trimmed: the lines that find the buffer's data pointer come before them):

```llvm
  %11 = trunc i64 %0 to i8
  store i8 %11, ptr %eco.bbdata.phi, align 1
  %12 = getelementptr i8, ptr %eco.bbdata.phi, i64 1
  %13 = trunc i64 %1 to i8
  store i8 %13, ptr %12, align 1
  %14 = getelementptr i8, ptr %eco.bbdata.phi, i64 2
  %15 = trunc i64 %2 to i8
  store i8 %15, ptr %14, align 1
```

Wider writes fuse the same way. An encoder of one `unsignedInt8` and two `unsignedInt16 BE` allocates 5 bytes, then emits one `eco.span.write` and two `eco.span.write_scalar`, an operation that carries the width and the byte order.

A development build, without `--optimize`, leaves encoders to the kernel. Fusion changes how fast they run and nothing else.

## Size first, then one buffer

An encoder fuses from fixed-width integer and float writes, copies of a `Bytes` value, UTF-8 strings, `sequence` of a literal list, and one loop: `sequence (List.map f xs)` over a variable `xs`, with or without a leading `unsignedInt32 e (List.length xs)`. Here `f` has to be a lambda or a named function that reads as fixed-width writes. A partial application such as `List.map (E.unsignedInt16 BE) xs` does not fuse, although `List.map (\x -> E.unsignedInt16 BE x) xs` does.

Before allocating, the fused code adds up the size. Fixed-width writes contribute constants, which are folded together. Each part whose width varies adds one term at run time: a string's UTF-8 width, a `Bytes` value's length, or the list length times the item width.

Knowing the size first gives one buffer, with no growth and no copying. It is also why the writes carry no bounds checks: every one of them was counted in the size.

A subtree that cannot be read, typically a function parameter used as the encoder for each element, does not send the whole encoder back to the kernel. It becomes an *opaque leaf*: an ordinary `Encoder` value, sized and written at the cursor by the kernel's own routines. In

```elm
encodeWith : (a -> E.Encoder) -> a -> Bytes
encodeWith f x =
    E.encode (E.sequence [ E.unsignedInt8 1, f x, E.unsignedInt32 BE 7 ])
```

only `f x` is unknown, and only `f x` goes to the kernel (trimmed: operand types and the additions to the size removed):

```mlir
%7 = "eco.bytes.encoder_width"(%6) : (!eco.value) -> i32
...
%11, %12 = "eco.span.alloc"(%10) : (i32) -> (!eco.value, !eco.span.cursor<bytes, u8>)
%13 = "eco.span.write"(%11, %12, %2) : (!eco.value, !eco.span.cursor<bytes, u8>, i64) -> !eco.span.cursor<bytes, u8>
%14 = "eco.bytes.encoder_write"(%13, %3) : (!eco.span.cursor<bytes, u8>, !eco.value) -> !eco.span.cursor<bytes, u8>
%15 = "eco.span.write_scalar"(%11, %14, %4) {endian = 1 : i32, scalar = 3 : i32} : (!eco.value, !eco.span.cursor<bytes, u8>, i64) -> !eco.span.cursor<bytes, u8>
"eco.span.finish"(%11, %15) : (!eco.value, !eco.span.cursor<bytes, u8>) -> ()
```

Everything stays in one buffer, whose bytes agree with the kernel's byte for byte. An encoder that is nothing but one opaque leaf is left as a kernel call, because an allocation plus one walk costs more than calling the kernel.

## A decoder, fused

A single read shows the shape of a fused decoder. `D.decode (D.unsignedInt16 BE) bytes` becomes this (trimmed):

```mlir
%9 = "eco.span.cursor"(%bytes) : (!eco.value) -> !eco.span.cursor<bytes, u8>
%10 = "arith.constant"() {value = 2 : i32} : () -> i32
%11 = "eco.span.require"(%9, %10) : (!eco.span.cursor<bytes, u8>, i32) -> i1
%16 = "scf.if"(%11) ({
      %12, %13 = "eco.span.read_scalar"(%bytes, %9) {endian = 1 : i32, scalar = 1 : i32} : (!eco.value, !eco.span.cursor<bytes, u8>) -> (i64, !eco.span.cursor<bytes, u8>)
      %14 = "eco.construct.custom"(%12) {constructor = "Just", size = 1, slot_kinds = array<i8: 1>, tag = 0} : (i64) -> !eco.value
      "scf.yield"(%14) : (!eco.value) -> ()
}, {
      %15 = "eco.constant"() {kind = 2 : i32} : () -> !eco.value
      "scf.yield"(%15) : (!eco.value) -> ()
}) : (i1) -> !eco.value
```

`eco.span.require` asks whether two bytes remain. The read itself is unchecked, and it stands only in the branch where the answer was yes. The other branch gives `Nothing`, which is a constant (`eco.constant` kind 2) and allocates nothing.

Keeping the check apart from the read lets one check cover many reads. The usual loop for a known number of items uses that:

```elm
decodeItems : Int -> Bytes -> Maybe (List Int)
decodeItems count bytes =
    D.decode
        (D.loop ( count, [] )
            (\( n, acc ) ->
                if n <= 0 then
                    D.succeed (D.Done acc)

                else
                    D.map (\x -> D.Loop ( n - 1, x :: acc )) (D.unsignedInt16 BE)
            )
        )
        bytes
```

The output checks the bytes of all the items once, then reads one item per step with no further check (trimmed: operand types and the overflow guard on the length removed):

```mlir
%14 = "eco.span.require"(%6, %13) : (!eco.span.cursor<bytes, u8>, i32) -> i1
...
%33 = "scf.if"(%15) ({
      %16 = "eco.constant"() {kind = 2 : i32} : () -> !eco.value
      %29, %30, %31 = "scf.while"(%8, %6, %16) ({
          ^bb0(%17: i64, %18: !eco.span.cursor<bytes, u8>, %19: !eco.value):
            %20 = "arith.cmpi"(%17, %7) {predicate = 4 : i64} : (i64, i64) -> i1
            "scf.condition"(%20, %17, %18, %19) : (i1, i64, !eco.span.cursor<bytes, u8>, !eco.value) -> ()
      }, {
          ^bb0(%21: i64, %22: !eco.span.cursor<bytes, u8>, %23: !eco.value):
            %24, %25 = "eco.span.read_scalar"(%bytes, %22) {endian = 1 : i32, scalar = 1 : i32} : (!eco.value, !eco.span.cursor<bytes, u8>) -> (i64, !eco.span.cursor<bytes, u8>)
            %26 = "arith.constant"() {value = 1 : i64} : () -> i64
            %27 = "arith.subi"(%21, %26) : (i64, i64) -> i64
            %28 = "eco.construct.list"(%24, %23) {head_kind = 1, head_unboxed = true} : (i64, !eco.value) -> !eco.value
            "scf.yield"(%27, %25, %28) : (i64, !eco.span.cursor<bytes, u8>, !eco.value) -> ()
      }) : (i64, !eco.span.cursor<bytes, u8>, !eco.value) -> (i64, !eco.span.cursor<bytes, u8>, !eco.value)
      "scf.yield"(%31) : (!eco.value) -> ()
}, {
      %32 = "eco.constant.spare"() {level = 1023} : () -> !eco.value
      "scf.yield"(%32) : (!eco.value) -> ()
}) : (i1) -> !eco.value
```

One `eco.span.require` covers `count × width` bytes, which is valid because every item has the same width. The loop reads, counts down and conses each number onto the accumulator. There is no `Just` around the result: `[]` already uses the word that `Nothing` uses elsewhere, so a `Maybe (List Int)` represents `Nothing` by a different reserved word, the `eco.constant.spare` in the last branch, and `Just list` is the list itself ([Constructor representation](/docs/constructor-representation)). A loop that stops at a sentinel value does not know its length, so it checks before each item instead.

The listing shows only the fused path. Just before it, the compiler still emits a call that builds the `Decoder` value for the loop, which nothing then uses. LLVM removes the leftovers of a simple decoder, such as the `unsignedInt16` above, but it does not remove this call. It is a small piece of wasted work per decode, and we have not yet eliminated it.

## Decoders: whole or not at all

An encoder can be fused around an opaque part because the kernel's writer can write one subtree into the middle of a buffer. There is no way to hand the middle of a decode to the kernel and carry on, so a decoder fuses whole or not at all.

The pieces that fuse are the fixed-width reads, `bytes`, `string`, `succeed`, `fail`, `map`, `andThen` with a lambda, and the two loops above. That covers a single field, a mapped field, and the common pattern of a length followed by that many bytes, characters or items.

It does not yet cover a plain record. `map2` to `map5` are recognised only as calls, and by the time fusion runs the inliner has usually unfolded them into closures. So `D.map3 (\r g b -> ( r, g, b )) D.unsignedInt8 D.unsignedInt8 D.unsignedInt8` stays a call to the kernel. A chain of nested `andThen`s that ends in `succeed` or `map`, the other way to write it, was not fused in the forms we tried either. In our view the next step is to teach the recogniser those unfolded forms, rather than to hold back the inliner, because the inliner is what lets fusion see through helpers at all.

## The kernel is the reference

Fusion takes its correctness from the kernel. It replaces a call only when what it has read describes the whole encoder or decoder, and every case it does not recognise already has a correct answer: leave the call alone. A missed shape costs speed, never a wrong result. Elm values are immutable and expressions have no effects, and that is what lets fused code evaluate a value at a different point from the source, or twice, and get the same value.

Fused code and the kernel agree on failure: both give `Nothing` for the whole decode on any failing read, and both use the same strict UTF-8 validator. They get there differently. The kernel's decode interpreter throws from the failing read and catches the exception at the top of the decode. Fused code has no combinators to unwind, so it branches.

Recognition matches elm/bytes by package, module and function name, and nothing else. It never matches a project's own helper names. Helpers are reached by inlining instead: the inliner always unfolds the elm/bytes combinators and the compiler's own bytes helpers, so that they dissolve into the calls, list literals and `List.map` the recogniser reads.

## Layouts stay in the runtime

A byte buffer has several internal forms: flat, a slice of another buffer, or a large body kept outside the moving part of the heap. A string has more. Fused code names a helper for whatever depends on the form, such as a buffer's length and data pointer, a string's UTF-8 width, or strict UTF-8 decoding. The back end replaces the most common of these with a few inline instructions for the plain form and keeps the call for the rest. Adding a form therefore changes the helpers and not the fused code. [Runtime data structures](/docs/data-structures) describes the forms.

## The cursor and the collector

A cursor over a buffer is a pair of raw pointers, the current position and the end, and the collector can move the buffer. Around an operation that may collect, the lowering therefore records the cursor's offsets and rebuilds the cursor from the moved buffer, as [Span fusion](/docs/span-fusion) explains. Fused encoders also avoid the problem where they can. They compute the values to be written before they allocate the buffer, which is safe because Elm expressions have no effects, so in a straight-line encoder nothing between two writes can collect.

The values inside a list loop have to be computed in the loop, and there is a known fault there. The lowering decides from a list which operations may collect, and the list is incomplete: taking the tail of a list is missing from it. If each item of a fused `sequence (List.map f rows)` is itself a list, and `f` matches past its first element, a native build can silently write wrong bytes. This encoder has that shape:

```elm
E.sequence
    (List.map
        (\row ->
            E.unsignedInt8
                (case row of
                    _ :: b :: _ ->
                        b

                    _ ->
                        0
                )
        )
        rows
    )
```

In our test, with each row made by `List.range`, 18 of 3,000 encodes came out wrong. Until it is fixed, compute the numbers in a separate `List.map` first and encode the resulting list.

## What it is worth

The kernel interprets. It walks an encoder's tree twice, and a decoder is a chain of closures that each return an offset and a value in a freshly allocated tuple. Fused code has none of these.

The benchmark suite has a pair of workloads that measure this. Both encode a list of bytes and then decode it with a count loop. In `bytes-static` the item decoder is known at compile time and fuses, and in `bytes-dynamic` it is chosen at run time, so it does not. JavaScript treats the two alike, and eco native runs the first markedly faster than the second. [Performance](/docs/performance) has the figures.

> **Designs we didn't use.** Matching a project's own helpers by name, such as the compiler's list encoder, would fuse more of the compiler at once, but it would tie fusion to one codebase. We inline the helpers instead, and fusion matches what they unfold into.

## Further reading

- [Reification](/docs/reification) — the general technique, and eco's other uses of it.
- [Span fusion](/docs/span-fusion) — the operations fused code is made of, and how a cursor survives a collection.
- [MLIR generation](/docs/mlir-generation) — fusion is one of the specialised emitters layered on the core generator.
- [Lowering passes](/docs/lowering-passes) — where the span lowering runs among the other passes.
- [Kernels](/docs/kernels) — the elm/bytes kernel that fusion falls back on.
- [The garbage collector](/docs/garbage-collector) — the nursery and the tenuring that the cursor has to survive.
- [Performance](/docs/performance) — the rest of the benchmark suite, wins and losses.
- The full design document: [Bytes fusion theory](https://github.com/eco-lang/eco-compiler/blob/master/design_docs/theory/compiler/bytes-fusion.md)
- Source: [`compiler/src/Compiler/GenerateMlir/BytesFusion`](https://github.com/eco-lang/eco-compiler/tree/master/compiler/src/Compiler/GenerateMlir/BytesFusion) and [`elm-kernel/src/bytes`](https://github.com/eco-lang/eco-compiler/tree/master/elm-kernel/src/bytes)
