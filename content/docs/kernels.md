---
title: "Kernels"
description: "How eco replaces the JavaScript behind Elm's built-in functions with C++ kernels, so that unmodified Elm packages run natively, and the rules those kernels follow on the eco heap."
section: "The runtime"
sectionOrder: 4
order: 9
---

Elm's built-in functions, from `modBy` to `Json.Decode.decodeString`, are written in JavaScript inside the published `elm/*` packages. A native compiler cannot run JavaScript, so eco has a C++ version of each, written to behave the same. The Elm side of every package stays exactly as published: the same `Json/Decode.elm` compiles to JavaScript and to native code without a line changed. This article shows what a rewritten kernel looks like, which calls the compiler removes altogether, and the rules that keep the rest safe on eco's heap.

> **Background**
>
> - [Kernel](/docs/glossary#kernel): a function with no Elm body, implemented by the platform. Elm source refers to one as `Elm.Kernel.<Home>.<name>`.
> - [ABI](/docs/glossary#abi): the calling convention, meaning how arguments and results are passed between compiled code and the C++.
> - [Boxed and unboxed](/docs/glossary#boxed-and-unboxed): whether a value is a pointer to a heap object or a raw machine number.
> - [eco thread](/docs/glossary#eco-thread): the one thread that runs Elm code and owns the heap.

## One kernel, two languages

Here is elm/core 1.0.5's `modBy`, from its JavaScript kernel:

```javascript
var _Basics_modBy = F2(function(modulus, x)
{
	var answer = x % modulus;
	return modulus === 0
		? __Debug_crash(11)
		:
	((answer > 0 && modulus < 0) || (answer < 0 && modulus > 0))
		? answer + modulus
		: answer;
});
```

And here is eco's version, from the C++ core kernels (one comment trimmed):

```cpp
long long modBy(long long modulus, long long x) {
    // -1 is a special case because `x % -1` is undefined for the smallest Int.
    if (modulus == 0 || modulus == -1) {
        return 0;
    }
    long long answer = x % modulus;
    if ((answer > 0 && modulus < 0) || (answer < 0 && modulus > 0)) {
        return answer + modulus;
    }
    return answer;
}
```

The core is the same line for line: take the remainder, and if its sign disagrees with the modulus, add the modulus. The first test is different, for two reasons. In JavaScript every number is a double, and `x % -1` is always zero. In C++, `x % -1` on 64-bit integers is undefined behaviour when `x` is the smallest integer, because the matching division overflows; on x86 it traps. Any number modulo −1 is zero, so the guard returns that answer without doing the division. Most of the porting work looks like this: the JavaScript defines the meaning, and the C++ has to reach the same answers without tripping over native arithmetic.

A zero modulus is one of the few places where we chose a different answer. Compiled to JavaScript, `modBy 0 7` stops the program with an exception. Compiled to native code it gives 0, which is what `7 // 0` gives in Elm everywhere.

## How an Elm call reaches the C++

The link from Elm to C++ is a name and nothing else. elm/core's `Basics.modBy` is an ordinary Elm function whose body is `Elm.Kernel.Basics.modBy`. The compiler turns each kernel reference into a call to a C function named `<prefix>_Kernel_<home>_<name>`, so this call becomes `Elm_Kernel_Basics_modBy`. A module counts as a kernel module only when its name starts with `Elm.Kernel.` or `Eco.Kernel.` and its package is authored by `elm` or `elm-explorations`, as in stock Elm, or by `eco`.

Each package still ships its JavaScript kernel files. The native path ignores their bodies but reads their headers, which list the Elm modules each kernel imports, so the files must exist and parse. On the JavaScript target the same files, with a few functions replaced, are the implementation. One set of Elm sources therefore serves both targets.

Most C++ kernel modules are a pair of files: plain C++ logic (the `modBy` above) and a thin file of C-linkage exports that convert arguments, call the logic and convert the result. One header declares every exported symbol. Each module builds as its own static library, and the linker takes in only the object files a program references.

## Calls that disappear

Many kernels are never called at all. This function reaches `Elm.Kernel.Basics.modBy` through elm/core's wrapper:

```elm
wrap : Int -> Int -> Int
wrap size index =
    modBy size (index + 1)
```

With the compiler's inliner turned off, so that `wrap` stays a function of its own, it compiles to this (`eco make --text-mlir`, trimmed):

```mlir
^bb0(%size: i64, %index: i64):
  %2 = "arith.constant"() {value = 1 : i64} : () -> i64
  %3 = "eco.int.add"(%index, %2) : (i64, i64) -> i64
  %4 = "eco.int.modby"(%size, %3) : (i64, i64) -> i64
  "eco.return"(%4) : (i64) -> ()
```

The kernel call has become `eco.int.modby`, an operation of the [eco dialect](/docs/eco-dialect), which turns into a handful of machine instructions. The C++ above stays in the library for `modBy` used as a value, and the two have to give the same answers. We replace a kernel this way when the types at the call site settle what it means and its body is small: arithmetic, comparison, list cons, append, string length and slicing, conversions such as `String.toInt`, and others. A call to C++ is opaque to the optimisers, while an operation can be folded with the code around it.

Functions that loop over a container get a stronger version of the same treatment. The array and string folds are kernels, and `List.map` is ordinary Elm in elm/core, but each becomes a single *template* operation that names the function to apply (its name is shortened here):

```mlir
%5 = "eco.list.map"(%f, %xs, %4) <{callee = @HWrap_shout_…}>
       : (!eco.value, !eco.value, !eco.value) -> !eco.value
```

The back end expands the template into a loop that calls that function directly, which no precompiled C++ loop can do. [Span fusion](/docs/span-fusion) describes these loops. What remains as real calls is the larger work: parsing JSON, matching regular expressions, joining strings, and everything that does input or output.

## The compiler owns the call

A kernel call joins two type systems that cannot see each other: Elm's type checker stops at the kernel reference, and C++'s starts at the function definition. Nothing checks the join unless one side owns it, and eco gives it to the compiler. For each kernel a program uses, the compiler writes one declaration into the emitted MLIR with explicit argument and result types, and every call must match it. The lowering to LLVM reads that declaration and infers nothing from the calls. A second derivation in the back end could drift from the first with no error at either end.

Int, Float and Char always cross as raw machine values; everything else, Bool included, crosses as a pointer to a heap value. That creates a problem for kernels that Elm declares generic over `number` or `comparable`. C++ cannot be generic over unboxed values, and boxing every number passed to a kernel would cost an allocation per call. Where a generic kernel is used at a number type, the C++ provides a typed sibling, and the compiler picks it from the types at the call site after [monomorphization](/docs/monomorphization):

```cpp
int64_t Elm_Kernel_Basics_add_Int  (int64_t a, int64_t b);
double  Elm_Kernel_Basics_add_Float(double  a, double  b);
```

Addition, list cons, comparison, array push and others all have siblings. A version without a suffix exists too, but a compiled program never reaches it with a number. No compiled program puts a number in a heap object of its own, and the runtime aborts if a kernel tries. We prefer the abort because a forgotten sibling would otherwise pass unnoticed as slow code.

## Facts in place of a body

To the optimisers a kernel that is still called has no body to look inside, and there is no link-time optimisation across the boundary. The compiler keeps tables of facts about each kernel instead: what effect a call has, what it allocates, whether it calls back into Elm, and whether two identical calls may be merged. A kernel with no row is treated as conservatively as possible. Every pass asks the same tables, so a judgement about a kernel is made once and every pass agrees.

One table is not optional. The compiler changes how some types are stored: a wrapper around one field disappears, and a `Just` can be its content ([Constructor representation](/docs/constructor-representation)). C++ that takes such a value apart by constructor would read garbage, with no error. So every kernel must declare which types it looks inside, those types keep the form the C++ expects, and a kernel with no declaration stops the build.

Another table gives selected kernels real types, so the type checker constrains their uses. Each type is a claim about what the C++ does, which can differ from the JavaScript. In JavaScript, `List.fromArray` turns an array into a list. In C++ its one use receives the list that the string-split kernel already returns, so it returns its argument unchanged, and its row says `List a -> List a`. A further set of claims tells [Lambda-set specialization](/docs/lambda-set-specialization) which Elm functions a kernel may call, which lets the compiler turn later calls into direct calls. These are claims about C++ that Elm cannot check, so each row cites the C++ that supports it, and a manifest pins those files by hash. When a cited file changes, the build fails until someone audits the claim again.

## What a kernel may do with the heap

Kernels read and build eco heap values directly through the runtime's helpers. They keep no private model of Elm values and never store a C++ object inside a heap object. The collector would free the heap object without knowing about the C++ memory behind it. JSON shows the choice most clearly: a parsed JSON value is a real value on the heap, and eco's own parser writes straight into that form, because building a library's document first and copying it out costs more than the parsing. Regular expressions are the one deliberate exception. A compiled regex lives in a C++ side table and the Elm value holds only an integer index into it. Compiling the same pattern again reuses its entry, but no entry is ever freed, so a program that keeps building new patterns uses more and more memory.

A kernel never looks inside a string or a list either. The runtime stores strings and lists in several forms ([Runtime data structures](/docs/data-structures)), and kernels reach them only through the runtime's operations. The kernel decides what `String.split` means; the runtime decides how the pieces are stored.

The collector is precise and moves young objects, and it cannot see C++ local variables. A kernel that holds heap pointers across an allocation, or across a call back into Elm, first registers them as roots, and reads them back from their rooted slots after every call, because each call may have moved them. A kernel that collects many pointers registers its whole buffer with one record, so rooting costs the same however long the list. A kernel that receives an Elm function calls it through the runtime, because only the closure's header says how the function takes its arguments ([Closures and calls](/docs/closures-and-calls)).

A kernel never lets Elm code observe a mutation. The collector depends on published values never changing.

## Tasks describe work; the scheduler performs it

A kernel that returns a `Task` does no input or output when it is called. It allocates a task binding, a heap object holding a callback, and the scheduler runs that callback when the task runs ([Scheduler and services](/docs/scheduler-and-services) follows `Process.sleep` through it). Doing the work at call time would break what a `Task` means. Two tasks built together would run before the program chose to run either, a read of the clock would return the time when the task was built, and a blocking call would stall the one thread that runs all Elm code.

## Matching JavaScript, and where it doesn't

A *code unit* is one 16-bit piece of UTF-16; a *code point* is a whole Unicode character, which may take two units. As in Elm, a string is indexed by unit and a Char is one code point. `String.length "a😀"` is therefore 3, while folding over the same string visits two characters. The kernels join and split the pairs, so a program gets the same characters and positions on every target.

Case conversion departs from JavaScript on purpose: `String.toUpper "ß"` is still `"ß"`, not `"SS"`. [Runtime data structures](/docs/data-structures) gives the reason.

Functions that need a browser fail loudly. A program that merely refers to one still builds. A task that can report an error does so: looking up an element with `Browser.Dom` gives `NotFound`. Most of the others, such as the navigation functions and those of elm/file, print that they are not supported natively and end the program. A plausible result would make a program that cannot work look as if it does.

## Five libraries

The kernels are divided into five libraries by whose promise each one keeps. The first two stand apart because someone else wrote their contract.

| Library | Symbols | Serves |
|---|---|---|
| Elm's kernels | `Elm_Kernel_…` | The published `elm/*` packages: core, json, bytes, parser, regex, time, url, http, random, virtual-dom, and what file and browser can do without a browser |
| elm-explorations | `Elm_Kernel_…` | The published linear-algebra, webgl, test, markdown and benchmark packages |
| `eco/system` | `Eco_Kernel_…` | eco programs: files, processes, streams, sockets, TLS, an HTTP server, WebSockets, the terminal |
| `eco/kernel` | `Eco_Kernel_…` | The compiler alone: shared variables, control of the collector, the call into the native back end |
| `eco/experimental` | `Eco_Kernel_…` | Values that carry their type, automatic JSON, tensors; no promises yet |

The elm-explorations packages show how far a browser package goes without a browser. Markdown is parsed in C++ into an elm/html tree, which a server can send as text. WebGL meshes and scenes can be built, so a test can use them, but the drawing function gives an empty canvas. The test package is what [eco test](/docs/eco-test) runs on.

The three eco libraries invent their own APIs; [System libraries](/docs/system-libraries) describes them. Every kernel also exists in Java, for [the JVM backend](/docs/jvm-backend), where the C++ version serves as the specification: a Java kernel has to produce the same output, byte for byte.

> **Designs we didn't use.** Forking the `elm/*` packages for native code would mean eco-specific packages for every program and two copies of each package drifting apart. We leave the packages unchanged and rewrite only their kernels.

## Further reading

- [System libraries](/docs/system-libraries) — eco's own IO libraries, built on the same kernel mechanism.
- [Span fusion](/docs/span-fusion) — the loops that replace calls to string, list and array functions.
- [Scheduler and services](/docs/scheduler-and-services) — what happens when the scheduler runs a kernel's task binding.
- [Value representation](/docs/value-representation) — which values cross the boundary boxed and which unboxed.
- [Closures and calls](/docs/closures-and-calls) — how a kernel's call reaches an Elm function.
- The full design documents: [Kernels theory](https://github.com/eco-lang/eco-compiler/blob/master/design_docs/theory/kernels/kernels.md) and [Elm kernel theory](https://github.com/eco-lang/eco-compiler/blob/master/design_docs/theory/kernels/elm-kernel.md)
- Source: [`elm-kernel`](https://github.com/eco-lang/eco-compiler/tree/master/elm-kernel)
