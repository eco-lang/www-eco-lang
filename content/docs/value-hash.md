---
title: "Hashing any value"
description: "How eco hashes every Elm value with one function that follows ==, so that a dictionary can take any type as its key, and how strings and wrapped values remember their hash."
section: "The runtime"
sectionOrder: 4
order: 5
---

Elm's `Dict` takes only keys that are `comparable`, so a custom type or a record cannot be one. eco's runtime can hash any Elm value, and the `eco/system` package builds dictionaries and sets on that hash that take every key `==` can compare. No type class or key function is involved, because each value on the heap already describes itself well enough to be walked. The one rule is that equal values have equal hashes, and most of the design is about keeping that rule when one value can be stored in several ways.

> **Background**
>
> - A [value hash](/docs/glossary#value-hash) is a number computed from a value's content, used to find the value in a table without comparing it with every entry.
> - A [stored form](/docs/glossary#stored-form) is one of the layouts eco may choose for a value of a given type.
> - [Boxed and unboxed](/docs/glossary#boxed-and-unboxed): a boxed value is reached through a pointer; an unboxed one is stored directly as a machine number.

## A dictionary keyed by a custom type

This counts how often each card turns up. `Card` is not comparable, so `Dict` would refuse it:

```elm
import SeqDict exposing (SeqDict)

type Suit
    = Hearts
    | Spades

type Card
    = Joker
    | Card Suit Int

counts : List Card -> SeqDict Card Int
counts cards =
    List.foldl
        (\card -> SeqDict.update card (\n -> Just (Maybe.withDefault 0 n + 1)))
        SeqDict.empty
        cards
```

For the cards `Card Spades 1`, `Joker`, `Card Hearts 12`, `Card Spades 1`, `Joker`, `Card Spades 1`, printing `SeqDict.toList` of the result gives:

```text
[(Card Spades 1,3),(Joker,2),(Card Hearts 12,1)]
```

The entries come out in the order their keys were first inserted, not in the order of their hashes. The package has several collections of this kind:

| Module | What it is |
|---|---|
| `SeqDict`, `SeqSet` | a dictionary and a set that keep insertion order |
| `Kv` | a dictionary with no order, for tables that are only looked up; its fold is called `foldUnordered` |
| `HashedDict`, `HashedSet` | as `SeqDict` and `SeqSet`, with keys that carry their own hash |
| `Interned` | keeps one copy of each distinct value and gives it a small number |
| `Hash` | pairs a value with its hash |

All of the tables are built on a 32-way tree. A lookup takes five bits of the hash at each level to find a candidate, compares the full hash stored beside it, and then calls `==`. The hash only finds candidates, and `==` always decides, so two different keys that happen to share a hash cost time and never give a wrong answer. `SeqDict` adds an array of the entries in insertion order. We chose insertion order as the visible one because it is the same whichever hash function produced the tree.

## Why no type class is needed

In Haskell or Rust a type must say how it is hashed, through an instance or a trait, because the compiled program knows nothing else about it. Elm has no such mechanism, but its `==` already works on every type without one, and the hash works in the same way. An eco heap object starts with a header that says what kind of object it is, and the object records which of its fields are raw numbers and which are pointers (see [Value representation](/docs/value-representation)). One function in the runtime can therefore walk any value, mixing each part into a 32-bit state as it goes. It mixes in a marker for each kind of value first, so that the character `'a'` and the string `"a"` differ.

A function value cannot be a key, for the reason it cannot be compared: `==` on functions has no answer in Elm.

Where the compiler knows the key's type, it does not need the walk. For a lookup with the key `{ x = List.length args, y = 2 }`, it emits the steps in line (trimmed: the lines that count parts against the limit described below are removed, and `%38` is the state after them):

```mlir
%31 = "eco.hash.mix"(%29, %29) {kind = "marker", marker = 11 : i64} : (i64, i64) -> i64
%32 = "eco.project.record"(%19) {field_index = 0} : (!eco.value) -> i64
%33 = "eco.hash.mix"(%31, %32) {kind = "int"} : (i64, i64) -> i64
%40 = "eco.project.record"(%19) {field_index = 1} : (!eco.value) -> i64
%41 = "eco.hash.mix"(%38, %40) {kind = "int"} : (i64, i64) -> i64
%52 = "eco.hash.finish"(%50) : (i64) -> i64
```

Marker 11 means "record". The two fields are then mixed in as raw integers, with no call and no inspection of the object's kinds. One table can hold keys whose hashes were computed by different routes, so the in-line steps must give exactly the number the walk gives. A faster route that disagreed about one value would make a lookup miss an entry that is there, and nothing would report it.

## Equal values, equal hashes

If `a == b`, then `a` and `b` have the same hash. That is the whole promise. It is harder to keep than it looks, because eco stores equal values in different forms. A string of four hundred ASCII characters may be a flat array of bytes, a view into a longer run of bytes, or a slice of an array of 16-bit units. The three lookups below use one of each, and all of them must find the same entry:

```elm
long =
    String.repeat 200 "ab"

table =
    SeqDict.fromList [ ( long, 1 ) ]

SeqDict.get (String.join "" (List.repeat 200 "ab")) table  -- Just 1
SeqDict.get (String.slice 1 401 ("x" ++ long)) table       -- Just 1
SeqDict.get (String.slice 1 401 ("é" ++ long)) table       -- Just 1
```

The walk therefore hashes what a value means, not how it is laid out. A string is hashed by its UTF-16 code units, whichever form holds them. A list is hashed by its elements, whether they sit in single cells or in dense chunks. A `Dict` is hashed entry by entry in key order, since `==` ignores the shape of its tree. Minus zero hashes as zero, because in Elm the two are equal, and a lookup with `-0.0` finds the entry stored under `0.0`.

The walk also has a limit, so that a huge key does not make every lookup slow. It goes at most 16 levels deep and visits at most 256 list elements, entries and fields. Strings and `Bytes` are always read whole, because long keys such as file paths and qualified names often share a beginning. Large structures that differ only beyond the limit get the same hash, and `==` tells them apart more slowly.

> **Designs we didn't use.** The `Hash` module could have let a program read the number. We decided against it, because a program could then write the number to a file or send it elsewhere, where it means nothing: it follows the stored form the compiler chose for the type, so it can differ between two builds of one program, and the JavaScript output uses a different function altogether.

## Strings remember their hash

The same string is often used as a key again and again, so a string can keep its hash inside its own heap object, in a slot that is filled the first time it is needed. Slices, joined strings and large strings always have the slot, and flat strings have it from 32 code units up. Below that, computing the hash takes less time than the slot is worth.

The hash of a string's units is a CRC32C checksum, which was chosen for an unusual reason. The checksum of `a ++ b` can be worked out from the checksums of `a` and `b` without reading either string again, so a long string built from pieces that already have theirs costs almost nothing to hash. x86-64 processors also have an instruction for it. Faster string hashes exist, but the ones we looked at either cannot be composed in this way or need 64 bits of state.

Filling the slot is a write into an object the program can already see, which eco otherwise never does. [The garbage collector](/docs/garbage-collector) explains why this one is safe.

Equality profits as well. If two strings both have their checksum and the checksums differ, the strings are unequal, and nothing needs to be read.

## Pairing a value with its hash

Other values get no hidden slot, because it would cost a word in every object for a hash that few programs ask for. A program asks for one instead:

```elm
hashed : a -> Hashed a
value : Hashed a -> a
```

Two `Hashed` values are compared by their hashes first and by their contents only if those agree. Inside a larger value, a `Hashed` part contributes its stored number and is not walked. That makes a difference for recursive types, where each node can be hashed without visiting anything below it:

```elm
type Expr
    = Num Int
    | Add (Hashed Expr) (Hashed Expr)

add : Hashed Expr -> Hashed Expr -> HashedSet Expr -> ( Hashed Expr, HashedSet Expr )
add a b set =
    HashedSet.intern (Hash.hashed (Add a b)) set
```

`HashedSet.intern` returns the stored copy if an equal value is present and adds the value otherwise, so equal expressions end up as one object. This technique is called hash-consing. Starting from `Num 1` and applying `add e e` sixty times describes a tree with 2^60 leaves. The set holds 61 nodes, and building the tree a second time gives back the same top node, which compares equal at once. eco's compiler represents its concrete types this way, so a table keyed by type looks at one node for each lookup.

A `Hashed` often needs no object of its own. When a constructor is built directly for `Hash.hashed`, its object gets one extra word to hold the hash, and the `Hashed` is the same pointer with one spare bit set. Lists, tuples and short strings have no such slot and are wrapped in a small object with the hash and the value.

One fault is known here. In a type such as `type Name = Local String | Global String`, both constructors are stored as the string's own pointer, with the constructor's number in spare bits of it ([Constructor representation](/docs/constructor-representation) gives the rules). The native `Hash.hashed` can leave that number out of the hash:

```elm
Hash.hashed (Global "ab") == Hash.hashed (Global (String.fromList [ 'a', 'b' ]))
-- False, although the two values are equal
```

A `HashedDict` given those two keys keeps both. The first constructor of a type is not affected, nor are `SeqDict`, `SeqSet` and `Kv` with the plain value as the key, nor is JavaScript output.

## When `Dict` is still the better choice

A hash table and a balanced tree of comparable keys are good at different things.

| | `Dict` | `SeqDict` |
|---|---|---|
| Keys | `comparable` only | anything `==` can compare |
| Order of `toList` | by key | by insertion |
| Work in a lookup | about log2(n) comparisons | one hash, a few steps down a shallow tree, usually one `==` |
| Memory | one tree | a tree and an array that share the entries |
| `==` on two of them | compares entries in key order | compares entries in insertion order; `unorderedEquals` ignores it |

In a large table we expect a lookup in a `SeqDict` to be the faster of the two, because it visits fewer nodes. The gain shrinks for small tables, and building a table gains less than looking things up, since a `SeqDict` has two structures to fill. We have no published comparison of the two; [Performance](/docs/performance) has the times for `Dict` itself.

We would use `Dict` where the program wants the entries sorted, or where the keys are large and usually differ early: a comparison stops at the first difference, while a hash has to read the key. `Dict` is also part of elm/core, so code that uses it still compiles with stock Elm, while `eco/system` is for eco only. For keys that are not comparable, a hash replaces the usual workaround of turning each key into a string.

## Further reading

- [Runtime data structures](/docs/data-structures) — the stored forms of strings and lists that the hash has to see through.
- [Constructor representation](/docs/constructor-representation) — how a constructor's number ends up in a pointer.
- [The garbage collector](/docs/garbage-collector) — why published objects are never written, with this one exception.
- [System libraries](/docs/system-libraries) — the rest of the `eco/system` package.
- The full design document: [Value hash theory](https://github.com/eco-lang/eco-compiler/blob/master/design_docs/theory/runtime/value-hash.md)
- Source: [`system-kernel/src`](https://github.com/eco-lang/eco-compiler/tree/master/system-kernel/src)
