---
title: "Monomorphization"
description: "How eco turns polymorphic Elm into one specialized copy of each function per concrete type, by re-running the type checker's unifier for every use, so that native code can store numbers unboxed."
section: "The compiler"
sectionOrder: 2
order: 4
---

A function that works for any type has to become one copy per type, because native code needs to know how big a value is and where its bits live. Elm's `identity : a -> a` is one function in JavaScript, where any variable can hold any value. In eco an `Int` is a 64-bit integer passed in a register and a `String` is a pointer to the heap, so `identity` at `Int` and `identity` at `String` are different machine code. Monomorphization makes those copies, and it does it by running the type checker's own unifier again, once for each use.

> **Background**
> - [Specialization](/docs/glossary#specialization): one copy of a function for one concrete type.
> - [Boxed and unboxed](/docs/glossary#boxed-and-unboxed): a boxed value is a pointer to a heap object; an unboxed one is the raw number itself.
> - Union-find: a structure that keeps track of which things have been proved equal, by grouping them into sets.

## One copy per type

Take a small program with two polymorphic functions:

```elm
identity2 : a -> a
identity2 x =
    x


add : number -> number -> number
add a b =
    a + b


main =
    let
        i = identity2 42
        s = identity2 "hi"
        n = add 1 2
        f = add 1.5 2.5
        ints = List.map double [ 1, 2, 3 ]
        lens = List.map String.length [ "a", "bb" ]
    in
    ...
```

With inlining turned down (`--inline-threshold=0`), so that every copy stays visible, eco produces these function signatures (trimmed to the name and type):

```mlir
Poly_identity2_$_1998209466625704 : (!eco.value) -> (!eco.value)
Poly_identity2_$_478885444851942  : (i64) -> (i64)
Poly_add_$_1704162520420469       : (i64, i64) -> (i64)
Poly_add_$_511396910102350        : (f64, f64) -> (f64)
List_map_$_1312302048637404       : (!eco.value, !eco.value) -> (!eco.value)
List_map_$_1727756923920026       : (!eco.value, !eco.value) -> (!eco.value)
```

`identity2` has two copies: one for `String`, taking and returning `!eco.value` (a boxed value), and one for `Int`, taking and returning a raw `i64`. `add` has one copy over 64-bit integers, whose body is `eco.int.add`, and one over 64-bit floats, whose body is `eco.float.add`. The two copies of `List.map` have the same signature, because a list is a boxed value whatever it holds, but their bodies differ. The first maps `Int`s to `Int`s by calling `double`, the second `String`s to `Int`s by calling `String.length`, and code inside each knows whether the list elements are stored unboxed.

At default settings the small copies disappear. The inliner that runs after monomorphization replaces `identity2 42` by `42` and `add 1 2` by a single `eco.int.add`, and the prune that follows removes the specializations nothing calls any more. Monomorphization creates the copies; later steps decide which survive.

This is the approach of MLton and of Rust generics and C++ templates, and the opposite of OCaml and, by default, GHC, which compile one copy of a polymorphic function over a uniform boxed representation. Copying costs code size and compile time. We think it is the right trade for Elm, because the whole program is known and unboxed numbers depend on it.

## Names that stay put

The names follow one pattern, `Module_name_$_N`. The number is a hash of what makes this instance different from the others: what each type variable of the declaration stands for, and which functions it is known to be passed. A counter would be shorter, but then one added function would renumber every function after it, and the code of every module that mentions them would change with it. With a hash, a name depends only on the thing it names. `List.sum` at `Int`, which the program above also uses, is `List_sum_$_1916618634393336`, and it has the same name in any other program that sums a list of integers. (The public 0.3.0 nightly numbers its copies with a counter instead.)

[Incremental builds](/docs/incremental-builds) rely on this. The hash leaves out whatever the declaration itself fixes, so adding an `Int` parameter to a function changes its body but not its name. Two specializations that hashed to the same name would be a disaster, so the compiler checks and stops if it ever happens.

## Specialization is type inference, run again

The type checker has proved the program well typed, but it has not said what each type variable inside a polymorphic body becomes at one particular use. eco answers that question with the type checker's own machinery. A request to specialize one function at one concrete type is a demand. To meet it, eco loads the function's definition into a fresh, empty store, states the demanded type as the first fact, and runs the unifier over the body. Every function the finished body mentions is then a further demand, at whatever concrete type the unifier worked out for it. The process starts from `main` and ends when nothing is left to translate.

The store is a union-find structure. Each type variable is one point; unifying two types merges their points into one group; and a group can be bound to a concrete type. Because every occurrence of a variable is the same point, a fact learned anywhere in the body reaches every place that variable appears, whatever order the facts arrive in. That matters in Elm, where concreteness often flows backwards, from a consumer to its producer: a list built in one place learns that it holds `Float`s only where it is later summed into a `Float`. A merging store handles that direction with no extra machinery.

Each specialization gets a fresh store, so one specialization's facts can never bind a variable in another. Under a real unifier such a leak would be fatal, because a wrong binding becomes a wrong memory layout.

## The order of the work does not matter

The compiler could work through the demands in any order, and the output would be the same, byte for byte. That is a property we designed for and test: one check compiles a set of programs, and the compiler itself, with the work shuffled, and compares the bytes.

Two rules give it. A demand is filed in a registry under a key, and filing does nothing else. The key holds everything the demand says, so a second demand for the same key has nothing to add, and an entry already translated is never revised. And only a *finished* specialization schedules work, for the functions its final body refers to. A body can be translated more than once before it settles, and a function that only a discarded attempt mentioned never becomes part of the program.

The payoff is that each specialization is a function of its definition and its key. One kept from an earlier build can therefore stand in for one made in this build.

Keys compare types up to what code generation can see. A type variable that nothing ever fixed, such as the element type of an empty list passed to `List.length`, is always boxed, so all such variables compare equal regardless of their internal numbers. Otherwise every demand would split into identical copies.

## `number` stays open until the end

Elm's `number` can be `Int` or `Float`, and the right answer often appears late. While a function is being translated, eco therefore never guesses: a `number` that nothing has fixed stays open. It is closed to `Int`, which is Elm's own default, at two points only. One is when the call it belongs to is filed as a demand, because by then the caller's store holds everything that call says about the type. The other is a final pass once all the work is done. An earlier guess of `Int` would be wrong exactly where a later consumer needs a `Float`.

This program exercises it:

```elm
main =
    let
        n = 30
        a = n + 1
        b = n * 1.5
        c = 10 + 3
    in
    text (String.fromInt a ++ " " ++ String.fromFloat b ++ " " ++ Debug.toString c)
```

The output starts like this (trimmed):

```mlir
%0 = "arith.constant"() {value = 30 : i64} : () -> i64
%1 = "arith.constant"() {value = 30.0 : f64} : () -> f64
%8 = "arith.constant"() {value = 10 : i64} : () -> i64
%9 = "arith.constant"() {value = 3 : i64} : () -> i64
%2 = "eco.int.add"(%8, %9) : (i64, i64) -> i64
%11 = "arith.constant"() {value = 1.5 : f64} : () -> f64
%3 = "eco.float.mul"(%1, %11) : (f64, f64) -> f64
%13 = "arith.constant"() {value = 1 : i64} : () -> i64
%4 = "eco.int.add"(%0, %13) : (i64, i64) -> i64
...
%20 = "eco.call"(%2, %19) <{callee = @Elm_Kernel_Debug_toString_typed_Int}> : (i64, i64) -> !eco.value
```

The single `let n = 30` is used at `Int` (in `n + 1`) and at `Float` (in `n * 1.5`), so it is split into two constants, one of each type. `c = 10 + 3` reaches only `Debug.toString`, which accepts any value, so nothing fixes its type. It closes to `Int`, and the sum is passed to the version of `Debug.toString` that takes a raw integer. It is never boxed at all.

When an open `number` meets a variable that accepts any value, as here, the number wins. Unifying it the other way would type an unboxed integer as a pointer.

## One name, several types

The constant `n` is the simplest case of a general problem. A name bound by `let` can be used at several types in one body, but the store has one point per variable, and one point can hold only one answer. eco translates the body of the `let` first, notes each type the name is used at, and then makes one copy of the definition for each.

Local polymorphic functions need this, and so do some plain values. `{ a = Nothing }`, used once as holding a `Maybe Int` and once as holding a `Maybe String`, is one value in Elm. In eco the two types of `Maybe` are stored differently ([Constructor representation](/docs/constructor-representation) explains why), so it has to be two. Computing a pure value twice cannot change a result. The one thing a reader could notice is that a `Debug.log` inside such a definition prints twice.

## Lambda sets travel in the same store

Every function arrow loaded into a specialization's store also carries a slot for a lambda set: the set of functions that can arrive at that place. The same unifier that merges types joins these sets. The sets become part of a specialization's key, so a higher-order function such as `List.map` gets one copy for each known function its callers pass, and inside each copy the calls through the function parameter can be made direct. That is how the two copies of `List.map` above came to name `double` and `String.length`. [Lambda-set specialization](/docs/lambda-set-specialization) explains the analysis; the point here is that it needs no traversal of its own, because monomorphization already does the per-arrow typing and unification it is built on.

## When the demand list never ends

The work is finite unless the program uses polymorphic recursion, which legal Elm can express through annotated mutual recursion:

```elm
type Nested a
    = Flat a
    | Nest (Nested (List a))


depth : Nested a -> Int
depth n =
    case n of
        Flat _ ->
            0

        Nest inner ->
            1 + depthMore inner


depthMore : Nested a -> Int
depthMore n =
    depth n
```

Specializing `depth` at `Nested Int` demands `depthMore` at `Nested (List Int)`, which demands `depth` at that type, which demands `List (List Int)`, and so on for ever. Elm's own compiler accepts this program, because in JavaScript one copy of `depth` serves every type. eco refuses it. It follows the chain of specializations that led to each new one, and stops when the type of the same function keeps growing along it:

```text
-- MONOMORPHIZATION ERROR ------------------------------------------------------

An error occurred during monomorphization:

    polymorphic recursion cannot be monomorphized: PolyRec.depth (author/project)
  it calls itself, directly or through other definitions, at ever larger types (each turn of the recursion needs a new specialization; 3 created so far).
  Eco specializes every function for each type it is used at, so a program like this has no finite set of specializations. Make the recursion use the same type at each call, for example by wrapping the growing value in a custom type.
```

This is a real limit of the approach, and the one we accept in return for unboxed values. Limits on the size of a type and on the number of copies of one function stand behind the check.

## Two engines

Monomorphization has two engines, which share everything except how one definition is specialized. The *solver engine*, described above, is the one eco uses. The *substitution engine* carries a map from type variables to concrete types down each body. It works forward only, depends on the order in which it meets facts, and fails silently, and most of its machinery exists to retrofit the backward flow that a union-find store handles for free.

We keep the second engine as a check on the first. A comparison mode runs both on the same program and fails when their outputs differ, which tests the solver engine against an independent implementation. It is not a second way to ship a program: it loses types in places, and in eco a lost type can mean a value stored in the wrong form.

## Keeping it affordable

The compiler compiles itself, so the pass's cost on its own source sets the limit. Types are hash-consed: each distinct type is built once and shared, because otherwise the self-compile builds many times more type nodes than there are distinct types, and the garbage collector's cost grows with everything that survives.

Some specializations have nothing calling them by the end of the pass, and inlining leaves more, so the prune runs twice: once here and once after the inliner.

> **Designs we didn't use.** We considered querying a saved snapshot of the type checker's solved state instead of recording what monomorphization needs. It fails because the solved state has lost the instantiation edges that let-polymorphism needs, and it covers one module while monomorphization is whole-program. Its central idea, that the solver's roots are a type variable's identity, is the one we use: the front end records exactly those roots.

## Further reading

- [Lambda-set specialization](/docs/lambda-set-specialization) — the analysis that runs inside monomorphization's store.
- [Constructor representation](/docs/constructor-representation) — how each concrete type is stored, decided as soon as the types are known.
- [Global optimization](/docs/global-optimization) — inlining, pruning and call kinds after specialization.
- [Incremental builds](/docs/incremental-builds) — what stable names and order-free work make possible.
- [Value representation](/docs/value-representation) — why `Int`, `Float` and `Char` can be stored unboxed.
- The full design document: [Monomorphization theory](https://github.com/eco-lang/eco-compiler/blob/master/design_docs/theory/compiler/monomorphization.md)
- Source: [`compiler/src/Compiler/Monomorphize`](https://github.com/eco-lang/eco-compiler/tree/master/compiler/src/Compiler/Monomorphize)
