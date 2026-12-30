---
title: "Incremental builds"
description: "How eco reuses earlier work although it specializes whole programs: names made from content, keys that record every input, and a rule that a warm build writes exactly the bytes of a clean one."
section: "The compiler"
sectionOrder: 2
order: 13
---

A compiler that specializes whole programs has no obvious unit to reuse. A module's native code depends on the types that other modules use its functions at, so an unchanged module does not mean unchanged code. eco reuses its earlier work all the same, one specialized function at a time, and holds itself to a strict rule while doing so: a build that starts from old results writes exactly the bytes that a build from nothing writes. Most of the design follows from that rule.

> **Background**
> - [Specialization](/docs/glossary#specialization): one function at one concrete type, the piece that eco reuses in place of the module.
> - [Fragment](/docs/glossary#fragment): the generated code of a group of specializations from one module, kept as one file.
> - [Monomorphization](/docs/glossary#monomorphization): the phase that finds, starting from `main`, which specializations a program needs.
> - A *clean* build starts with no stored results; a *warm* build has those of the build before.

This page describes eco's current source. The public 0.3.0 nightly reuses compiled modules but not specializations or fragments, has no `--incremental` option, and ends its symbol names in a counter.

## Why the bytes must be equal

If a warm build could differ from a clean one, a bug could depend on what had been built earlier that afternoon, and nobody else could reproduce it. Equal bytes rule that out, and they make the promise easy to check: build twice and compare two files.

Three things have to hold, in this order, because each is useless without the one before:

1. **Names are stable.** If one added function renames a thousand others, nothing that mentions them can be reused.
2. **Choices do not depend on order.** "The first one found" changes when an unrelated definition is added, even if every name is stable.
3. **Keys cover the real inputs.** Each stored result is filed under a hash of what it was computed from.

## A name that stays put

Here is part of a small program that uses `pair` at two types:

```elm
pair : a -> ( a, a )
pair x =
    ( x, x )


label : Int -> String
label n =
    String.fromInt n ++ "!"


main =
    text
        (String.join ","
            (List.map label [ Tuple.first (pair 1), 2 ]
                ++ [ Tuple.second (pair "a") ]
                ++ List.map (\s -> s ++ "?") [ "b" ]
            )
        )
```

These are the symbols the compiler gives to the functions of this module, with inlining turned off so that each function stays visible:

```text
CNames_label_$_2265696544907010
CNames_main_$_1672785328521309
CNames_main_$_1672785328521309_lambda_3513121192112344
CNames_pair_$_2973562323943787
CNames_pair_$_2973562323943787$sret
CNames_pair_$_4492886345717549
CNames_pair_$_4492886345717549$sret
```

The long number is a hash of what the function is and the type it is used at, which is why `pair` has two. (The `$sret` symbols are variants that return the two halves of the pair directly.) Now put a function `greet` between `pair` and `label`, call it from the end of `main`, and compile again:

```text
CNames_greet_$_3440388558606032
CNames_label_$_2265696544907010
CNames_main_$_1672785328521309
CNames_main_$_1672785328521309_lambda_3513121192112344
CNames_pair_$_2973562323943787
CNames_pair_$_2973562323943787$sret
CNames_pair_$_4492886345717549
CNames_pair_$_4492886345717549$sret
```

One line is new and the rest are the same. Of this module's functions, only `greet` and `main` have different code. With a counter in place of the hash, every function numbered after `greet` would have moved up by one, and so would every call that mentions it. The text of thousands of functions would change because of one that none of them use.

Two details matter. `main` kept its name although its body changed, because a body is not part of a name: otherwise each edit would rename a function and so change its callers too. And the lambda is named by the place where it stands, not by its text, for the same reason. If two specializations would ever get the same name, the compiler stops. It does not fall back to a counter.

## What is reused

Reuse happens at five levels, in the order a program passes through them.

| What is reused | When it is taken again |
|---|---|
| A compiled module | its source is the same, and so is what it asks of each import |
| Facts about a module's definitions | its typed code is the same, and so are the interfaces of the definitions it names elsewhere |
| A specialization | the definition, the type, and every fact its translation read are the same |
| A fragment | the compiler, its settings, and the input hash of every specialization in the group are the same |
| Lowered and machine code (`eco run` only) | the fragment and what it was told about other fragments are the same; for machine code, the code to compile is the same |

Each level looks at the *content* the level before it produced, not at whether that level ran. An edited comment recompiles one module, whose content comes out equal, and the work stops there.

**Modules.** A module is compiled against only the names it could look up in each import, and "there is no such name" is one of the answers. An export added to a popular module therefore recompiles none of its importers unless they mention that name. Sources and interfaces are compared by hash. File times miss some real changes and report false ones, for instance in a copied project.

**Specializations.** Each is translated from its definition and its concrete type alone, so the result does not depend on the order of the work. While it translates, the compiler writes down every fact it reads about the rest of the program, such as the declaration of a custom type. A warm build runs the same loop as a clean one with one step replaced:

```text
worklist = roots
while worklist is not empty:
    spec = next(worklist)
    if a result is stored for this definition and type
       and every fact it read has the same value in this program:
        install the stored result
    else:
        translate spec, noting the facts it reads
    schedule every specialization it references
```

The walk still starts at the roots, so code that nothing uses any more cannot come back from the cache.

**Fragments.** A module's specializations are divided by a hash of their names into groups of about 256, and each group becomes one fragment. One file per function would mean tens of thousands of files. The number of groups is a power of two, so when a module grows, one group splits in two and nothing else moves.

**Lowered and machine code.** [Running without building](/docs/eco-run) starts the same program again and again, so `eco run` also keeps the backend's results. `eco make` lowers and compiles the whole program every time.

## A key that covers too little

A key can be wrong in two directions, and they are not equally bad. A key that covers too much costs an unnecessary recomputation. One that covers too little returns old code for a changed program, and nothing reports it. When in doubt, eco covers more.

What a cache cannot do is fail a build. A stored file that is missing or damaged means that the result is computed again. Nothing is ever invalidated either: a changed input gives a different key, and the old entry is simply not asked for.

## Strangers in the same program

In a compiler that works on the whole program, an edit in one module can change the code of another even when neither imports the other. Suppose module `X` calls a function value, and the compiler makes the call direct because only one function in the program can arrive there. An unrelated module `Y` then passes a second function to the same library code. The call in `X` changes, although nobody touched `X` or anything it imports.

With the fact in the key the output is still right, but work is lost for a reason no developer can see. We remove such dependencies at the source, by changing the question the compiler asks:

| A question that reaches strangers | The question eco asks |
|---|---|
| Does anyone in the program do this? | What does this declaration or body say? |
| Which one is first? | What is it called? |
| How many came before? | What place is it at? |
| Is there exactly one in the program? | Does the declared type allow only one? |

Most of the original questions did not need an answer. The price is a few direct calls lost in [lambda-set specialization](/docs/lambda-set-specialization) and slightly more code. We think that is a good trade, because a developer can predict what an edit will rebuild by following imports and types.

> **Designs we didn't use.** Building only the function bodies that an edit needs, and leaving the rest unloaded, gave correct output in every test. It was also slower than not skipping, because deciding what to skip meant visiting every function in order.

## What a warm build still does

The caches save computing unchanged code. They do not save visiting it. A warm build still loads every module's typed graph, walks the program from its roots, runs the whole-program optimisations over every specialization, and works out every key before it knows which fragments it can take.

Compiling the compiler shows both sides. After one small edit to its own source, a warm build translated half a dozen of more than fifty thousand specializations and generated two of about 550 fragments. It took roughly a third of the time of a clean build, not a hundredth. Most of what remains is the visiting.

## When reuse is on

Reuse has limits that a user will meet:

- **It is on in development mode and under `eco run`, and off for `eco make --optimize`.** Writing the caches makes a build from nothing noticeably slower, and most optimised builds are made from nothing. `eco run --optimize` keeps its caches, because a program is run repeatedly. `--incremental=on` or `--incremental=off` overrides the default either way.
- **Reuse of the whole-program half needs an `eco` that is itself a native program.** A compiler running as JavaScript or on a Java virtual machine cannot identify its own build, so it reuses modules only.
- **JavaScript and HTML builds** keep module caches as stock Elm does and ignore the setting.
- **Nothing locks the cache.** Two builds of one project at the same time need separate build directories, which `--builddir` names.
- **Turning reuse off is not a clean build.** The compiler then writes no module files but still reads those an earlier build left. For a clean build, delete the `eco-stuff` folder as well.

## Tested, not proven

We have not proved that a key covers everything its result depends on. What we have is tests. More than two dozen edits to the compiler's own source are each built warm and clean and compared byte for byte. In a separate experiment on a small multi-module program, about two and a half thousand random edits produced no difference. Another suite holds one small program for each known way that strangers can affect each other, and fails if an unrelated fragment is generated again. Others damage the stored files, or shuffle the order of the work.

They show that the keys are right for the edits they try. For anyone who doubts a result, the two whole-program caches have a verifying mode: with `{ "names": { "specState": "verify", "unitCache": "verify" } }` in `eco-config.json` and reuse switched on, the compiler computes everything and stops if a stored result differs.

## Further reading

- [The build driver](/docs/build-driver) — modes, stages and where the caches live.
- [Monomorphization](/docs/monomorphization) — the loop that a warm build replays.
- [Running without building](/docs/eco-run) — reuse carried on into machine code.
- [The compiler compiles itself](/docs/bootstrap) — the other place where eco compares builds byte for byte.
- The full design document: [Incremental builds theory](https://github.com/eco-lang/eco-compiler/blob/master/design_docs/theory/incremental-builds.md)
- Source: [`compiler/src/Compiler/GenerateMlir`](https://github.com/eco-lang/eco-compiler/tree/master/compiler/src/Compiler/GenerateMlir)
