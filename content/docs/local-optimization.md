---
title: "Local optimization"
description: "Before types are concrete, eco changes a program's shape and keeps every type: pattern matches become decision trees, self-recursion becomes loops, nested functions are merged, and functions gain the parameters their types declare."
section: "The compiler"
sectionOrder: 2
order: 3
---

Some optimisations need to know whether `a` will turn out to be `Int` or `String`. Others are correct whatever it is, and those are worth doing early, once per definition rather than once for each type the definition is used at. Local optimization is this second kind. It turns pattern matches into decision trees, self-recursive functions into loops and a few operators into the code they stand for, and it does all of it without losing a single type, because the phases after it specialize the program from those types.

> **Background**
> - Decision tree: a compiled `case`, where each test looks at one part of the value and picks the next test.
> - Tail call: a call that is the last thing a function does, so its stack frame can be reused.
> - [Staging and arity](/docs/glossary#staging-and-arity): how a curried function's arguments are grouped into calls.

## Change the shape, keep the types

A rewrite belongs in this phase only if it passes three tests: it keeps the program's meaning, its result has the type of what it replaces, and it is correct for every type the code may later be specialized to. A rewrite that depends on whether a `comparable` is an `Int` or a `String` fails the third test and waits until after [monomorphization](/docs/monomorphization).

Most of the work is done on one module at a time, so its result is cached with the module and costs nothing in the builds that follow. A few rewrites need to see another module's definitions, and they run once the program is linked.

Every expression in the phase's output carries two pieces of type information: its type in the type checker's terms, which may still contain variables such as `a` or `number`, and the solver variable the [front end](/docs/front-end) recorded for it. Any rewrite that builds a node has to supply both. Each rewrite reuses the type and variable of the node it replaces for the nodes it builds, and that discipline is what keeps the types right.

The erased path, which produces JavaScript, runs Elm's own untyped copy of the per-module work instead, unchanged, so that the JavaScript stays what Elm would write. The typed copy mirrors the same algorithms. We accept the cost of that, which is that a fix to one copy must be made by hand in the other, because JavaScript that matches Elm's is worth more to us than one shared implementation.

## Pattern matches become decision trees

Here is a `case` with overlapping patterns over a list of `Maybe Int`:

```elm
describe : List (Maybe Int) -> String
describe xs =
    case xs of
        [] ->
            "empty"

        (Just 0) :: _ ->
            "starts with zero"

        (Just n) :: [] ->
            "one: " ++ String.fromInt n

        Nothing :: rest ->
            "skip " ++ describe rest

        _ ->
            "other"
```

Tried in order, the patterns would test the head of the list several times. The decision tree tests each part of the value at most once: is the list empty; if not, is the head `Just`; if so, is its content `0`; if not, is the tail empty. Each answer leads straight to a branch or to the next test. Informally, the tree has three kinds of node: a leaf that holds the branch to run, a chain of tests that all have to pass, and a fan-out that picks one of several subtrees by the value at one position. A branch reachable by several paths becomes a shared jump target instead of being copied.

This is the top of the code eco produces for `describe` (built with inlining off and trimmed: some attributes removed, the innermost tests elided, and the number at the end of the symbol shortened to `…`):

```mlir
^bb0(%xs: !eco.value):
  %1 = "eco.get_tag"(%xs) : (!eco.value) -> i32
  %2 = "arith.constant"() {value = 65533 : i32} : () -> i32
  %3 = "arith.cmpi"(%1, %2) {predicate = 0 : i64} : (i32, i32) -> i1
  %34 = "eco.case"(%3) ({
        %4 = "eco.string_literal"() {value = "empty"} : () -> !eco.value
        "eco.yield"(%4) : (!eco.value) -> ()
  }, {
        %5 = "eco.project.list_head"(%xs) : (!eco.value) -> !eco.value
        %6 = "eco.get_tag"(%5) : (!eco.value) -> i32
        %7 = "arith.constant"() {value = 0 : i32} : () -> i32
        %8 = "arith.cmpi"(%6, %7) {predicate = 0 : i64} : (i32, i32) -> i1
        %33 = "eco.case"(%8) ({
              // head is Just: test its Int, then the tail ...
        }, {
              %29 = "eco.project.list_tail"(%xs) : (!eco.value) -> !eco.value
              %30 = "eco.string_literal"() {value = "skip "} : () -> !eco.value
              %31 = "eco.call"(%29) <{callee = @CCase_describe_$_…}> : (!eco.value) -> !eco.value
              ...
        }) {case_kind = "bool"} : (i1) -> !eco.value
        "eco.yield"(%33) : (!eco.value) -> ()
  }) {case_kind = "bool"} : (i1) -> !eco.value
```

The first test compares the list's tag with the tag of the empty list. The second reads the head and compares its tag with `Just`'s. There is no test for `Nothing`: once the head is known not to be `Just`, it must be `Nothing`, so the `Nothing :: rest` branch is the other side. Inside the `Just` branch the content is read as an unboxed `i64` and compared with `0` directly.

Each step into a value also records what kind of container it is looking inside, a list, a pair, a triple or a custom type, so that code generation can use a typed projection such as `eco.project.list_head` rather than a generic one. The pattern checks have already run, so every tree is complete and needs no fallback branch.

## Self-recursion becomes a loop

A function that calls itself as its final action is marked as a tail-call definition, so later phases compile it as a loop instead of a chain of calls that grows the stack:

```elm
sumTo : Int -> Int -> Int
sumTo acc n =
    if n <= 0 then
        acc

    else
        sumTo (acc + n) (n - 1)
```

The output is an `scf.while` loop (trimmed: attributes and constant definitions removed). The loop carries `acc`, `n`, a "done" flag and the result, and the recursive call has become a `yield` of the new `acc + n` and `n - 1`:

```mlir
^bb0(%acc: i64, %n: i64):
  %4, %5, %6, %7 = "scf.while"(%acc, %n, %2, %3) ({
      ^bb0(%8: i64, %9: i64, %10: i1, %11: i64):
        %12 = "arith.xori"(%10, %13) : (i1, i1) -> i1
        "scf.condition"(%12, %8, %9, %10, %11) : (i1, i64, i64, i1, i64) -> ()
  }, {
      ^bb0(%14: i64, %15: i64, %16: i1, %17: i64):
        %19 = "eco.int.le"(%15, %18) : (i64, i64) -> i1
        %26, %27, %28, %29 = "eco.case"(%19) ({
              "eco.yield"(%14, %15, %20, %14) : (i64, i64, i1, i64) -> ()
        }, {
              %21 = "eco.int.add"(%14, %15) : (i64, i64) -> i64
              %23 = "eco.int.sub"(%15, %22) : (i64, i64) -> i64
              "eco.yield"(%21, %23, %24, %25) : (i64, i64, i1, i64) -> ()
        }) {case_kind = "bool"} : (i1) -> (i64, i64, i1, i64)
        "scf.yield"(%26, %27, %28, %29) : (i64, i64, i1, i64) -> ()
  }) : (i64, i64, i1, i64) -> (i64, i64, i1, i64)
  "eco.return"(%7) : (i64) -> ()
```

Every value in the loop is unboxed, 64-bit integers and a 1-bit flag. Monomorphization fixed those types later; the decision to make a loop was taken here, per module.

## Operators become what they mean

The short-circuit operators become conditionals: `a && b` becomes `if a then b else False`, and `a || b` becomes `if a then True else b`. Treated as an ordinary call, `&&` would reach the strict `Basics.and`, which evaluates both operands and would break programs that rely on the right-hand side not running. Passing `(&&)` as a function value stays strict, as it is in Elm.

The pipes `a |> f` and `f <| a` become the application they denote. They exist only to save brackets, and if they reached monomorphization each use would create another copy of the same tiny function. When `f` is already a partial application, the piped argument is added to that call, giving the same direct call the source would have produced without the pipe. Unary minus becomes a call of `Basics.negate`.

Only the infix forms are rewritten. These rewrites happen here rather than during name resolution because the canonical program keeps each operator as written for error messages and documentation.

Ports, the typed channels between an Elm program and its host, are where the two paths differ most. In a JavaScript build this phase writes a JSON encoder or decoder for each port from its declared type. In a native build there is nothing to write, because the host exchanges Elm values of that type directly ([Ports and embedding](/docs/ports-and-embedding)).

## Merging function boundaries

A function that takes one argument, binds some local values and then returns another function makes every full call build an intermediate closure and then call it:

```elm
line : { slope : Int, offset : Int } -> Int -> Int
line cfg =
    let
        m =
            cfg.slope
    in
    \x -> m * x + cfg.offset
```

Local optimization merges such a boundary. The two functions become one function of both sets of parameters, with the binding moved inside. After the rest of the pipeline `line` takes two arguments and builds no closure (trimmed):

```mlir
^bb0(%cfg: !eco.value, %x: i64):
  %2 = "eco.project.record"(%cfg) {field_index = 1} : (!eco.value) -> i64
  %4 = "eco.int.mul"(%2, %x) : (i64, i64) -> i64
  %5 = "eco.project.record"(%cfg) {field_index = 0} : (!eco.value) -> i64
  %6 = "eco.int.add"(%4, %5) : (i64, i64) -> i64
  "eco.return"(%6) : (i64) -> ()
```

A second rule does the same for a `case` whose branches are all functions of the same arity and parameter types: the parameters move outside the `case`, renamed to one fresh shared set. That rule is all or nothing, because merging only some branches would leave the others needing wrappers of their own.

Merging has a condition. A binding that moves inside is evaluated on every call, so it may move only if it is cheap: a literal, a reference, a field access, a lambda, or a tuple, list or record of these. Reading `cfg.slope` twice costs nothing worth saving. In this function the binding does real work:

```elm
makeLookup : List Int -> Int -> Bool
makeLookup xs =
    let
        s =
            Set.fromList xs
    in
    \x -> Set.member x s
```

A program may apply `makeLookup` to a list once and call the result a thousand times. The source says that the set is built once, so this phase leaves the boundary where it is.

## Across the linked program

A few more rewrites need the body of another module's definition but still no concrete type. They run once the modules are linked, before specialization, because afterwards each function has one copy for every type it is used at, and a wrapper left in place has been copied along with it.

**Aliases are forwarded.** A definition whose body is only a reference, such as `fromChars = P.text`, is an alias. Each use of it becomes a use of its target, and later phases see the function that is really called.

**Functions get the parameters their types declare.** A state monad is the usual case:

```elm
type alias State a =
    Int -> ( Int, a )


two : State ( Int, Int )
two =
    andThen (\a -> andThen (\b -> pair a b) fresh) fresh
```

As written, `two` takes no parameters. `andThen` wants a function, a computation and a state, and here it gets only the first two, so whoever runs `two` calls a function value about which nothing is known. *Eta-expansion* adds the missing parameter, giving `two s = andThen (…) fresh s`: a full, direct call that later phases can inline. It has to happen while the alias `State` in the type still shows how many parameters were meant. Development mode skips it, since its only product is a faster program.

**Two function values get their types.** `Debug.toString` prints a value according to its type. Passed as a function value, as in `List.map Debug.toString`, it would receive a value whose type nobody recorded. A polymorphic kernel function passed as a value has a similar problem, because it expects boxed arguments where its Elm type may say `Int`. Both are wrapped in a lambda around a full call, and specialization then gives that call its types. Programs need these two rewrites to be correct, so they run in every mode.

Eta-expansion obeys the same rule as merging, that only cheap work may move under an added parameter, but it judges a call by the size of the function called and not by how long it runs. `Set.fromList` is one short line that hides a loop, and it passes. With `--optimize`, `makeLookup` above therefore does become a two-argument function, and `List.filter (makeLookup xs) ys` builds the set again for every element of `ys`. The answer is right and the program is slow. In development mode, which has no eta-expansion, the set is built once. This is a fault and not a trade-off we chose: a rewrite should never make a program do more work than its source describes.

The final grouping of each function's parameters is decided later, by [global optimization](/docs/global-optimization), once the whole program is specialized.

## Further reading

- [Monomorphization](/docs/monomorphization) — the next phase, which specializes the rewritten graph.
- [Global optimization](/docs/global-optimization) — where staging and call kinds are finally decided.
- [MLIR generation](/docs/mlir-generation) — how decision trees and loops become eco-dialect operations.
- The full design document: [Local optimization theory](https://github.com/eco-lang/eco-compiler/blob/master/design_docs/theory/compiler/local-optimization.md)
- Source: [`compiler/src/Compiler/LocalOpt`](https://github.com/eco-lang/eco-compiler/tree/master/compiler/src/Compiler/LocalOpt)
