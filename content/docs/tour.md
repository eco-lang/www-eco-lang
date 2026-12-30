---
title: "A tour through the compiler"
description: "One small Elm program followed through every stage of eco, from source and type checking through monomorphization, MLIR and lowering to a running native executable, with the real compiler output at each step."
section: "Introduction"
sectionOrder: 1
order: 4
---

This page follows one 49-line Elm program through every stage of eco, from source text to a native executable, and shows what the compiler actually produces at each step. In our view, watching one program go through a compiler explains it faster than any description of the stages. By the end, an `Int` list has its numbers stored directly in the list cells, a function passed as an argument is called directly, and most of the program's arithmetic has been done before it runs.

> **Background**
> - [MLIR](/docs/glossary#mlir): a framework for writing compiler intermediate languages, each called a [dialect](/docs/glossary#dialect).
> - [Monomorphization](/docs/glossary#monomorphization): making one copy of a generic function for each type it is used at.
> - [Lambda set](/docs/glossary#lambda-set): the set of functions that can reach a particular call through a function value.
> - [Lowering](/docs/glossary#lowering): rewriting operations of a high-level dialect into simpler ones, ending in LLVM's.

![The stages of eco, from Elm source to native code](/images/docs/overview-pipeline.svg)

## Following along

Every listing of compiler output below comes from eco 0.3.0. To reproduce those up to section 6, put the program in `src/Main.elm` of an Elm project and run:

```text
eco make src/Main.elm --optimize --text-mlir --output=main.mlir
```

The `.mlir` ending asks for the compiler's output just before the backend, and `--text-mlir` makes it readable text instead of bytecode. `--optimize` matters here: without it eco builds in development mode, which leaves out optimisations that only make the program faster. Setting `ECO_INLINE_THRESHOLD=0` in the environment stops the inliner absorbing most small functions, which helps when you want to see them survive.

The later listings show the inside of the backend. They were printed by `ecoc`, a developer tool that is built with the compiler and is not part of the release bundles.

Listings marked "trimmed" leave out attributes that repeat what is already visible, such as the operand types. The compiler ends each name with a long number, which we shorten to `…` in most places. A nightly bundle may print short counters instead, such as `Main_add_$_1`, and name the lambda `Main_lambda_0`. The code is otherwise the same.

## 1. The program

The program has a custom type and a function that matches on it:

```elm
type Shape
    = Circle Float
    | Rect Float Float
    | Square Float


area : Shape -> Float
area shape =
    case shape of
        Circle r ->
            3.14 * r * r

        Rect w h ->
            w * h

        Square s ->
            s * s
```

It also has a tail-recursive loop, a higher-order function, a function over `number`, and a `main` that uses all of them:

```elm
sumTo : Int -> Int -> Int
sumTo acc n =
    if n <= 0 then
        acc

    else
        sumTo (acc + n) (n - 1)


twice : (a -> a) -> a -> a
twice f x =
    f (f x)


add : number -> number -> number
add a b =
    a + b


main =
    text
        (String.fromInt (sumTo 0 (twice (add 1) 10))
            ++ String.fromFloat (area (Rect 2 3))
            ++ String.join "," (List.map String.fromInt (List.map (\x -> x * 2) [ 1, 2, 3 ]))
        )
```

Three things in it are hard for a native compiler. `twice` and `add` do not say what types they work on. `area` receives a value whose shape is only known at run time. `twice` calls a function it was handed, which in general could be any function at all.

## 2. The front end: keeping the types

eco's front end is Elm's own, by way of Guida, a port of the Elm compiler to Elm. It parses the module, resolves every name to the module that defines it, and runs Elm's type checker, so a type error in this program would read exactly as it does under `elm make`.

Stock Elm's type checker answers one question, whether the program is well typed, and throws away its working. eco keeps the answers, because the stages that follow need the type of every expression, and it keeps them by number. While resolving names, the front end gives every expression and pattern a number, and after solving it fills a table indexed by that number:

```elm
type alias ExprInfo =
    { id : Int
    , node : Expr_
    }

type alias ExprTypes =
    Array (Maybe (Can.Type Name))
```

The expression `w * h` inside `area` has a number, and its entry in the table says `Float`. The expression `a + b` inside `add` has the type `number`. That is as far as the front end can go, because `add` is generic, and nothing can be decided about `number` until the whole program has been seen. Literals such as `1` keep the type `number` for the same reason.

More in [The front end](/docs/front-end).

## 3. Local optimization: the case becomes a decision tree

Next, each module is optimised on its own, with rewrites that need neither the rest of the program nor concrete types. The most visible is pattern matching. A `case` becomes a decision tree in which each part of the value is tested at most once. The shape of that tree, from the compiler's typed optimised form, is:

```elm
type Decider a
    = Leaf a
    | Chain (NE.Nonempty ( DT.Path, DT.Test )) (Decider a) (Decider a)
    | FanOut DT.Path (NE.Nonempty ( DT.FanTest, Decider a )) (Decider a)
```

A `Leaf` is a branch body. A `Chain` runs a list of tests and goes one way or the other. A `FanOut` looks at one place in the value (the path) and picks among several tests. For `area`, the tree is a single `FanOut` at the root, `shape`, with the tests "is it a `Circle`?" and "is it a `Rect`?", each leading to a `Leaf`. `Square` becomes the fallback rather than a third test. The match is known to be complete, so a value that is neither of the others must be a `Square`, and nothing needs to check.

The same stage turns `sumTo`, which calls itself in tail position, into a tail-call definition that will become a loop. It also rewrites `&&`, `||` and the pipe operators into conditionals and plain calls. Every rewritten node keeps the type the front end recorded, because the next stage needs it.

Once the modules are linked, but before any type is made concrete, a second round of rewrites looks across definitions. It forwards aliases and gives functions the parameters their types declare. This program has nothing for it to do.

More in [Local optimization](/docs/local-optimization).

## 4. Monomorphization: one copy per type

Native code has to know how big a value is and which machine instructions operate on it. An `Int` is 64 bits in a register, a `Float` is a 64-bit floating-point register, and a `String` is a pointer to the heap. A generic function such as `add` cannot be compiled once for all of them, so the compiler links all the modules, starts from `main`, and makes one copy of each function for each combination of types it is used at. Each copy is called a specialization.

In this program `add` is only ever used on `Int`, so there is one copy, and its `number` has become `Int`. These are the program's own specializations, with their machine-level signatures:

```text
Main_main_$_2230898989194759                            () -> !eco.value
Main_add_$_1565185718848747                             (i64, i64) -> i64
Main_sumTo_$_3679888733533839                           (i64, i64) -> i64
Main_Rect_$_3199005440571138                            (f64, f64) -> !eco.value
Main_area_$_1491399877761649                            (!eco.value) -> f64
Main_main_$_2230898989194759_lambda_2699232189824261    (i64) -> i64
```

`i64` and `f64` are unboxed machine integers and floats, and `!eco.value` is a single word, here a pointer to a heap object. `Main_Rect` is the `Rect` constructor used as a function. The last entry is `\x -> x * 2`, named after the function it appears in and known to take and return `Int`.

The number at the end of a name is a hash of what the specialization is: which definition, at which types, with which known functions passed to it. [Incremental builds](/docs/incremental-builds) explains why it is not a counter.

From elm/core come `String_fromInt`, `String_join` and two copies of `List.map`: `List_map_$_2636252369230536` doubles a list of integers and `List_map_$_3021663526054273` turns one into a list of strings. They are the same Elm code compiled twice, because the element types differ and so do the callbacks.

`twice` is missing from the list. The inliner gives a function that calls one of its own parameters a larger budget, because inlining it lets the function argument be called directly. `twice` was therefore copied into `main` and its specialization removed.

With the types concrete, eco also chooses how each one is stored. Many constructors need no object of their own: a `Just` around a string, for example, is stored as the string. `Shape` gains nothing from this. Its fields are Floats, which use all 64 bits of a word and leave no room to say which constructor they belong to, so each shape is an ordinary heap object. [Constructor representation](/docs/constructor-representation) has the types that do better.

More in [Monomorphization](/docs/monomorphization).

## 5. Global optimization: deciding how every call is made

With the whole program specialized, eco decides, once for each call, how it will be made. Calling a known function with all its arguments is an ordinary call. A call through a function value is harder: the callee might need more arguments than it is given, or fewer, and in general the runtime has to look at the closure to find out. Global optimization records the answer on each call as a call kind, so code generation never has to work it out again.

After inlining, `twice (add 1) 10` has become `f (f 10)` with `f = add 1`. Here is what the compiler made of it (trimmed):

```mlir
%4 = "eco.papCreate"() {arity = 2, function = @Main_add_$_…, num_captured = 0} : () -> !eco.value
%5 = "arith.constant"() {value = 1 : i64} : () -> i64
%2 = "eco.papExtend"(%4, %5) {_call_kind = "direct_known_segmentation", remaining_arity = 2} : (!eco.value, i64) -> !eco.value
%3 = "arith.constant"() {value = 10 : i64} : () -> i64
%8 = "eco.papExtend"(%2, %3) {_call_kind = "singleton_fast", _fast_evaluator = @Main_add_$_…, remaining_arity = 1} : (!eco.value, i64) -> i64
%9 = "eco.papExtend"(%2, %8) {_call_kind = "singleton_fast", _fast_evaluator = @Main_add_$_…, remaining_arity = 1} : (!eco.value, i64) -> i64
%10 = "eco.call"(%1, %9) <{callee = @Main_sumTo_$_…}> : (i64, i64) -> i64
```

`papCreate` and `papExtend` build and apply partial applications. The first `papExtend` gives `add` one of its two arguments, and because the compiler knows `add`'s arity, the result is recorded as a partial application still waiting for one argument. The next two are the calls `f 10` and `f (f 10)`. Lambda-set analysis has proved that the only function that can arrive at them is `add 1`, so they are marked `singleton_fast`, with `Main_add` as the function to call. They pass `i64` in and get `i64` back, without going through the runtime's generic apply routine, which would have to inspect the closure. The call to `sumTo` is a plain `eco.call`.

The same analysis serves `List.map`. This is the whole body of the copy that doubles integers (trimmed):

```mlir
^bb0(%f: !eco.value, %xs: !eco.value):
  %4 = "eco.list.map"(%f, %xs) <{callee = @Main_main_$_…_lambda_…, in_kinds = array<i64: 1>, result_kind = 1}> : (!eco.value, !eco.value) -> !eco.value
  "eco.return"(%4) : (!eco.value) -> ()
```

In elm/core, `List.map` is a fold written in Elm. The compiler recognises it by name and puts one list operation in place of its body. `callee` names the only callback that can arrive, `\x -> x * 2`, and the two kinds say that the elements are raw `Int`s on the way in and on the way out. The backend writes the loop later, with a direct call inside it. [Span fusion](/docs/span-fusion) covers these loops.

More in [Global optimization](/docs/global-optimization) and [Lambda-set specialization](/docs/lambda-set-specialization).

## 6. MLIR generation: writing down the decisions

By this stage everything is decided, and code generation only writes the decisions down in eco's own MLIR dialect, the contract between the Elm half of the compiler and the C++ half. The smallest function shows the format (trimmed):

```mlir
^bb0(%a: i64, %b: i64):
  %2 = "eco.int.add"(%a, %b) : (i64, i64) -> i64
  "eco.return"(%2) : (i64) -> ()
}) {function_type = (i64, i64) -> (i64), sym_name = "Main_add_$_…"}
```

Every value is in SSA form: assigned once, with its type written out. `add` is two 64-bit integers in, one out, with no heap anywhere. Here is `area` (trimmed):

```mlir
^bb0(%shape: !eco.value):
  %14 = "eco.case"(%shape) ({
        %2 = "eco.project.custom"(%shape) {field_index = 0} : (!eco.value) -> f64
        %3 = "arith.constant"() {value = 3.14 : f64} : () -> f64
        %4 = "eco.float.mul"(%3, %2) : (f64, f64) -> f64
        %5 = "eco.float.mul"(%4, %2) : (f64, f64) -> f64
        "eco.yield"(%5) : (f64) -> ()
  }, {
        %7 = "eco.project.custom"(%shape) {field_index = 0} : (!eco.value) -> f64
        %9 = "eco.project.custom"(%shape) {field_index = 1} : (!eco.value) -> f64
        %10 = "eco.float.mul"(%7, %9) : (f64, f64) -> f64
        "eco.yield"(%10) : (f64) -> ()
  }, {
        %12 = "eco.project.custom"(%shape) {field_index = 0} : (!eco.value) -> f64
        %13 = "eco.float.mul"(%12, %12) : (f64, f64) -> f64
        "eco.yield"(%13) : (f64) -> ()
  }) {case_kind = "ctor", tags = array<i64: 0, 1, 2>} : (!eco.value) -> f64
  "eco.return"(%14) : (f64) -> ()
```

The decision tree has become one `eco.case` with a region per constructor, chosen by the constructor number stored in the object. The fallback `Square` is the region for tag 2. Each region reads the fields it needs with `eco.project.custom`, and the fields come out as `f64`: a `Rect`'s two Floats are stored unboxed inside the object, not as pointers to separate boxes.

`main` builds the list `[ 1, 2, 3 ]` from the tail up, starting from the empty list, `eco.constant` kind 2, which is a constant word rather than a heap object:

```mlir
%20 = "eco.constant"() {kind = 2 : i32} : () -> !eco.value
%21 = "arith.constant"() {value = 3 : i64} : () -> i64
%22 = "eco.construct.list"(%21, %20) {head_kind = 1, head_unboxed = true} : (i64, !eco.value) -> !eco.value
```

`head_unboxed = true` means the 3 is stored directly in the list cell. A compiler that did not know the element type would have to mark the number as a number, or put it in a box of its own and store a pointer to that.

Some calls to the standard library have disappeared into operations. `String.fromInt` and `String.fromFloat` are single operations in `main`, `eco.string.from_int` and `eco.string.from_float`. Each `++` has become a test and two ways to join the strings (trimmed, from the second of the two):

```mlir
%0 = "scf.if"(%77) ({
      %79, %80 = "eco.span.alloc"(%78) {eco.small_u8} : (i32) -> (!eco.value, !eco.span.cursor<string, u8>)
      %81 = "eco.span.cursor"(%11) {published} : (!eco.value) -> !eco.span.cursor<string, u8>
      %82, %83 = "eco.span.copy"(%79, %80, %11, %81, %66) : …
      %84 = "eco.span.cursor"(%30) {published} : (!eco.value) -> !eco.span.cursor<string, u8>
      %85, %86 = "eco.span.copy"(%79, %82, %30, %84, %67) : …
      "eco.span.finish"(%79, %85) : (!eco.value, !eco.span.cursor<string, u8>) -> ()
      "scf.yield"(%79) : (!eco.value) -> ()
}, {
      %87 = "eco.string.append"(%11, %30) : (!eco.value, !eco.value) -> !eco.value
      "scf.yield"(%87) : (!eco.value) -> ()
}) : (i1) -> !eco.value
```

The condition `%77` holds when both strings are stored as ASCII and the result has at most 31 characters. Then the new string is allocated and filled on the spot. Anything longer or less plain goes to the runtime's append.

`sumTo`, meanwhile, has become an `scf.while` loop that carries `acc` and `n` from one iteration to the next as `i64` values and never calls itself.

More in [MLIR generation](/docs/mlir-generation), [The eco dialect](/docs/eco-dialect) and [Bytes fusion](/docs/bytes-fusion), which uses the same `eco.span` operations.

## 7. Lowering: from eco operations to memory

The backend, in C++, checks the module against the dialect's rules and then runs about twenty lowering passes, each rewriting eco operations into simpler ones until only LLVM's dialect is left. The first few work on eco operations while they are still easy to recognise. A partial application that is built and then completed in the same place, for example, becomes a direct call. After those passes, the seven operations of section 5 are three calls, with their constants moved to the top of the function (trimmed):

```mlir
%0 = "eco.call"(%c1_i64, %c10_i64) <{callee = @Main_add_$_…}> : (i64, i64) -> i64
%1 = "eco.call"(%c1_i64, %0) <{callee = @Main_add_$_…}> : (i64, i64) -> i64
%2 = "eco.call"(%c0_i64, %1) <{callee = @Main_sumTo_$_…}> : (i64, i64) -> i64
```

No closure is left. `twice (add 1) 10` has become two calls of a function on integers.

The passes that follow replace each operation with what it means in memory. This is the list cell from section 6, `3 :: []`, in LLVM's dialect:

```mlir
%46 = llvm.mlir.constant(24 : i64) : i64
%47 = llvm.call @__eco_alloc_inline(%46) : (i64) -> !llvm.ptr<1>
%48 = llvm.mlir.constant(103079216134 : i64) : i64
llvm.store %48, %47 <alignment = 8> : i64, !llvm.ptr<1>
%49 = llvm.mlir.constant(8 : i64) : i64
%50 = llvm.getelementptr %47[%49] : (!llvm.ptr<1>, i64) -> !llvm.ptr<1>, i8
llvm.store %3, %50 : i64, !llvm.ptr<1>
%51 = llvm.mlir.constant(16 : i64) : i64
%52 = llvm.getelementptr %47[%51] : (!llvm.ptr<1>, i64) -> !llvm.ptr<1>, i8
%53 = llvm.call @__eco_hptr_to_slot(%45) : (!llvm.ptr<1>) -> i64
llvm.store %53, %52 {eco.boxed_slot} : i64, !llvm.ptr<1>
```

A cell is 24 bytes, and there are three stores: a header word at 0, the head at 8 and the tail at 16. The header is a constant worked out at compile time, `103079216134`, or `0x1800000406`. It says "24 bytes, a Cons, with an Int head". The head `%3` is the raw integer 3, and the tail `%45` is the word for the empty list. `ptr<1>` is a pointer into the garbage-collected heap, which LLVM is told to treat differently from any other pointer.

![A Cons cell for 5 :: rest: header word, unboxed head, tail pointer](/images/docs/cons-cell-layout.svg)

More in [Lowering passes](/docs/lowering-passes).

## 8. LLVM, linking and running

`__eco_alloc_inline` is not a real function. It is a marker that stays opaque through the MLIR passes and the translation to LLVM, and is expanded only once the code is in LLVM's own form. The three cells of `[ 1, 2, 3 ]` are allocated one after another, so they share one check for 72 bytes. From the optimised LLVM code for `main`:

```llvm
%eco.bump.state = tail call ptr @eco_bump_state()
%eco.ens.top = load ptr addrspace(1), ptr %eco.bump.state, align 8
%eco.ens.endp = getelementptr i8, ptr %eco.bump.state, i64 8
%eco.ens.end = load ptr addrspace(1), ptr %eco.ens.endp, align 8
%eco.ens.need = getelementptr i8, ptr addrspace(1) %eco.ens.top, i64 72
%eco.ens.miss = icmp ugt ptr addrspace(1) %eco.ens.need, %eco.ens.end
br i1 %eco.ens.miss, label %25, label %31, !prof !21
```

Allocating is a pointer bump and one compare. The end of the allocation area is set in advance to the point where the next minor collection should start, so the same compare means both "the nursery is full" and "time to collect". Only the rarely taken branch, `%25`, can run the garbage collector. That branch is where LLVM's statepoint machinery records which values on the stack are heap pointers, so that the collector can find and move them.

Then LLVM's optimiser sees what is left, and very little of the arithmetic survives. `sumTo` comes out with no loop in it:

```llvm
define i64 @"Main_sumTo_$_3679888733533839"(i64 %0, i64 %1) local_unnamed_addr #0 gc "eco-gc" {
  %smin = tail call i64 @llvm.smin.i64(i64 %1, i64 0)
  %3 = sub i64 %1, %smin
  %4 = mul i64 %1, %3
  %5 = add i64 %0, %4
  %6 = xor i64 %smin, -1
  %7 = add i64 %1, %6
  %8 = zext i64 %7 to i65
  %9 = zext i64 %3 to i65
  %10 = mul i65 %8, %9
  %11 = lshr i65 %10, 1
  %12 = trunc nuw i65 %11 to i64
  %13 = sub i64 %5, %12
  ret i64 %13
}
```

LLVM has found the closed formula for the sum of the first *n* integers, the one Gauss is said to have found at school. It could do so because the function reached it as a plain loop over two integers, with nothing boxed and no calls. The arguments in `main` are constants, so even the formula is evaluated during the compile. The first thing `main` does is call the runtime's integer-to-string function with the number 78. `area (Rect 2 3)` has likewise become the constant 6, although the `Rect` is still allocated, and nothing ever looks at it. The executable contains no `add`, `sumTo` or `area` at all.

A large program is split into partitions at this point, and LLVM compiles each on its own thread. One this small is compiled whole. The result is linked with the prebuilt runtime and kernel libraries:

```text
eco make src/Main.elm --optimize --output=main
```

On Linux this produces a statically linked x86-64 executable of about 10 MB that needs nothing installed to run. Nearly all of that is the runtime and the libraries. Running it prints nothing, because `main` here is an `Html` value and there is no browser to show it in. Wrapping the string in `Debug.log "main"` before it reaches `text`, and building without `--optimize`, which refuses `Debug`, shows that the native program computed what the JavaScript one would:

```text
main: "7862,4,6"
```

That is 78 from `sumTo 0 12`, 6 from `area (Rect 2 3)`, and the doubled list joined with commas. `eco run src/Main.elm` prints the same line without writing an executable: on Linux it compiles each function when the program first calls it ([Running without building](/docs/eco-run)). A program meant for the terminal would use `eco/system`, which gives Elm files, processes, sockets and standard output.

More in [The backend](/docs/backend), [The runtime](/docs/runtime) and [System libraries](/docs/system-libraries).

## Further reading

- [eco at a glance](/docs/theory) — the ideas behind the stages on this page.
- [Optimisations](/docs/optimisations) — every optimisation at every stage.
- [Value representation](/docs/value-representation) — how values like the list cell above are laid out.
- [Closures and calls](/docs/closures-and-calls) — what happens to the calls that cannot be made direct.
- The full design document: [The compiler theory](https://github.com/eco-lang/eco-compiler/blob/master/design_docs/theory/compiler/compiler.md)
- Source: [`compiler`](https://github.com/eco-lang/eco-compiler/tree/master/compiler)
