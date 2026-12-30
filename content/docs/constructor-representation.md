---
title: "Constructor representation"
description: "How eco stores many Elm constructors without a heap object, so that a wrapper type or a Maybe around a string costs nothing, and why the form of a value depends on its type and never on the code that uses it."
section: "The compiler"
sectionOrder: 2
order: 7
---

Good Elm style wraps things. An id is a `UserId String` rather than a bare `String`, and anything that can be missing is a `Maybe`. Stored in the obvious way, each wrapper and each `Just` is a small heap object, allocated only to be taken apart again. eco stores many of them without one: a `UserId` *is* its string, and `Just user` *is* the user. Which types get this treatment follows from the type alone, and that restriction is the interesting part of the design.

> **Background**
>
> - [Stored form](/docs/glossary#stored-form): the way values of one type are held at run time.
> - [Boxed and unboxed](/docs/glossary#boxed-and-unboxed): a boxed value is a 64-bit word that points to a heap object or is a constant; an unboxed one is the raw number itself.
> - [Specialization](/docs/glossary#specialization): one copy of a function for one concrete type. After it, every type in the program is concrete.

## Five types, five answers

Here are the types of a small program, with a wrapper, a record, an enumeration and a union:

```elm
type UserId
    = UserId String


type alias User =
    { id : UserId, name : String }


type Level
    = Low
    | Medium
    | High


type Contact
    = Anonymous
    | Email String
    | Post String Int
```

The program also uses `Maybe User` and `Maybe Int`. This is how eco stores a value of each:

| Value | Stored as | Heap object for the constructor |
|---|---|---|
| `UserId s` | the string `s` | none |
| `Just user` | the record `user` | none |
| `Nothing : Maybe User` | a reserved word | none |
| `Just 5 : Maybe Int` | an object holding a raw 5 | one |
| `Low`, `Medium`, `High` | a constant with the constructor's number in it | none |
| `Anonymous` | a constant with its number in it | none |
| `Email s` | the pointer to `s`, with the number 1 added in spare bits | none |
| `Post s n` | a pointer to an object, with the number 2 added in spare bits | one |

All of this describes native programs; the [JVM backend](/docs/jvm-backend) keeps the ordinary object form for every type. The listings below are the compiler's output for functions of this program, compiled with inlining turned down (`--inline-threshold=0`) so that each stays visible. They are trimmed to the function bodies.

## A wrapper disappears

A type with one constructor and one field is stored as the field. Building it and unwrapping it both vanish:

```elm
userId : String -> UserId
userId raw =
    UserId (String.trim raw)
```

```mlir
^bb0(%raw: !eco.value):
  %1 = "eco.call"(%raw) <{callee = @Elm_Kernel_String_trim}> : (!eco.value) -> !eco.value
  "eco.return"(%1) : (!eco.value) -> ()
```

The function trims the string and returns it. The type checker has already made sure that nobody confuses a `UserId` with another string, so nothing at run time has to. It works for numbers too: `type Meters = Meters Float` is a raw 64-bit float everywhere, in registers and in the fields of other objects.

The gain goes beyond the allocation. Comparing two `UserId`s is comparing two strings, and a parser or a state function wrapped in a type is, once compiled, just a function.

A wrapper stays only where removing it is impossible or unsafe. `type T = T (List T)` would become a list of lists of lists without end, so it keeps its object, as does a type whose layout is known to eco's C++ [kernels](/docs/kernels).

## A `Maybe` that is its payload

In a type with two constructors, one empty and one with a single field, the full constructor can be stored as its payload, as long as some word is left over to mean the empty one. `Maybe User` qualifies, and the difference from `Maybe Int` shows in what the constructor `Just` compiles to. The program contains one specialization for each (trimmed, with the numbers in the names shortened to `…`):

```mlir
"func.func"() ({
    ^bb0(%arg0: !eco.value):
      "eco.return"(%arg0) : (!eco.value) -> ()
}) {function_type = (!eco.value) -> (!eco.value), sym_name = "Maybe_Just_$_…"}

"func.func"() ({
    ^bb0(%arg0: i64):
      %1 = "eco.construct.custom"(%arg0) {constructor = "Just", size = 1, slot_kinds = array<i8: 1>, tag = 0} : (i64) -> !eco.value
      "eco.return"(%1) : (!eco.value) -> ()
}) {function_type = (i64) -> (!eco.value), sym_name = "Maybe_Just_$_…"}
```

The first is `Just` for a `User`: a function that returns its argument. The second is `Just` for an `Int`, which allocates. An `Int` may be any 64-bit pattern, so no pattern is left to mean `Nothing`, and none is free to say "this is not a number". Boxing the integer to make room would allocate the very object we are trying to avoid.

Reading a `Maybe User` is a comparison with one word:

```elm
nameOf : Maybe User -> String
nameOf found =
    case found of
        Just user ->
            user.name

        Nothing ->
            "nobody"
```

```mlir
^bb0(%found: !eco.value):
  %1 = "eco.is_word"(%found) {constant = 2, index = 1023} : (!eco.value) -> i1
  %5 = "eco.case"(%1) ({
        %2 = "eco.string_literal"() {value = "nobody"} : () -> !eco.value
        "eco.yield"(%2) : (!eco.value) -> ()
  }, {
        %4 = "eco.project.record"(%found) {field_index = 1} : (!eco.value) -> !eco.value
        "eco.yield"(%4) : (!eco.value) -> ()
  }) {case_kind = "bool", tags = array<i64: 1, 0>} : (i1) -> !eco.value
  "eco.return"(%5) : (!eco.value) -> ()
```

The name is read straight out of `%found`, with no `Just` to step through.

Choosing the word for `Nothing` needs some care. eco already has a word that stands for every empty value, `""` and `[]` among them, and it will not do here: `Just ""` would be stored as that same word, and so would be `Nothing`. The words come from a range reserved for the purpose. A `Maybe` inside a `Maybe` takes a different one at each level, so `Nothing` and `Just Nothing` stay apart, and `Just` around a `Maybe User` still costs nothing.

## A number in the spare bits

`Contact` has three constructors, so one reserved word is not enough. But a heap address does not use all 64 bits of a word, and eco puts the constructor's number in the ones left over:

```elm
reach : Contact -> String
reach c =
    case c of
        Anonymous ->
            "nobody"

        Email address ->
            address

        Post street number ->
            street ++ String.fromInt number
```

```mlir
^bb0(%c: !eco.value):
  %1 = "eco.word_tag"(%c) : (!eco.value) -> i64
  %12 = "eco.case"(%1) ({
        %2 = "eco.string_literal"() {value = "nobody"} : () -> !eco.value
        "eco.yield"(%2) : (!eco.value) -> ()
  }, {
        %3 = "eco.untag"(%c) : (!eco.value) -> !eco.value
        "eco.yield"(%3) : (!eco.value) -> ()
  }, {
        %5 = "eco.untag"(%c) : (!eco.value) -> !eco.value
        %6 = "eco.project.custom"(%5) {field_index = 0} : (!eco.value) -> !eco.value
        ...
  }) {case_kind = "int", tags = array<i64: 0, 1, 2>} : (i64) -> !eco.value
```

`eco.word_tag` reads the number from the word itself, so the `case` picks its branch without touching memory. In the `Email` branch, removing the number leaves the address string: that constructor never had an object. `Post` has two fields and needs one, and its pointer carries the number 2.

A union gets this form only if at least one of its constructors can do without its object. The saved allocation is the purpose, and the faster `case` comes along with it. A field qualifies if its own words leave the spare bits alone, which strings, lists, records and tuples do and numbers do not. That is why `type Shape = Circle Float | Rect Float Float` gains nothing: every constructor there holds raw floats, so every shape is an ordinary object.

The garbage collector needs no special case for any of this. It looks only at the address part of a word, and when it moves an object it puts the other bits back. [Value representation](/docs/value-representation) shows the bits.

## Why only the type may decide

It would be easy to do better on some programs by looking at how they use a type. The rule is that eco does not. The form is computed from the concrete type's own structure, together with a fixed, audited list of the types that the C++ kernels build or read. No code is consulted.

The first reason is agreement. A value made in one module is taken apart in another, perhaps after passing through a list, a dictionary and a port. Every place that touches it has to know its form, and nothing in the word says which form it is in. If the form is a function of the type, then everyone who knows the type agrees without asking.

The second is stability. Suppose `Maybe String` became an ordinary object in programs that pass one to a certain kernel. One new call to that kernel, in one module, would change how every `Maybe String` in the program is stored, and so the code of modules nobody had edited. Nothing compiled for them could be used again, and [incremental builds](/docs/incremental-builds) would lose most of their value.

So where a kernel and a cheaper form collide, we settle it once for all programs. Either the type is on the list and is always an ordinary object, as `Dict` and `Task` are, or the C++ code learns the cheaper form. We prefer the second, because a listed type costs every program that uses it. For the `Maybe String` that kernels exchange with Elm it takes a few lines of C++, among them a `Just` that returns its argument.

The rule leaves one danger. If the compiler lost track of a value's type somewhere, two parts of the program could disagree about its form, and one of them would quietly read the wrong thing. eco therefore compares the forms wherever a value passes between two places that record different types for it, and stops the compile if they differ. It would be simpler to fall back to an ordinary object there, but that would hide a compiler bug, and would make the form depend on the whole program again.

## `Debug` still shows what you wrote

At run time a `UserId` is only a string. This program prints one anyway, along with the other values above:

```text
user id: UserId "bob"
found: Just { id = UserId "ann", name = "Ann" }
missing: Nothing
half: Just 5
level: Medium
contact: Email "ann@example.com"
wrapped twice: Just Nothing
```

The constructors come from the type rather than from the value. eco's native programs carry a description of each type they need to print, and the call to `Debug.log` names the description of its argument's type as it was written, before any wrapper was removed. The description of `Maybe User` says that its values are stored bare, that the bare value is a `Just`, and which word is `Nothing`. The printer walks the value and the description together and puts back what is missing.

Ports and program flags read the same descriptions, so a host program never sees any of these forms ([Ports and embedding](/docs/ports-and-embedding)).

## Several fields

A type with one constructor and two or three fields, such as the result of a parser step, has no spare form to use. When such a value is stored it needs an object. Most of them are never stored: a function returns one and its caller takes it apart at once. For those, eco compiles the function so that it returns the fields in registers, and the object is never built. The type's stored form is unchanged, so the rule of the previous sections holds. [MLIR generation](/docs/mlir-generation) covers how such functions are compiled.

> **Designs we didn't use.** The word for `Nothing` could be found by searching for a word the payload type happens not to use. We rejected it because the supply runs out for nested types, and because a choice made for an outer type would then restrict the types inside it. A reserved word for each level of nesting can also be written down once, in the compiler and in C++ alike.

## Further reading

- [Value representation](/docs/value-representation) — the bits of the value word, and the constants and spare bits used here.
- [Monomorphization](/docs/monomorphization) — the step that makes every type concrete, and so makes this choice possible.
- [Global optimization](/docs/global-optimization) — the steps that run once the forms are fixed.
- [Kernels](/docs/kernels) — the C++ code that has to agree about them.
- The full design document: [Constructor representation theory](https://github.com/eco-lang/eco-compiler/blob/master/design_docs/theory/compiler/constructor-representation.md)
- Source: [`compiler/src/Compiler/MonoOpt`](https://github.com/eco-lang/eco-compiler/tree/master/compiler/src/Compiler/MonoOpt)
