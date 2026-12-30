---
title: "Lambda-set specialization"
description: "How eco works out which functions can reach each call site, by attaching a set of functions to every function type during monomorphization, so that most calls through function values become direct calls."
section: "The compiler"
sectionOrder: 2
order: 5
---

In a higher-order language most calls go through a function value: `List.map f xs` calls whatever `f` happens to be. A call through an unknown closure has to read the closure at run time to find out what code to run and how many arguments it still wants. If the compiler can work out *which* functions can arrive at that call, and there is only one, it can call that function directly. Lambda-set specialization is how eco works that out.

> **Background**
> - [Closure](/docs/glossary#closure): a function value together with the values it has captured.
> - [Lambda set](/docs/glossary#lambda-set): the set of functions that can reach one place that holds a function.
> - [Monomorphization](/docs/monomorphization): the pass that copies each function per concrete type; this analysis runs inside it.

## A set on every arrow

Two Elm values of type `Int -> Int` can come from different lambdas. The type checker does not tell them apart, but code generation needs to. During monomorphization, every function arrow in a type carries one more thing: the set of functions that can be there. When the unifier merges two types, it also joins their sets, so a function value's identity flows wherever its type flows, with no separate dataflow analysis.

The sets also become part of each specialization's key. A higher-order function gets one copy for each known function its callers pass, and inside each copy the calls through its function parameter know their target.

## One function, or any

Every consumer of the analysis asks one question: is this set a single known function? If it is, the call can go straight to that function. If two or more functions can arrive, eco records only "any function", and the call is made the generic way.

Throwing the larger sets away sounds wasteful, but they would buy very little. eco does not turn a function type into a sum over its members, as full defunctionalization in MLton or Roc does, so knowing that a call reaches one of three functions gives it nothing to jump to. Keeping them would also have a price. The set is part of a specialization's key and name, so a function that is passed either of two others would depend on both, and an edit in one module could change the code generated for another that never mentions it. That would spoil the reuse that [incremental builds](/docs/incremental-builds) depend on.

The analysis is therefore judged on the single functions it finds, and on never claiming one falsely. A set that is missing a member looks smaller than it is, and a false single member becomes a direct call to the wrong code.

## A direct call through a function parameter

```elm
adder a =
    \b -> a + b


twice : (a -> a) -> a -> a
twice f x =
    f (f x)


dup = twice

inc = adder 1

r3 = dup inc 10
```

`dup` is an alias, so the call is `twice inc 10`. The only function that ever reaches `twice`'s parameter `f` is `inc`, so its lambda set is `{inc}` and the specialization of `twice` knows it. With inlining turned down (`--inline-threshold=0`) so that the copy stays visible, this is that specialization (trimmed):

```mlir
^bb0(%f: !eco.value, %x: i64):
  %2 = "eco.call"(%x) <{callee = @Stage_inc_$_4136409375296750}> : (i64) -> i64
  %3 = "eco.call"(%2) <{callee = @Stage_inc_$_4136409375296750}> : (i64) -> i64
  "eco.return"(%3) : (i64) -> ()
```

Both calls of `f` are plain calls to `inc`'s code. The closure in `%f` is still passed, but nothing reads it: the set, not the value, says what code to run.

## On and off

The analysis has one switch. It is on in builds made with `--optimize` and off in development builds, where compile time matters more than the speed of calls. Passing `--mono-lss=off` next to `--optimize` shows what it buys. In this program `pick` returns one of two lambdas, and `repeatApply` calls the result in a loop ([Global optimization](/docs/global-optimization) shows its source; `step` is an `Int`):

```elm
pick : Bool -> (Int -> Int)
pick flag =
    if flag then
        \x -> x + 1

    else
        \x -> x * 2


two = repeatApply (pick (step > 3)) 3 1
```

Earlier passes give `pick` the second parameter its type declares, so it is one function of two arguments, and the value passed to `repeatApply` is `pick` applied to its first argument. That partial application is the only function that reaches `repeatApply`'s parameter, so the set has one member. Here is the call inside `repeatApply`'s loop with the analysis on (trimmed):

```mlir
%27 = "eco.papExtend"(%17, %19) {_call_kind = "singleton_fast",
        _fast_evaluator = @Lss_pick_$_1069202883118030, _pap_prefix = 1, remaining_arity = 1}
        : (!eco.value, i64) -> i64
```

and with it off:

```mlir
%27 = "eco.papExtend"(%17, %19) {_call_kind = "generic_apply", ...} : (!eco.value, i64) -> i64
```

`singleton_fast` means the call jumps straight to `pick`'s code, passing it the one captured argument (the flag) from the partial application plus the new one. `generic_apply` means the runtime has to inspect the closure first: what function it holds, how many arguments it has, and how many it still needs.

Some calls stay generic, and should. In

```elm
fs = [ \x -> x + 1, \x -> x * 2, negate ]

three = List.foldl (\g acc -> g acc) 1 fs
```

three different functions can reach `g`, so its set is "any function", and the call is made the generic way whether the analysis is on or off (trimmed):

```mlir
%54 = "eco.papExtend"(%50, %42) {_call_kind = "segmentation_unknown", ...} : (!eco.value, i64) -> i64
```

## What it is worth

Most sets that hold anything known hold exactly one function. In the compiler's own source, a large and heavily higher-order Elm program, that is true of more than nine in ten of them, which is why an analysis that keeps nothing larger is still worth running.

The first gain is the call itself: no header to read, no argument count to check. The larger one is often what follows. A direct call has a body the optimiser can see, so it can be inlined, and a loop over a list can be compiled with its callback in place ([Span fusion](/docs/span-fusion) describes those loops).

The analysis is not free. It makes more copies of higher-order functions and it takes compile time. We have no current figure that separates its effect on run time from everything else the optimised build does, so we claim none.

## Demand-driven, where the paper is staged

The design comes from Brandon and others, "Better Defunctionalization through Lambda Set Specialization" (PLDI 2023). eco takes the paper's central idea, a set of functions on every arrow, solved by unification and used to specialize, but not its order of work.

The paper works in two passes. First it infers sets over the whole program, bottom-up in dependency order, and whatever a definition cannot know about its callers becomes a set *parameter* of that definition. Then a second pass runs top-down from the entry point and makes one copy of each definition for each set of concrete arguments its callers pass, filling the parameters in.

eco does both inside monomorphization's work loop. When a call to a top-level function is translated, eco looks up a summary of that function, computed once: which functions its result can be, and how the sets on its arrows relate to one another. That is the bottom-up half. It then reads back the callee's type with the sets the call's arguments carry and files that as a new demand. That is the top-down half: a different set gives a different key, and so a different copy. Because the work starts from `main`, code that nothing reaches is never analysed at all.

We chose this order for three reasons. Elm is polymorphic and the paper's language is not, so an arrow inside a polymorphic type has no concrete set until a specialization fixes the type; specializing by type and by set is one decision. Monomorphization already has everything the analysis needs, a store per specialization, a unifier, a work list and a registry of keys. And not holding an annotated copy of the whole program matters when the compiler compiles itself on a JavaScript heap.

The cost is that a summary is a fixed fact. A definition cannot hand an unknown to its callers to fill in, as the paper's parameters do. Where it cannot know, the set is recorded as "any function" or as unknown. Much of the lost precision comes back another way: the function's body is solved again in each specialization, with the concrete sets its caller passed already in place.

Demands also arrive one at a time, so when a function is translated for one caller, nobody knows what later callers will pass. The key settles this. A later caller either passes the same functions, and shares the existing copy, or passes different ones, and gets its own. Nothing already translated has to be revisited.

Working this way can feed itself: a specialization creates lambdas, a lambda in a key creates another specialization, and so on. To end the loop, a recursive specialization that builds a lambda already named in its own key reuses that identity instead of making a new one, and the identity of a lambda describes the functions it captured only one level deep.

## The same lambda is not always the same code

What counts as one function? One lambda in the source can be several pieces of code in the program. In

```elm
map f xs =
    foldr (\x acc -> f x :: acc) [] xs
```

the inner lambda calls whichever `f` it captured. The copy of `map` made for `double` and the copy made for `String.length` contain different inner lambdas, although the source has one. If both went by one name, a direct call could run one copy's code for the other.

So a lambda is identified by where it stands in the source, by the type of the specialization around it, and by the functions it captured. Captured numbers and strings play no part: they are data the code reads, and they do not change which code runs. With this identity, `foldr` too gets a copy for each of the two lambdas, and its calls become direct as well.

## Unknown is not empty

A slot that nothing wrote and a slot that holds no functions look alike, and confusing them is the worst mistake this analysis can make. When a slot is read back at the end of a specialization, one nobody wrote is reported as *unknown*, never as empty. An empty set would claim that the arrow is dead.

Unknown is not enough on its own, though. Join an unwritten slot with one that holds a single known function, and the result is that single function, which reads as a complete answer. So whoever creates a function value must write its name on the slot, and where it cannot name it, must write *any function* (written ⊤), which survives every join. An unnecessary ⊤ costs a direct call. A missing one is a miscompile.

Reading is guarded the same way. The set on a parameter of the function being specialized can be trusted, because the caller had finished with its arguments before it asked for this copy. The set on a parameter of a *local* function cannot, because a call further down the body may still pass something else. eco treats it as ⊤, and a call through it stays generic.

## Kernels are opaque unless licensed

The analysis cannot see into the C++ [kernels](/docs/kernels), so every arrow that crosses a kernel boundary becomes ⊤ by default. That is always safe and costs only precision. A kernel can instead carry a license in an audited table saying how function values pass through it; most licensed kernels pass functions only along the type variables their Elm type shares, so the set that comes out is the set that went in. About 200 kernels are licensed at the time of writing.

A wrong license is worse than none, because it produces a populated set that is missing members. Each row of the table records its audit evidence, the audited C++ files are pinned by hash, and the build of the compiler fails when a pinned file changes without the table being reviewed.

> **Designs we didn't use.** Exporting unknowns as quantified set parameters is the paper's own answer, for instance as inclusion constraints instantiated for each caller. A form of it that we built gave byte-identical output on every program we measured, so eco does not carry the extra machinery.

## Further reading

- [Monomorphization](/docs/monomorphization) — the work loop and the store this analysis lives in.
- [Global optimization](/docs/global-optimization) — where single-member sets become direct and fast calls.
- [Closures and calls](/docs/closures-and-calls) — what the generic path costs at run time.
- The full design document: [Lambda-set specialization theory](https://github.com/eco-lang/eco-compiler/blob/master/design_docs/theory/compiler/lambda-set-specialization.md)
- Source: [`compiler/src/Compiler/Monomorphize/Solver`](https://github.com/eco-lang/eco-compiler/tree/master/compiler/src/Compiler/Monomorphize/Solver)
