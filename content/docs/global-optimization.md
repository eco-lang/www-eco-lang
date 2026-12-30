---
title: "Global optimization"
description: "How eco, once the whole program is specialized, decides how every call is made (a direct call, a fast closure call or the runtime's generic apply) and writes that decision onto the call for code generation to read."
section: "The compiler"
sectionOrder: 2
order: 6
---

After monomorphization every function has concrete types, but nothing yet says how each call should be made: as a direct jump to a known function, as a fast call into a known closure, or through the runtime's generic apply. Global optimization makes all of those decisions in one place and writes each one onto its call. Its rule is to prove or decline. A missed proof costs only speed, because the generic path is always correct. A wrong proof is a silent miscompile.

> **Background**
>
> - A [closure](/docs/glossary#closure) is a function value together with the values it captured. A [partial application](/docs/glossary#partial-application) is a closure that holds some of its arguments.
> - [Staging and arity](/docs/glossary#staging-and-arity): a stage is the group of parameters a closure takes in one application. `\x y -> x + y` has one stage of two; a function that returns a lambda has two stages.
> - A [lambda set](/docs/glossary#lambda-set) is the set of functions that can reach a given call site, as worked out by [lambda-set specialization](/docs/lambda-set-specialization).

## A small example

This program has the shapes global optimisation exists for: functions that return a lambda, a definition that is just another name, and a partial application used as a function.

```elm
adder a = \b -> a + b

scale k =
    let k2 = k * k in
    \x y -> k2 * x + y

twice f x = f (f x)

dup = twice

inc = adder 1

main =
    let
        s = scale 3
        r2 = s 4 5
        r3 = dup inc 10
        ...
```

Here is what reaches MLIR, compiled with the inliner turned down (`--inline-threshold=0`) so that each function stays visible (trimmed: most attributes removed, and the numbers in names shortened to `…`):

```mlir
  "func.func"() ({
      ^bb0(%k: i64):
        %1 = "eco.int.mul"(%k, %k) : (i64, i64) -> i64
        %3 = "eco.papCreate"(%1) {arity = 3, function = @Stage_scale_$_…_lambda_…$cap, num_captured = 1, ...} : (i64) -> !eco.value
        "eco.return"(%3) : (!eco.value) -> ()
  }) {function_type = (i64) -> (!eco.value), sym_name = "Stage_scale_$_…"}
  "func.func"() ({
      ^bb0(%k2: i64, %x: i64, %y: i64):
        %3 = "eco.int.mul"(%k2, %x) : (i64, i64) -> i64
        %4 = "eco.int.add"(%3, %y) : (i64, i64) -> i64
        "eco.return"(%4) : (i64) -> ()
  }) {function_type = (i64, i64, i64) -> (i64), sym_name = "Stage_scale_$_…_lambda_…$cap"}
  "func.func"() ({
      ^bb0(%_eta0: i64):
        %1 = "arith.constant"() {value = 1 : i64} : () -> i64
        %2 = "eco.call"(%1, %_eta0) <{callee = @Stage_adder_$_…}> : (i64, i64) -> i64
        "eco.return"(%2) : (i64) -> ()
  }) {function_type = (i64) -> (i64), sym_name = "Stage_inc_$_…"}
  "func.func"() ({
      ^bb0(%f: !eco.value, %x: i64):
        %2 = "eco.call"(%x) <{callee = @Stage_inc_$_…}> : (i64) -> i64
        %3 = "eco.call"(%2) <{callee = @Stage_inc_$_…}> : (i64) -> i64
        "eco.return"(%3) : (i64) -> ()
  }) {function_type = (!eco.value, i64) -> (i64), sym_name = "Stage_twice_$_…"}
```

The work is shared between this phase and its neighbours.

- `scale` keeps the two stages it was written with. Calling it computes `k * k` once and returns a closure that holds the result, and the closure's code is a function of three raw integers, the captured one first. `s = scale 3` then pays for one multiplication however often `s` is called. Global optimisation gave the closure its type, one stage of two parameters, and that is what lets code generation write its body with typed parameters.
- `inc` was written with no parameters. [Local optimization](/docs/local-optimization) gave it the one its type declares (`%_eta0`), so it is an ordinary one-argument function that calls `adder` directly.
- `dup` does not appear. It was only another name for `twice`, and every use of it was pointed at `twice` itself, again before specialization.
- Inside `twice`, the two calls of `f` are direct calls of `inc`. The lambda set for `f` held only `inc`. The parameter `%f` is still passed but nothing reads it.

## Prove the call, or leave it generic

Elm functions are curried. A function of type `Int -> Int -> Int` can be applied to both arguments at once or to one at a time. Monomorphization writes every function type in curried form and says nothing about stages; global optimisation chooses them.

The fallback is always available. A closure's header says how many arguments it still needs and how to call it, so the runtime can apply any closure to any number of arguments ([Closures and calls](/docs/closures-and-calls) shows how). The fast paths are another matter. They load captured values from fixed positions and jump to fixed code with no check at run time. Every pass in this phase therefore declines by default and acts only on a narrow license it can check.

Staging is decided here and nowhere else, and in our view this is the only safe place to decide it. When the specializer and the code generator each work out call shapes for themselves, they can disagree, and the code generator ends up guessing arities from context. With one deciding phase, monomorphization can ignore staging altogether, and [MLIR generation](/docs/mlir-generation) only reads the record it is given.

A decision may also read only facts about single functions: how big this one is, how many arguments that one takes. It never takes the first of several candidates, and never the only candidate the program happens to contain. Either would let an edit in one module change the code of another that never mentions it, and [incremental builds](/docs/incremental-builds) would have to redo both.

## The steps, in order

![The steps of global optimization, in order](/images/docs/global-optimization-steps.svg)

Everything here runs on the specialized program. Two related rewrites come earlier, before monomorphization, and belong to [Local optimization](/docs/local-optimization): they put a visible function at more call sites, because a lambda set can name one function only where the code does. The first step in the diagram, choosing how each type is stored, has a page of its own ([Constructor representation](/docs/constructor-representation)).

- **Inline and simplify.** Small non-recursive specializations are inlined on their concrete types, repeatedly, until the bodies stop changing or a fixed limit is reached. Kernel calls are priced from a hand-audited table of what each kernel does. Functions that call one of their own parameters get a larger budget, since inlining them is what brings a callback and its call together.
- **Fold known constructors.** Inlining a small function that builds a value often leaves a `case` on a value built just above it. Where the constructor is plain to see, the `case` becomes the one branch it would take, and the value is dropped if nothing else uses it.
- **Prune** drops the specializations that inlining left unreachable. It is a separate step because whether a function is dead is a property of the whole program, and a callee's body must survive until the inliner has finished.
- **Wrap callables.** Every function-valued top-level definition that is not already a closure becomes one, so the next step has a parameter list to work from.
- **Regroup closure types.** Every closure gets the type `[its parameters] -> [the rest] -> result`. A closure's own parameter count is the one fact about staging that holds everywhere, so it is the only fact this step writes.
- **Stamp single-callee calls.** Where a call's lambda set names one function, this step marks the call for a fast closure call, or turns it into a direct call of the one matching specialization.
- **Annotate every call** with a record of its call kind and the grouping of its arguments, which code generation reads.

Two small clean-ups follow, which only move or merge code. A hash of the same value computed twice in one function is computed once, so a dictionary lookup followed by an insert hashes its key once. And a list, record or other structure built only from literals is built once for the whole program instead of at every call of the function that mentions it.

## A loop made for its callback

One of the inliner's rewrites deserves an example. `repeatApply` is a loop that calls its argument:

```elm
repeatApply : (Int -> Int) -> Int -> Int -> Int
repeatApply f n acc =
    if n <= 0 then
        acc

    else
        repeatApply f (n - 1) (f acc)


one = repeatApply (\x -> x + step) 5 1
```

A tail-recursive function cannot be inlined in the ordinary way, because its calls to itself must stay inside it to become a loop. So where the caller passes a lambda literal, eco copies the whole loop into the caller and points the recursive calls at the copy. The lambda is then known inside the loop, and it is inlined in turn. This is right only for a loop that passes its function argument on unchanged. eco does not check that, which is a fault: a loop that passes itself a different function keeps calling the first one, and gives a wrong result. This is the middle of the loop that results (trimmed):

```mlir
%38 = "eco.int.sub"(%30, %37) : (i64, i64) -> i64
%40 = "eco.int.add"(%31, %mono_inline_4) : (i64, i64) -> i64
```

The first line is `n - 1`. The second is the call `f acc`: an addition of `step`, which arrives as the raw integer `%mono_inline_4`. There is no closure for the lambda and no call.

## Naming the code to jump to

Every lambda carries an identity number that the lambda-set analysis keys on. A pass that copies code, as the inliner does, must give the copy fresh numbers: two different bodies under one number would be a silent miscompile. A validation pass that can be switched on looks for numbers that are missing or duplicated.

Copying raises a second question. When several specializations end up holding a copy of one lambda, which copy should a fast call jump to? Picking whichever comes first would make the choice depend on the rest of the program. eco settles it before the inliner runs, from the lambda and its declared type alone: the lambda's *home* is the one specialization whose source must contain it, or one made for the lambda alone. If neither can be found, the call stays generic.

## The four call kinds

Each call leaves global optimisation with one of four kinds. They appear in the MLIR as the `_call_kind` attribute on a closure application:

| Call kind | Meaning | Where it shows up |
|---|---|---|
| `direct_known_segmentation` | the callee's stages are known, so arguments are applied knowing how many each stage takes | `pick (step > 3)`, where `pick` is a known function of two arguments given one |
| `singleton_fast` | the call's lambda set names one function, so code generation calls that function's code directly | `f acc` in the loop of `repeatApply`, when it is passed `pick (step > 3)` |
| `segmentation_unknown` | the callee is known only from its type; the runtime splits the arguments by the closure header | `g acc` in `List.foldl (\g acc -> g acc) 1 [ \x -> x + 1, \x -> x * 2, negate ]`, where three different functions arrive |
| `generic_apply` | nothing is known; the runtime does all of it | the same `f acc` in `repeatApply` with lambda-set specialization turned off |

Calls to kernels and to top-level functions with all their arguments are plain `eco.call`s and need no kind at all. These are the first two rows, from a program that contains both ([Lambda-set specialization](/docs/lambda-set-specialization) shows its source; trimmed):

```mlir
%11 = "eco.papExtend"(%7, %10) {_call_kind = "direct_known_segmentation", remaining_arity = 2, ...} : (!eco.value, !eco.value) -> !eco.value
%27 = "eco.papExtend"(%17, %19) {_call_kind = "singleton_fast", _fast_evaluator = @Lss_pick_$_1069202883118030, _pap_prefix = 1, remaining_arity = 1, ...} : (!eco.value, i64) -> i64
```

Fast paths are not granted freely. `s 4 5` in the first example is an ordinary-looking call, but `s` is the result of calling another function, so its type is all the phase will vouch for, and the call is marked `segmentation_unknown`.

The order of the tests is the policy. A known segmentation needs every test to pass: the callee must come from something the phase can see (a top-level function, a closure bound by `let` or captured, or a tail-recursive definition); it must not be a function-typed parameter of an enclosing loop; and it must not trace back to a partial application whose return type was polymorphic. An arity read only from the type never claims a known segmentation. A `case` or `if` that produces closures yields known stages only when every branch agrees; eco does not re-stage branches to make them agree, and leaves such joins to the runtime.

## Two rules every pass shares

Every pass that needs to know what a C++ kernel does reads the same table: whether it allocates, whether it can fail, which arguments are functions, whether two calls can be merged. The table is a whitelist. A kernel with no row licenses nothing.

`Debug` output is observable, and a native program built with `Debug` calls keeps them. Therefore no pass may delete, merge or reorder an expression that can reach a `Debug` kernel, directly or through the functions it calls. A whole-program analysis works out which specializations can.

> **Designs we didn't use.** A staging solver could group closures into classes, vote on one staging per class and wrap the closures that disagree. We built one, and on every program we measured it inserted no wrappers and the output without it was byte for byte the same, so eco does without it.

## Further reading

- [Lambda-set specialization](/docs/lambda-set-specialization) — how the sets that license direct and fast calls are computed.
- [Constructor representation](/docs/constructor-representation) — how each type is stored, decided just before this phase.
- [Monomorphization](/docs/monomorphization) — the step that hands this phase a fully specialized program.
- [MLIR generation](/docs/mlir-generation) — the consumer of the call records written here.
- [Closures and calls](/docs/closures-and-calls) — the generic apply that every declined proof falls back on.
- [Optimisations](/docs/optimisations) — every optimisation in one place.
- The full design document: [Global optimization theory](https://github.com/eco-lang/eco-compiler/blob/master/design_docs/theory/compiler/global-optimization.md)
- Source: [`compiler/src/Compiler/MonoOpt`](https://github.com/eco-lang/eco-compiler/tree/master/compiler/src/Compiler/MonoOpt)
