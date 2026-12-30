---
title: "Span fusion"
description: "How eco compiles library loops over strings, arrays, lists and byte buffers into direct memory loops that LLVM can inline and vectorise, and keeps them correct while the garbage collector moves the data."
section: "The compiler"
sectionOrder: 2
order: 9
---

In a library loop such as `String.foldl` or `Array.map`, the expensive part is seldom the loop. It is the call to your function, once per element, through a closure. eco compiles these calls into loops in the program itself, next to the function they call, so that LLVM can inline the function and often vectorise the result. Strings, arrays, lists and byte buffers all go through one small set of operations. The hard part is the same for all four: keeping your place in an object that the garbage collector may move while you are reading it.

> **Background**
>
> - A [kernel](/docs/glossary#kernel) is a built-in library function implemented in C++ rather than Elm.
> - A [span](/docs/glossary#span) is a run of elements inside one heap object, all of the same width, one after another.
> - [Boxed and unboxed](/docs/glossary#boxed-and-unboxed): an unboxed value is a raw number; a boxed value is a pointer to a heap object.
> - A [safepoint](/docs/glossary#safepoint) is a point in compiled code where the collector is allowed to run, and may move objects.

## Counting spaces, sixteen at a time

```elm
countSpaces : String -> Int
countSpaces s =
    String.foldl
        (\c n ->
            if c == ' ' then
                n + 1

            else
                n
        )
        0
        s
```

In stock Elm, `String.foldl` is a kernel function: a loop in the library that calls the lambda for each character. Neither side can see the other. The loop does not know that the lambda is one comparison, and the lambda does not know that its argument has just been loaded from a string.

eco emits one operation in place of the kernel call. It holds the string, the starting value and, because the compiler has proved which function is passed, the name of that function (trimmed: operand types removed, and the long number that ends each name shortened to `…`, here and below):

```mlir
%3 = "eco.string.foldl"(%1, %2, %s) <{callee = @ESpans_countSpaces_$_…_lambda_…, result_kind = 1}> : (!eco.value, i64, !eco.value) -> i64
```

The back end expands that into a loop. A string that holds only ASCII is stored one byte per character, and this is the part of the expansion that handles it (trimmed):

```mlir
%14 = eco.span.cursor %5 published : !eco.value -> !eco.span.cursor<string, u8>
%15:2 = scf.while (%arg4 = %14, %arg5 = %13) : (!eco.span.cursor<string, u8>, i64) -> (!eco.span.cursor<string, u8>, i64) {
  ...
  %16 = eco.span.require %arg4, %c1_i64_5 : !eco.span.cursor<string, u8>, i64
  ...
  scf.condition(%17) %arg4, %arg5 : !eco.span.cursor<string, u8>, i64
} do {
^bb0(%arg4: !eco.span.cursor<string, u8>, %arg5: i64):
  %codePoint, %result = eco.span.read_char %5, %arg4 : !eco.span.cursor<string, u8>
  %16 = "eco.call"(%codePoint, %arg5) <{callee = @ESpans_countSpaces_$_…_lambda_…}> : (i32, i64) -> i64
  scf.yield %result, %16 : !eco.span.cursor<string, u8>, i64
}
```

A *cursor* is a position in a span, together with the span's end. The loop asks whether one more element remains, reads a character, calls the lambda directly and goes round with the advanced cursor.

LLVM now has the loop and the lambda in one place. It inlines the call, sees that what is left is a comparison and an addition, and does them sixteen characters at a time. The loop works on four groups of four characters side by side, and this is one of them (LLVM IR, trimmed):

```llvm
  %wide.load = load <4 x i8>, ptr %next.gep, align 1
  %179 = icmp eq <4 x i8> %wide.load, splat (i8 32)
  %183 = zext <4 x i1> %179 to <4 x i64>
  %187 = add <4 x i64> %vec.phi, %183
```

The number 32 is the space. There is no call left, no closure and no boxed character.

## One idea, four kinds of object

Strings, arrays, lists and buffers keep their own heap layouts, because each layout suits how its type is used. What they share is that their elements lie in spans, so one set of operations can serve them all: allocate an object with a cursor at its start, place a cursor on an existing object, ask how many elements remain, read, write, and finish a new object. The cursor's type says what it runs over.

| Object | Elements | What a cursor is in machine code |
|---|---|---|
| byte buffer | bytes | two pointers: current and end |
| string | bytes for ASCII text, otherwise 16-bit units | two pointers |
| array | Int, Float, Char, or a boxed value | two indexes |
| list chunk | Int, Float, Char, or a boxed value | two indexes |

A *list chunk* is a block of consecutive list elements. eco stores many long lists as chains of such blocks instead of one cell per element ([Runtime data structures](/docs/data-structures)).

The difference in the last column comes from storage. The elements of an array are always at a fixed distance from the start of one object, so an index is enough to find them. The characters of a string may be in the string itself, in a separate body for a large string, or in another string that this one is a slice of. No single starting point covers those, so a string's cursor holds real addresses.

No read or write checks the end of its span. The check is an operation of its own, `eco.span.require`, that has to come first, unless the loop's own bound already guarantees it. That is why a loop over a whole array has no checks at all. This is the loop that

```elm
scale : Float -> Array Float -> Array Float
scale k a =
    Array.map (\x -> x * k + 1) a
```

runs over the flat arrays that make up an Elm `Array` (trimmed):

```mlir
%11 = eco.span.length array %arg4 published : !eco.value -> i32
%12 = arith.extui %11 : i32 to i64
%13 = eco.span.cursor %arg4 published : !eco.value -> !eco.span.cursor<array, float>
%buffer_0, %cursor_1 = eco.span.alloc %11 : i32 -> !eco.value, !eco.span.cursor<array, float>
%14 = eco.span.resolve array %arg4
%15 = eco.span.resolve array %buffer_0
...
%16:2 = scf.for %arg5 = %c0_i64_2 to %12 step %c1_i64_3 iter_args(%arg6 = %14, %arg7 = %15) -> (!eco.value, !eco.value)  : i64 {
  %18 = eco.span.load %arg6, %13, %arg5 resolved : !eco.span.cursor<array, float> -> f64
  %19 = "eco.call"(%10, %18) <{callee = @EFloats_scale_$_…_lambda_…$cap}> : (f64, f64) -> f64
  eco.span.store %arg7, %cursor_1, %arg5, %19 resolved : !eco.span.cursor<array, float>, f64
  scf.yield %arg6, %arg7 : !eco.value, !eco.value
}
eco.span.finish %buffer_0, %cursor_1 : !eco.value, !eco.span.cursor<array, float>
```

`%10` is `k`, the value the lambda captured. It is read out of the closure once, before the loop. So are the addresses of the two arrays' elements, by `eco.span.resolve`; they are worked out again only after a call that may collect. After LLVM, the body is a multiplication and an addition on vectors of four floats.

## What becomes a span loop

Four kinds of call get this treatment, and they differ in what there is to recognise.

- **Kernel calls that take a function**: the maps and folds of `Array`, the folds of `String` with `any`, `all`, `map` and `filter`, and `List.map2` to `map5` and `sortWith`. Each becomes one operation, as above. `String.filter Char.isDigit s` becomes an `eco.string.filter` that names `Char.isDigit`.
- **`List` functions written in Elm.** `List.map`, `filter`, `foldl`, `length`, `reverse` and their relatives have no kernel call to replace, because in elm/core they are ordinary Elm. The compiler recognises them by where they come from, the `List` module of elm/core, and replaces the whole body. The body of the `List.map` specialized for `\x -> x * k` is one `eco.list.map`.
- **Kernel calls that take no function**, such as reading an array element, `String.slice` or appending two short strings. These become a short sequence that handles the common case in place and calls the kernel for the rest.
- **Encoders and decoders of `Bytes`**, which have a recogniser of their own ([Bytes fusion](/docs/bytes-fusion)).

Loops you write yourself benefit from the same ideas. A recursion that takes a string apart with `String.uncons` builds no `Maybe` and no tuple. One that builds a list with `::` collects its elements to one side and builds the list once, at the end ([with a known fault](#known-faults)). One that walks a list keeps its place with an index, so it need not make a new tail for every step.

The direct call depends on knowing the function. [Lambda set specialization](/docs/lambda-set-specialization) usually proves it, for lambdas, named functions, constructors, record accessors and partial applications. When more than one function could arrive, the loop applies the closure in the general way for each element, which is slower and still correct.

Some kernel calls are better left alone. Sorting without a comparison function spends its time in the C++ library's sort, and substring search in hand-written vector code. Inline loops would be slower than both.

## Mapping a list

`List.map` raises a question the array version does not: in what form should the result be? The loop reads both kinds of list, single cells and chunks. It could write chunks too, and then the map itself would be faster, but whatever reads the result next would pay for it. Taking `x :: rest` from a chunk has to make a small object that stands for the rest of the chunk, whereas in a chain of cells the rest is already there. The maps and filters therefore return single cells.

The order of the calls is fixed only where the result depends on it. `foldl` goes first to last and `foldr` last to first. The maps and filters go first to last, whatever order elm/core happens to use. Elm functions have no effects, so only a `Debug.log` inside the function could show the difference.

## Known faults

We know of two faults in these loops. Both affect native builds, with and without `--optimize`. The second is fixed in eco's source but not in the public 0.3.0 nightly.

`List.sortWith` agrees with JavaScript for a comparison built on `compare`, but not for one that never answers `EQ` or never answers `GT`. With `if a.k < b.k then LT else GT`, elements with equal keys come out in reverse, and with `if a.k < b.k then LT else EQ` the list is not sorted at all. Until that is fixed, write the comparison with `compare`.

A recursion that builds a list with `::` can return a wrong list if it names the recursive call first and then chooses whether to use it after the `::`:

```elm
order : List Int -> List Int
order list =
    case list of
        [] ->
            []

        h :: t ->
            let
                rest =
                    order t
            in
            h :: (if h < 100 then rest else [])
```

For a list of 1 to 9 this returns 9 to 1. Writing `order t` in place of `rest`, inside the `if`, gives the right list.

## When the object moves

eco's collector copies young objects to new addresses. Compiled code learns about a move only for values it holds as heap references, and the collector updates those. An index into an array stays right without help, because it counts from the start of the array, whose address is taken again from the updated reference. The two addresses in a string's or buffer's cursor do not. After a move, they point at memory that belongs to something else.

The rule is that no address into a string or buffer is used after an operation that may collect. The loop above, which counts spaces, cannot collect. This one can, because its lambda allocates two records for every character:

```elm
entries : String -> { last : Entry, count : Int }
entries s =
    String.foldl
        (\c acc -> { last = { char = c, index = acc.count }, count = acc.count + 1 })
        { last = { char = ' ', index = 0 }, count = 0 }
        s
```

This is what surrounds one call of that lambda in the LLVM IR (trimmed: most of the arguments of the call, and the lines that find where the string's characters are after the call):

```llvm
  %238 = ptrtoint ptr %eco.strdata.phi112 to i64
  %239 = ptrtoint ptr %201 to i64
  %240 = sub i64 %239, %238
  %241 = sub i64 %181, %238
  %statepoint_token487 = call token … @"ERebase_entries_$_…_lambda_…" …
  %242 = tail call ptr addrspace(1) @llvm.experimental.gc.result.p1(token %statepoint_token487)
  %243 = tail call coldcc ptr addrspace(1) @llvm.experimental.gc.relocate.p1(token %statepoint_token487, i32 0, i32 0)
  ...
  %281 = getelementptr i8, ptr %eco.strdata.phi, i64 %240
  %282 = getelementptr i8, ptr %eco.strdata.phi, i64 %241
```

Before the call, the two addresses of the cursor become distances from the start of the characters, `%240` and `%241`. `%243` is the string's reference as the collector left it. The start of the characters is looked up again from there, and the same distances give the cursor's two addresses in the new place.

The code that expands the loops contains none of this. It writes them as if nothing moved, and a single pass afterwards finds every cursor that is live across an operation that may collect and wraps the operation. A new kind of loop gets this for free. The pass then checks its own work: if a cursor could still reach a use across a collection, the function is rejected. A compile error is the right outcome, because the alternative is a write into somebody else's memory, noticed later and somewhere else.

All of this rests on knowing which operations may collect, and that is a list written by hand. It is currently incomplete, with a visible effect in one shape of `Bytes` encoder that [Bytes fusion](/docs/bytes-fusion) describes.

A loop that *writes* across a collection has a second problem. The collector promotes objects that have survived for a while, on the assumption that nothing writes to them any more ([The garbage collector](/docs/garbage-collector)). So an object that is still being filled carries a mark that keeps it young, and `eco.span.finish` removes it. From that point the object is an ordinary immutable Elm value.

> **Designs we didn't use.** The cursor could be a pointer that the collector itself updates, and then no rebuilding would be needed. But eco's collector takes every pointer it is given for the start of an object, where the header is, and a cursor points into the middle of one. The separate bodies of large buffers have no header to find at all.

## Further reading

- [Bytes fusion](/docs/bytes-fusion) — encoders and decoders, built from the same operations.
- [Lambda set specialization](/docs/lambda-set-specialization) — how the compiler knows which function a loop calls.
- [Runtime data structures](/docs/data-structures) — the forms of strings, buffers, arrays and lists that these loops read.
- [The garbage collector](/docs/garbage-collector) — why objects move, and when.
- [Lowering passes](/docs/lowering-passes) — where the expansion and the safety pass run.
- [Performance](/docs/performance) — what it all adds up to on the benchmark suite.
- The full design document: [Span fusion theory](https://github.com/eco-lang/eco-compiler/blob/master/design_docs/theory/compiler/span-fusion.md)
- Source: [`runtime/src/codegen/Passes`](https://github.com/eco-lang/eco-compiler/tree/master/runtime/src/codegen/Passes)
