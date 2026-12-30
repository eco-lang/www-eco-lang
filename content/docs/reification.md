---
title: "Reification"
description: "How eco gives an Elm library type a different implementation from the library's own without changing anything a program can observe: string and list layouts in the runtime, elm/bytes encoders compiled to buffer writes, small wrappers that vanish, and where the technique could go next."
section: "Introduction"
sectionOrder: 1
order: 7
---

An Elm module can export a type without its constructors, so that the rest of the program reaches its values only through the functions the module provides. That separates an API from its implementation, and it leaves eco free to implement the same API another way. We call this *reification*: taking an existing abstraction and making it concrete in a different way to the original. eco reifies strings and lists in its runtime, and `elm/bytes` encoders and decoders in its compiler. No program can tell the difference, except by how fast it runs.

> **Background**
>
> - An [opaque type](/docs/glossary#opaque-type) is a custom type exported without its constructors, so only its own module can build or take apart its values.
> - A [kernel](/docs/glossary#kernel) is a library function with no Elm body. eco implements Elm's kernels in C++ ([Kernels](/docs/kernels)).
> - A [span](/docs/glossary#span) is a run of equal-width elements inside one heap object, such as the bytes of a buffer.

The word has other uses in programming languages, most often for turning something implicit into a value a program can hold. Ours can run the other way: bytes fusion turns a value, an encoder, into code.

## Strings: one type, several layouts

In stock Elm a `String` is a JavaScript string. In eco it has six [stored forms](/docs/glossary#stored-form), among them a flat UTF-16 array, a compact form for ASCII text, a slice that shares another string's buffer, and a rope that joins two strings without copying either. The API is unchanged. A long `String.slice` shares the original's buffer instead of copying it, and building a long string by repeated `++` does not copy quadratically, but every form of a string compares, orders and prints the same as every other.

The runtime chooses a form for each string it builds. Kernels reach strings only through a small interface, so adding a form changes kernels only where they create strings. [Runtime data structures](/docs/data-structures) describes the forms and how the runtime chooses between them.

## Lists: chunks behind the constructors

`List` is not opaque: `[]` and `::` are its constructors, and any program can match on them. Its layout is still hidden, because a match is the only way to look inside a list, and the compiler writes every match. eco's lists can mix 24-byte cons cells with *chunk views* over dense arrays, which bulk operations such as `reverse` and `append` produce, and compiled code tests which one it holds before taking a head or a tail.

The same reasoning covers a program's own types. Since the compiler writes every construction and every match, it can store `type Id = Id String` as the bare string and `Just "x"` as `"x"`, with no object for the wrapper. [Constructor representation](/docs/constructor-representation) explains which types qualify.

## Encoders: a value becomes code

Strings and lists change how values are stored. Bytes fusion goes further and changes what the program does. In `elm/bytes` an `Encoder` is an opaque value, a tree that describes what to write, which the library walks twice: once to size the buffer and once to fill it. Since a program can only hand the tree to `encode`, nothing depends on the tree being built at all.

```elm
encodeRgb : Int -> Int -> Int -> Bytes
encodeRgb r g b =
    E.encode (E.sequence [ E.unsignedInt8 r, E.unsignedInt8 g, E.unsignedInt8 b ])
```

Where the compiler can read an encoder's shape from the program, it works out the size, allocates the buffer once and writes each value straight into it. This is the whole body of `encodeRgb` as eco emits it (trimmed: attributes that only restate operand types are removed):

```mlir
%3 = "arith.constant"() {value = 3 : i32} : () -> i32
%4, %5 = "eco.span.alloc"(%3) : (i32) -> (!eco.value, !eco.span.cursor<bytes, u8>)
%6 = "eco.span.write"(%4, %5, %r) : (!eco.value, !eco.span.cursor<bytes, u8>, i64) -> !eco.span.cursor<bytes, u8>
%7 = "eco.span.write"(%4, %6, %g) : (!eco.value, !eco.span.cursor<bytes, u8>, i64) -> !eco.span.cursor<bytes, u8>
%8 = "eco.span.write"(%4, %7, %b) : (!eco.value, !eco.span.cursor<bytes, u8>, i64) -> !eco.span.cursor<bytes, u8>
"eco.span.finish"(%4, %8) : (!eco.value, !eco.span.cursor<bytes, u8>) -> ()
"eco.return"(%4) : (!eco.value) -> ()
```

There is no `Encoder` value anywhere in it. Decoders get the same treatment, and the [Performance](/docs/performance) page has a workload that shows what it is worth. [Bytes fusion](/docs/bytes-fusion) covers it in full: how sizes are computed, why decoders fuse whole or not at all, and how a cursor survives the garbage collector.

The operations in the listing are not special to bytes. Library loops over strings, arrays and lists compile to the same ones, with the callback inlined where the compiler knows it ([Span fusion](/docs/span-fusion)).

## The original stays the reference

Every reification in eco keeps the original implementation as both its reference and its fallback. A part of an encoder that bytes fusion cannot read is handed to the `elm/bytes` kernel, and a decoder it cannot read whole stays a kernel call. The kernel defines the right answer, so a missed shape costs speed and does not change the result. In the runtime, tests run every string operation on every form, and the answers must agree.

Immutability is what makes the technique safe. A slice can share another string's buffer, and fused code can compute a value at a different point from the source, only because no Elm value ever changes once it is built.

## Where it could go next

The technique applies wherever a library hides its representation behind a custom type, and Elm's libraries do that often. Two candidates stand out. Neither is built.

`Vec4` and the other vector and matrix types of `elm-explorations/linear-algebra` are opaque, and their kernels build each one as a small array of floats, in the browser and in eco alike. Native code could keep a `Vec4` as four floats in registers instead, and compile arithmetic on it inline, rather than allocate a heap object for every result.

`Html` is built from `VirtualDom.Node`, which is also opaque. A WebAssembly build of an Elm application could build and diff the virtual DOM in its own heap and send the browser only the patches, with no change to programs written against `elm/html`. The open question there is what it costs to cross from WebAssembly into the browser's DOM, which every patch has to do.

> **Designs we didn't use.** A faster representation could instead be offered as a new API, such as a mutable buffer type, for programmers to opt into. That would split programs and packages into those that use it and those that do not. Reification gives the speed to unmodified Elm code.

## Further reading

- [Bytes fusion](/docs/bytes-fusion) — the compiler's largest reification, in full.
- [Runtime data structures](/docs/data-structures) — the string and list forms, and how the runtime chooses between them.
- [Constructor representation](/docs/constructor-representation) — how wrappers and `Maybe` are stored without an object.
- [Kernels](/docs/kernels) — the C++ implementations that reified code falls back on.
- The full design document: [Bytes fusion theory](https://github.com/eco-lang/eco-compiler/blob/master/design_docs/theory/compiler/bytes-fusion.md)
- Source: [`compiler/src/Compiler/GenerateMlir/BytesFusion`](https://github.com/eco-lang/eco-compiler/tree/master/compiler/src/Compiler/GenerateMlir/BytesFusion)
