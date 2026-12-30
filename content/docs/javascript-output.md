---
title: "JavaScript output"
description: "Why eco keeps the stock Elm compiler's JavaScript and HTML generator, fed from the untyped program, alongside its native backend, and the few places where its output differs."
section: "The compiler"
sectionOrder: 2
order: 11
---

eco writes JavaScript as well as native code, with the same generator stock Elm uses, for two reasons. The compiler is itself an Elm program, so before any native binary of it exists it has to run as JavaScript. Elm's JavaScript output is also the established behaviour of Elm programs, and so the reference the native path is checked against.

> **Background**
> - [Kernel](/docs/glossary#kernel): a built-in function with no Elm body, implemented in the host language.
> - [Fixed point](/docs/glossary#fixed-point): a compiler that rebuilds itself and gets identical output.

## Choosing JavaScript

The output file name picks the back end, once for the whole build. A name ending in `.js` or `.html` selects this generator, and any other name selects an output on the typed path ([The build driver](/docs/build-driver)). With no output name, the build writes `index.html` for a project with one entry point and `elm.js` for several, as `elm make` does.

For a JavaScript build the `--debug`, `--optimize` and `--sourcemaps` options mean what they mean in Elm, and `--debug` and `--optimize` cannot be combined. Development mode writes readable code. Debug mode adds the type information the Elm debugger needs. Production mode gives the most frequent record fields the shortest names, turns the values of a plain enumeration into integers and drops wrappers around a single field. The settings that tune native code have no effect here.

## Same driver, different program

The JavaScript and MLIR generators are two back ends of one [build driver](/docs/build-driver). They share project loading, caching and error reporting, but not the program they read. A JavaScript build takes the erased path: the front end, then Elm's own optimiser, which drops types, then this generator. The typed, specialized program that feeds MLIR never reaches it, and a JavaScript build writes none of the typed artifacts. The generator's interface takes the erased graph in its type, so a JavaScript back end cannot be handed typed data by accident.

The generator walks the program from its entry points and writes every reachable definition once, dependencies first, inside a single JavaScript function. Decision trees become chains of `if` and `switch`, tail calls become loops, and the file opens with the helpers that make curried calls of two to nine arguments cheap, followed by the kernel JavaScript of the libraries the program uses. All of that is the stock design, left alone so that eco's output can stand in for Elm's.

Here is the `area` function from [the tour](/docs/tour), built with `eco make src/Main.elm --output=main.js`:

```javascript
var $author$project$Main$area = function (shape) {
	switch (shape.$) {
		case 'Circle':
			var r = shape.a;
			return (3.14 * r) * r;
		case 'Rect':
			var w = shape.a;
			var h = shape.b;
			return w * h;
		default:
			var s = shape.a;
			return s * s;
	}
};
```

This is character for character what stock Elm writes. The constructor is a string tag on a JavaScript object and every number is a JavaScript double. Compare the native version in the tour, where the same `case` reads an integer tag from a heap header and multiplies raw `f64` values. The two outputs share nothing below the decision tree.

## Where the output differs

Compile that program with both compilers and compare the two files. Everything Elm writes is there, in the same order and with the same text. eco's file has one block more, between the kernel code and the program.

That block holds *kernel overrides*: small pieces of JavaScript that give one of Elm's kernel functions another definition, or add one. eco needs a few, because its own libraries bring types that Elm's kernels do not know. For example, Elm's `==` in JavaScript compares two plain arrays by walking the fields of the first, so it finds `[1]` equal to `[1, 2]`. No Elm program meets this, because Elm hides its arrays inside a structure that compares lengths first. eco's library has a type that is a bare array, so an override compares the lengths. Each override names the kernels it needs and is written only if the program contains them all.

Overrides come after all kernel code and before any Elm code, so no Elm value can have captured the old function. The file runs in strict mode, so an override of a function that does not exist fails as soon as the script loads.

Kernel names are the other difference. A value of Elm's own kernel module `File` is `_File_name`, as in stock Elm, and a value of an eco kernel module is `_Eco_File_name`. With one flat set of names, a kernel of one family could silently replace the other's in a program that uses both.

> **Designs we didn't use.** The finished file could instead be searched for a stretch of stock text and patched. If the stock text changes, such a script does nothing and says nothing, and it helps only the programs that somebody remembers to patch.

## Why eco keeps it

**The bootstrap needs it.** Stock Elm builds the compiler as JavaScript. That JavaScript compiler then rebuilds itself through this generator until the output stops changing, and only then emits the MLIR that becomes the first native compiler. Without this generator there is no path from stock Elm to a native eco ([The compiler compiles itself](/docs/bootstrap)). The fixed point also constrains the native compiler: when it writes JavaScript, the text it prints for a number must be what JavaScript itself would print, or the outputs differ.

**Browser projects need it.** Because the generator and its options are stock Elm, eco can replace `elm make` for a browser project.

**The native path needs a reference.** The native runtime's rules for effects and ports are stated as parity with the JavaScript runtime, so native matches JavaScript and not the other way round. The exception is the types eco adds, and `Bytes`: stock JavaScript equality or `Debug.toString` looks at how such a value is stored and not at the value. There the native answer is the right one, and overrides bring JavaScript to it. Our [benchmarks](/docs/performance) compare eco's JavaScript output with its native output.

The generator reads the erased program because that is stock Elm's design. JavaScript does not need types, so Elm drops them after type checking. Leaving the generator there has a cost, since it cannot use anything the typed stages learn, but it frees the typed representation to be shaped entirely for native code.

## Further reading

- [The compiler](/docs/compiler) — the typed and erased paths, and where they split.
- [The build driver](/docs/build-driver) — the shared driver that hands each back end its program.
- [The compiler compiles itself](/docs/bootstrap) — the bootstrap chain that runs through this generator.
- The full design document: [JavaScript output theory](https://github.com/eco-lang/eco-compiler/blob/master/design_docs/theory/compiler/javascript-output.md)
- Source: [`compiler/src/Compiler/GenerateJs`](https://github.com/eco-lang/eco-compiler/tree/master/compiler/src/Compiler/GenerateJs)
