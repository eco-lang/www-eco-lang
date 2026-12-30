---
title: "The JVM backend"
description: "How eco turns the same eco-dialect program into a jar for a Java virtual machine, with the compiler still making every decision about how values are represented."
section: "The backend"
sectionOrder: 3
order: 5
---

eco can also compile a program to a jar that runs on a Java virtual machine. It does so from the same [eco dialect](/docs/eco-dialect) that the native backend reads, after the same front end and most of the same optimisations. The JVM has no tagged words, no memory a program can address and a collector we did not write, so it is a hard test of the dialect: anything only the native backend knew would show up here as something missing.

> **Background**
>
> - [Dialect](/docs/glossary#dialect) — a family of MLIR operations; the eco dialect is the form in which the compiler hands over a program.
> - [Boxed and unboxed](/docs/glossary#boxed-and-unboxed) — a boxed value is reached through a pointer; an unboxed one is a plain machine number.
> - [Kernel](/docs/glossary#kernel) — the built-in functions behind Elm's core libraries, written in C++ for native code.
> - [Fixed point](/docs/glossary#fixed-point) — a compiler compiling itself and getting the same output again.

## Why have a second target

The first reason is the test it puts on the design. A back end is supposed to carry out decisions, and the way to find out whether it secretly makes some is to write another one.

The second is the compiler itself. eco is written in Elm, so it can be built as a jar and run on the JVM, as it already runs under JavaScript and as native code. Its output must not depend on which of the three it runs on. The JVM-hosted compiler compiles its own source, and the result must equal, byte for byte, what the JavaScript-hosted compiler writes. That is a demanding test of every part of the new target at once.

It is not a translation to Java source. The backend writes class files directly, which keeps it one step from the dialect.

## The compiler decides, here too

A native heap pointer has spare bits, and eco uses them: some small constructors are just a number tucked into the pointer to their contents ([Constructor representation](/docs/constructor-representation)). A Java reference has no spare bits, so that form cannot exist on the JVM.

The backend could recognise such words and undo the packing. We do not do that, because the representation would then have two owners, the compiler that chose it and the backend that guessed it back, and the two would drift apart. Instead the decision is switched off where it is made. A build for a jar uses a fixed *profile* of compiler settings: no packed constructors, no functions with several results, no cursors into raw string memory.

The profile also switches a few things on. The JVM, for example, needs to know the full layout of an object to read a field from it, which native code does not. The compiler has that fact at hand, so it writes it on each field read, and the backend does not have to reconstruct it.

If an operation the profile should have removed turns up anyway, the build stops with an error that names it. Skipping it would give a program that runs and computes something else.

## One record, in three forms

Take a record of an Int and a Float whose fields are read back:

```elm
type alias Point =
    { x : Int, y : Float }


norm1 : Point -> Float
norm1 p =
    toFloat p.x + p.y
```

After inlining, the eco dialect builds the record and reads its first field. The layout is on both operations, with 1 for an Int and 2 for a Float:

```mlir
%1 = eco.construct.record(%c3_i64, %cst) <field_count = 2, slot_kinds = [1, 2]> : (i64, f64) -> !eco.value
%2 = eco.project.record %1[0] <layout = [1, 2]> : !eco.value -> i64
```

The backend turns this into a small MLIR dialect of its own, with one operation per JVM instruction (trimmed: type annotations are replaced by `...`):

```mlir
%3 = jvm.new : !jvm.uninit<"eco/runtime/shape/RecordJD">
%4 = jvm.invokespecial_init %3(%1, %2) @"eco/runtime/shape/RecordJD"::@"<init>" "(JD)V" : ...
%5 = jvm.getfield %4, @"eco/runtime/shape/RecordJD"::@f0 "J" {jvm.sink} : ... -> i64
```

The layout has become the name of a Java class. `J` and `D` are the JVM's own letters for `long` and `double`, so `RecordJD` is a record with one of each (trimmed to its fields):

```java
public final class RecordJD extends Record {
    /** Field 0, an Int. */
    public final long f0;
    /** Field 1, a Float. */
    public final double f1;
```

Nothing is boxed. A last pass puts the operations into the order the JVM's operand stack wants, adding the loads and stores, and then each one is written out as one instruction. Keeping this in MLIR means that every decision about instructions is made in a pass whose result can be printed and checked. The step that writes the class file decides nothing.

## Classes follow layouts, not types

`Just 5` and `Ok 5` are instances of the same Java class. Both are a constructor holding one Int, so both are a `CustomJ`, with the constructor's number in a field.

This is the runtime's native [object model](/docs/value-representation) carried over, not a second one invented for Java. Natively an object's layout is an ordered list of field kinds, boxed, Int, Float or Char, and the type it came from plays no part. Here the same list picks the class. One class per Elm type would give many more classes and no faster field access, and the library code written in Java could not name classes that depend on your program.

| Elm value | On the JVM |
|---|---|
| Int, Float, Char | `long`, `double`, `int`, in methods and in fields |
| `True`, `False` in a field | `Boolean.TRUE`, `Boolean.FALSE` |
| `[]`, `()`, `Nothing`, `""` | one shared object |
| record, tuple, constructor with fields | the class of its layout |
| String | eco's own string class |
| function | a class of its own, with captured values in typed fields |

Compiled code casts to the class it expects and reads the field, with no slower path behind the cast. If the cast fails, something is wrong with the representation, and we would rather hear about it.

## What is different from native code

**Strings are not Java strings.** A `java.lang.String` cannot share part of another one, so taking the first character off a string copies the rest. eco's own lexer does that for every character of a source file. An eco string on the JVM is a slice of a shared array, and joining two long strings makes a small node that is flattened only when something looks inside.

**A closure is a class.** Every function used as a value gets a generated class. The JVM's compiler can inline a method of a class it knows, and does not inline through a function handle kept in a field. The general rules for applying a function to too few or too many arguments live in the common base class (trimmed: the comment is removed):

```java
public Object call2(Object a, Object b) {
    return switch (arity) {
        case 1 -> ((Closure) call1(a)).call1(b);
        case 2 -> sat(new Object[] {a, b});
        default -> pap(new Object[] {a, b});
    };
}
```

A generated class overrides only the entries that fit its own arguments. Any closure answers any call correctly, and a mismatch is slower, never wrong.

**There are no tail calls.** A function that calls itself needs none, because the compiler has already turned it into a loop. Other recursion uses the Java stack, so the program runs on a thread with a large one, 1 GB unless you ask for something else.

**Memory belongs to Java.** The heap layouts, the stack maps and the collector of the native runtime have no counterpart in a jar.

**Some answers differ, and we list them.** The last digit of a `sin` can differ. File watching polls once a second. The HTTP client speaks HTTP/1.1 only. Each known difference has a row in a table in the design document.

## The libraries, written again

The native [kernels](/docs/kernels) are C++, so each has a Java version. The C++ is the specification, not Elm's JavaScript and not whatever the JDK does. That matters more than it may seem: the regular expression engine is a port of the native one, because the JDK's differs in cases a program can see. The [scheduler](/docs/scheduler-and-services) is ported step for step, since the order in which tasks run is visible through `Debug.log`.

This is also the weak point of the design. Nothing in the build compares a C++ kernel with its Java port, so a change to one side goes unnoticed until the tests run. The same suite of [whole-program tests](/docs/verification), with one set of expected outputs, runs on both targets. It is the main check that a kernel and its port behave alike, and its JVM half runs only when someone asks for it.

> **Designs we didn't use.** Falling back to a general, slower field read when a cast fails would make the backend more forgiving. It would also turn every bug in the representation into a program that is merely slow, and we would not find them.

## Trying it

**The public bundles do not contain this backend.** Their `eco` refuses a `.jar` output with a message that says so. To use it, build eco from source on Linux, the one platform it is tested on. The [build guide](https://github.com/eco-lang/eco-compiler/blob/master/docs/building.md) covers the tools you need first. Then, in the source folder:

```text
cmake --preset build
cmake --build build --target eco-jvm
```

That builds the JavaScript-hosted compiler, the lowering tool and the Java runtime, and downloads the JDK it needs. In your own project, a name ending in `.jar` then chooses the target:

```text
node /path/to/eco/compiler/bin/index.js make src/Main.elm --output=app.jar
java -XX:+UseSerialGC -jar app.jar
```

The jar is complete and needs only Java 27 or later. We suggest the serial collector because Elm runs on one thread, and it keeps the heap close to the size of the live data. The same program always gives the same jar, byte for byte.

A few things are missing. A method may hold at most 64 KB of bytecode, which is the JVM's limit, and a function that needs more is an error, because we do not split methods. A compiler running on the JVM cannot make native executables. And some types cannot yet cross a port or arrive as flags when they are given as JSON, `Dict` and `Array` among them.

## Further reading

- [The eco dialect](/docs/eco-dialect) — the program both backends read.
- [The backend](/docs/backend) — the native path from the same starting point.
- [Value representation](/docs/value-representation) — the layouts that the Java classes follow.
- [The compiler compiles itself](/docs/bootstrap) — the chain of builds that ends in a fixed point.
- The full design document: [JVM backend theory](https://github.com/eco-lang/eco-compiler/blob/master/design_docs/theory/backend/jvm-backend.md), and to use it, the [JVM backend guide](https://github.com/eco-lang/eco-compiler/blob/master/docs/jvm-backend.md)
- Source: [`runtime/src/codegen/jvm`](https://github.com/eco-lang/eco-compiler/tree/master/runtime/src/codegen/jvm) and [`runtime/jvm`](https://github.com/eco-lang/eco-compiler/tree/master/runtime/jvm)
