---
title: "Lowering passes"
description: "eco lowers its eco dialect to LLVM through about twenty small MLIR passes, each placed at the first point where the fact it needs can be decided and nothing later can make it false."
section: "The backend"
sectionOrder: 3
order: 3
---

Between the eco dialect and LLVM sit about twenty small passes, in a fixed order. The order is the design. Each fact the backend needs becomes decidable at a different moment, so each pass sits at the first point where its inputs are complete and where nothing later can make its answer false. Every pass then writes its answer down, as an attribute or a flag, so no later stage has to work it out again.

> **Background**
>
> - [Lowering](/docs/glossary#lowering) — rewriting operations into simpler ones closer to the machine; a *pass* is one such rewrite over the whole module.
> - [Dialect](/docs/glossary#dialect) — a family of MLIR operations; eco lowers from its own [eco dialect](/docs/eco-dialect) to MLIR's standard ones and then to LLVM's.
> - [Safepoint](/docs/glossary#safepoint) — a call at which the collector may run; LLVM later turns each into a [statepoint](/docs/glossary#statepoint-and-stack-map).

## A first lowering

The smallest example is a constant. In the eco dialect, `True` is an operation that produces a boxed value. One of the lowering's test fixtures checks what it becomes:

```mlir
func.func @get_true() -> !eco.value {
  // True constant should lower to word 5
  %true = eco.constant True : !eco.value
  // CHECK: llvm.mlir.constant(5 : i64)
  return %true : !eco.value
}
```

This is what the passes print for it (trimmed: the function's attributes are removed):

```mlir
llvm.func @get_true() -> !llvm.ptr<1> {
  %0 = llvm.mlir.constant(5 : i64) : i64
  %1 = llvm.inttoptr %0 : i64 to !llvm.ptr<1>
  llvm.return %1 : !llvm.ptr<1>
}
```

`True` is the 64-bit word 5, and `Empty`, the constant that stands for `[]`, comes out of the same fixture as the word 6. The boxed type `!eco.value` has become a pointer in address space 1, which is how LLVM knows that the collector owns it. Both numbers come from the runtime's value encoding, described in [Value representation](/docs/value-representation): low bits that mark the word as a constant rather than a heap pointer.

Arithmetic shows why the lowering must carry Elm's meaning, not the machine's. In Elm, integer division is total: `x // 0` is 0. In LLVM, dividing by zero is undefined behaviour, and on x86 it crashes the process. Dividing the smallest integer by −1 is undefined too, because the true result does not fit. The lowering of `eco.int.div` keeps both divisors away from the machine instruction (from the backend):

```cpp
Value lhs = adaptor.getLhs();
Value rhs = adaptor.getRhs();

// A divisor in {-1, 0} (tested with one unsigned compare, rhs + 1 <=u 1) divides by 1 instead, and the
// result is then rhs * lhs, which is the wrapping negation or 0.
auto one = arith::ConstantIntOp::create(rewriter, loc, 1, /*width=*/64);
auto rhsPlus1 = arith::AddIOp::create(rewriter, loc, rhs, one);
auto isSpecial = arith::CmpIOp::create(rewriter, loc, arith::CmpIPredicate::ule,
                                                 rhsPlus1, one);
auto safeRhs = arith::SelectOp::create(rewriter, loc, isSpecial, one, rhs);

auto divResult = arith::DivSIOp::create(rewriter, loc, lhs, safeRhs);
auto specialResult = arith::MulIOp::create(rewriter, loc, rhs, lhs);
auto result = arith::SelectOp::create(rewriter, loc, isSpecial, specialResult,
                                               divResult);
```

One unsigned comparison catches both special divisors: adding 1 maps −1 to 0 and 0 to 1, and every other value lands above 1. For those two cases the code divides by 1 and selects `rhs * lhs` instead, which is 0 for a zero divisor and the wrapping negation for −1. There is no branch, and the hardware never sees a bad divisor.

## The order, and its three fences

One component builds the pass list, and every native tool uses it, at every optimisation level. In outline, with validation-only checks in brackets:

```text
eco to eco:          reference-counting guard; [closure-capture check]
                     closure simplification; comparison-to-case rewrite
                     string-step simplification; declaration check
structured control:  case to scf.if / scf.switch
                     list builders and callback operations to loops
                     fold slot: projection folder (on), CSE (off)
to LLVM:             copy "cannot collect" onto kernel calls
                     GC preparation               <- fence: no merging or motion after this
                     [purity audit]
                     spans to LLVM; eco to LLVM; list cursors
                     [stale-pointer check]
                     scf to branches to LLVM      <- fence: last work on one module alone
whole program:       reachability; capacity-hoist plan
                     gc-free propagation          <- fence: last body rewrite
```

Three fences shape everything else. Garbage-collection preparation ends the window in which eco operations may be merged or moved. The step to plain branches ends the work that can be done on one part of the program without seeing the rest. Gc-free propagation ends the window in which function bodies may be rewritten. Every other pass is placed relative to those points.

## Simplify while the pattern is still visible

The first layer works on eco operations only. Its passes either check something the compiler promised or simplify something that is still one or two operations.

Closure simplification is the clearest case. When a closure holding some of a function's arguments is created and immediately given the rest, the pair becomes a direct call. It belongs here because a saturated closure is a two-operation pattern in the eco dialect. After conversion to LLVM the same thing is spread across runtime calls and memory layouts, and is hard to recognise.

A comparison whose only use is a case on its `LT`, `EQ` or `GT` result becomes nested Boolean tests, which removes both the call and the `Order` value. It runs after closure simplification, so comparisons made through closures are already direct, and before the declaration check, because it may add a declaration for the comparison kernel. A `String.uncons` whose result is only taken apart gets the same treatment, so its `Maybe` and its pair are never built.

The layer ends with a check that every called function is declared. It never invents a missing declaration from a call site: that would hide a code generation bug behind a guessed signature.

## Structured control flow, templates and the fold slot

The second layer turns Elm's control flow into MLIR's structured control flow, whose if, switch and while operations hold their branches as nested regions that yield values. That form fits Elm, where a case is an expression: each eco case alternative ends by yielding a value and maps directly onto a value-producing if or switch. Tail recursion needs no work here, because the compiler has already written it as a `while`.

With the loops still visible as loops, two passes work on them. One rewrites a loop that builds a list a cell at a time so that it builds the list in blocks. The other replaces each operation that takes a callback, such as a map over an array or a fold over a string, by its loop, and calls the callback directly when the compiler has proved which function it is. We expand these here and not in the runtime because a C++ loop that calls back through a closure can neither call the function directly nor let LLVM inline it. [Span fusion](/docs/span-fusion) describes the result.

The fold slot follows. A field projection or tag read from an object built earlier in the same function folds to the stored operand or the constant tag. The folder also looks through joins: when every branch of an `if` builds a constructor that is only taken apart afterwards, the branches hand on the tag and fields and the object is never built. MLIR's common subexpression elimination has its place in this slot too, and is off, because it is unsound for Elm. Two constructions that each hold a NaN are separate objects, and the equality kernel answers True when both sides are the same object, as Elm's own JavaScript does; merging them would turn a False comparison into True. Object identity is observable in Elm through NaN, so deduplicating an allocation does not preserve meaning.

The slot must sit before garbage-collection preparation, because preparation strips the purity marker that merging relies on.

## Preparing for the collector

The third layer begins by copying the "cannot collect" fact from each kernel declaration onto every direct call to that kernel. It runs here because by now every pass that can add a kernel call has run. The fact goes on the call itself because the code that reads it works on one function at a time and cannot safely look at its neighbours.

Garbage-collection preparation does not decide what the collector sees, although its name suggests it does. LLVM works out the roots later, from which heap pointers are live at each call, as [The backend](/docs/backend) explains. Preparation has two jobs:

1. It groups adjacent allocations, so one request to the nursery can serve several objects. A run where every member could use the inline bump fast path is split back into single allocations, because a single inline allocation costs no call at all; in practice only mixed runs, such as those containing a string, stay grouped.
2. It strips the purity marker from calls. From then on MLIR treats every call as having unknown effects, which ends all merging and motion.

## Raw pointers must not cross a collection

Operations on spans, the runs of bytes, characters or elements inside one heap object, are lowered first, mostly to plain loads and stores. A cursor into a string is then a raw pointer into the middle of an object, and the collector updates only pointers it knows about. If the string moves, the cursor is stale.

Before converting a function, the pass therefore finds every cursor that is live across a possible collection and computes it again from its object afterwards. Every fused loop and byte codec gets its safety from this one analysis. That is why the callback loops above expand into span operations and not into pointer arithmetic of their own.

## One conversion pass, built for threads

The conversion from eco to LLVM's dialect does the bulk of the work. It is one pass with internal stages, so it can convert function bodies in parallel without locks:

1. Type descriptions become globals, and allocation groups become their fast, slow and merge blocks.
2. Every function signature and module-level global is lowered.
3. Everything a body might need at module level is created in advance: runtime declarations, string globals, closure wrappers and layouts. Then the symbol cache is frozen.
4. Function bodies are converted in parallel chunks that only read shared state.
5. A closing step attaches the collector strategy to each function, guards top-level values that are computed on first use, builds the global initializer and strips unused declarations.

Step 3 is what makes step 4 safe: a body that needed to create a declaration would be writing to the module from many threads at once.

Structured control flow is lowered to plain branches only after this, so the values a loop carries are already LLVM types when branches create block arguments for them. One pass does that work, per function, in parallel chunks, in place of MLIR's three upstream conversions. Those repeat their setup for every function and lower branches serially.

## Whole-program facts, last

Three planning passes run on the final LLVM-dialect module, so they see every call the pipeline has created:

1. **Reachability** runs for executables only. It removes every function nothing can call, so translation never sees them, and makes the rest internal. It is safe because an executable exposes only its entry point.
2. **The capacity plan** decides where a callee's nursery capacity check can move into its caller, and stamps the decision on each function.
3. **Gc-free propagation** stamps every function that provably cannot reach a collection, so LLVM puts no statepoints on calls to it.

Reachability goes first so the planners see only live code. Gc-free propagation reads the capacity plan, so it follows it, and it must be the last pass to change a function body: a later rewrite could add a collecting call to a function already stamped as safe, and no check on a single partition would notice.

These passes run in MLIR rather than LLVM because an MLIR context can be shared between threads and an LLVM context cannot. The stamps travel with each partition, and the backend checks them again before relying on them: a missing or stale stamp stops the build instead of producing a wrong stack map.

## One fragment at a time

The compiler can hand over a program as [fragments](/docs/glossary#fragment), each holding code from one source module. Everything before the whole-program group can then run on one fragment alone, and the result can be kept, so that an edit lowers again only what it touched. [`eco run`](/docs/eco-run) works this way; `eco make` lowers the program whole.

It is sound only because of a rule about what a pass may look at. What a fragment lowers to may depend on the fragment itself and on a small stated interface: the types of the outside functions it names, and a few facts such as which outside constants are pure. A pass that peeked at another module without that fact being in the interface would be right the first time and silently wrong from the cache. [Incremental builds](/docs/incremental-builds) covers the caches themselves.

## Same output, in parallel

The lowered program is tens of thousands of tiny functions, and where a pass boundary is not set by a fact, it is usually set by keeping that work parallel. Stages hand out functions in chunks, not one at a time, because MLIR's per-element parallel loop takes a lock for every element.

Every parallel stage must produce output byte-identical to the serial path. The native bootstrap reaches its [fixed point](/docs/glossary#fixed-point) by comparing the bytes of successive compilers, so a stage whose output depends on thread scheduling breaks the bootstrap even when its code is correct.

## Checks that never repair

Several passes check and never fix: the reference-counting guard, the declaration check, the closure-capture check, the purity audit after preparation and the stale-pointer check on boxed stores. Each failure points to a bug in the compiler, and a pass that repaired its input would hide that bug. Most of the checks are compiled only into validation builds, and release builds also skip the verifier between passes, so keeping validation in passes of its own makes removing it free.

> **Designs we didn't use.** The last lowering of each function could be one rewrite that turns structured loops, branches and arithmetic into LLVM's dialect together. We rejected it because our fused version corrupted memory even on a single thread, and a separate lowering to branches is simpler to get right.

## Further reading

- [The eco dialect](/docs/eco-dialect) — the operations these passes consume, and what the verifier has already checked.
- [Span fusion](/docs/span-fusion) — the loops that the template passes write.
- [The backend](/docs/backend) — what LLVM does with the result: statepoints, partitions, the link.
- [Closures and calls](/docs/closures-and-calls) — how closure operations lower and the wrappers created in advance.
- [The garbage collector](/docs/garbage-collector) — the nursery that allocation groups and capacity checks serve.
- The full design document: [Lowering passes theory](https://github.com/eco-lang/eco-compiler/blob/master/design_docs/theory/backend/lowering-passes.md)
- Source: [`runtime/src/codegen/Passes`](https://github.com/eco-lang/eco-compiler/tree/master/runtime/src/codegen/Passes)
