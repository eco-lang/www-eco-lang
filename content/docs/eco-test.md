---
title: "Running Elm tests"
description: "How eco test runs an Elm project's elm-test suite natively, with the command line and outcomes of elm-test-rs, by compiling the tests once and sharing them out by number among worker processes, so that a test that crashes or hangs costs one result and not the run."
section: "Getting it right"
sectionOrder: 5
order: 2
---

A native Elm program cannot catch its own crash. When a test calls `Debug.todo`, the process that ran it is gone, and there is no exception for a test runner to catch. `eco test` therefore keeps the part that must survive outside the program that runs the tests: the suite is compiled once into a worker program, several copies of it run at the same time, and a supervisor hands them tests by number. A test that crashes or hangs costs one worker and one failed result.

> **Background**
>
> - [JIT and AOT](/docs/glossary#jit-and-aot): the workers are compiled ahead of time, as ordinary native executables.
> - [Kernel](/docs/glossary#kernel): a function implemented in C++, Java or JavaScript rather than Elm.
> - A *fuzz test* runs one test on many generated inputs, all derived from one number, the *seed*.
> - [elm-test-rs](https://github.com/mpizenberg/elm-test-rs) is a widely used community test runner for Elm. It runs tests as JavaScript.

## A suite with two bad tests

Here is a small module to test. It counts how many steps a number takes to reach 1 under the Collatz rule: halve an even number, and multiply an odd one by three and add one.

```elm
steps : Int -> Int
steps n =
    if n < 0 then
        Debug.todo "negative start"

    else
        count n 0


count : Int -> Int -> Int
count n taken =
    if n == 1 then
        taken

    else if modBy 2 n == 0 then
        count (n // 2) (taken + 1)

    else
        count (3 * n + 1) (taken + 1)
```

It has two faults. A negative start crashes, and a start of 0 never finishes, because half of 0 is 0. The tests are written with the ordinary `elm-explorations/test` package:

```elm
suite : Test
suite =
    describe "Collatz.steps"
        [ test "27 takes 111 steps" <|
            \_ -> Collatz.steps 27 |> Expect.equal 111
        , fuzz (Fuzz.intRange 1 100000) "doubling adds one step" <|
            \n -> Collatz.steps (2 * n) |> Expect.equal (Collatz.steps n + 1)
        , test "a negative start" <|
            \_ -> Collatz.steps -5 |> Expect.equal 0
        , test "zero" <|
            \_ -> Collatz.steps 0 |> Expect.equal 0
        , test "1 is already there" <|
            \_ -> Collatz.steps 1 |> Expect.equal 0
        ]
```

In a project with no tests yet, `eco test init` adds the package to `elm.json` and writes a first test file. After that, `eco test` finds every module under `tests/`:

```text
$ eco test --timeout 2 --seed 42 --workers 2

Running 5 tests. To reproduce these results later,
run eco test with --seed 42 and --fuzz 100

↓ Collatz.steps
✗ a negative start

    crashed: Debug.todo
    
    Debug.todo: negative start

↓ Collatz.steps
✗ zero

    timed out after 2 s


TEST RUN FAILED

Duration: 2012 ms
Passed:   3
Failed:   2
```

The real output, without its last line, which says where the detailed results are kept. One test crashed its process and another had to be killed, and the other three still have their results.

## The same command line, the same outcomes

`eco test` takes the command line of elm-test-rs. The options for files, `--seed`, `--fuzz`, `--workers`, `--filter`, `--watch` and `--report` have the same names and defaults, and the exit codes are the same: 0 when every test passed, 2 when one failed or the run was incomplete (a `Test.todo`, `Test.only` or `Test.skip`), and 1 when the tests could not be compiled or run. A project's test files need no change. A few options differ. For example, elm-test-rs's `install` command is not provided, because `eco install --test` does that job.

We define agreement by outcomes: whether each test passes, fails or is a todo, then the counts and the exit code. A set of small projects, one per behaviour, is run under both tools and the outcomes are compared. The text of a report can differ. A native worker says `crashed: Debug.todo` where elm-test-rs says that the test threw an exception.

The options that eco adds are the ones native programs call for. `--timeout` sets a limit per test, in seconds. `--only-id` runs tests by their number. `--target js` runs the same tests as JavaScript under Node, which is useful for finding out whether a failure belongs to the program or to a back end. There is a `--target jvm` too, but it needs an eco built with [the JVM backend](/docs/jvm-backend), which the release bundles don't have.

## Compiled once, run by many

A running Elm program cannot look up its own values by name, so the list of tests has to be written into the source. `eco test` generates a small application, in the project's `elm-stuff` folder, that imports every test module and lists its tests. To find them it asks the compiler for the type of every value those modules expose, and keeps the ones whose type is `Test`. Reading the source text would not be enough, because a value with no annotation has a type only the compiler knows.

That application is compiled once, with optimisation on and `Debug` allowed (for JavaScript, as a development build), and is started once per worker: by default, one worker for each logic core. Every worker therefore contains every test. What differs is which numbers it is told to run.

The supervisor keeps the numbers nobody has started in one queue and gives each free worker a range from the front. Ranges are long at first, so the processes seldom need to talk, and short towards the end, so one slow worker does not hold up the finish. A number has to mean the same test in every worker, so each one announces its table of tests when it starts, and the run stops if two disagree.

Results don't travel through the pipe between the processes. A worker appends them to a file of its own and prints only a short line that says how much of the file is complete. The supervisor stores a pass as one bit and keeps the full text only for failures.

## When a worker dies

How does the supervisor find out which test killed a process that can no longer answer? A message printed before each test would not do, because text on its way out may still be in a buffer when the process ends. Instead each worker shares a small memory-mapped file with the supervisor. Before it builds or runs a test, it writes the test's number there. The file outlives the process.

Suppose a worker holds tests 100 to 199 and dies in test 137:

1. The supervisor reads the worker's results file as far as it is complete, say up to test 135.
2. It reads the shared file, which names test 137. That test has no result, so it gets one: a failure, with the cause of death and the last of what the worker printed.
3. It starts a replacement, which runs test 136, whose result was lost, then 138 to 199, and then takes ranges from the queue like any other worker.

Running test 136 a second time is safe because Elm tests are pure. In our view this is where a test runner for Elm has it easier than most: a test has no side effect that a retry could repeat.

If the shared file blames no test, the numbers go back to be run again. Three such deaths in a row end the run, since the fault is then unlikely to be in a test.

A test that hangs takes the same path. The supervisor watches the shared file with its own clock, and when a test has been there longer than the limit, it kills the worker. Without `--timeout` there is no limit, and a test that never ends keeps the run waiting.

On Node a crash inside a test is an exception, and there the worker catches it and carries on, as elm-test-rs does. An endless loop cannot be caught on any target, so the time limit works the same way everywhere.

## Seeds and fuzz tests

A run prints its seed, and running again with that seed gives the same inputs on the same target. When a fuzz test fails, the package shrinks the input to a simpler one that still fails. This is a claim that every start below 100,000 finishes within 100 steps:

```text
✗ every start finishes within 100 steps

Given 27

    111
    ╷
    │ Expect.atMost
    ╵
    100
```

From the middle of the report. Shrinking belongs to `elm-explorations/test` and works as it does elsewhere.

The same seed does not give the same inputs on every target. The package's random numbers come from `elm/random`, whose arithmetic relies on JavaScript's 32-bit bitwise operations, and an `Int` in native eco has 64 bits ([Value representation](/docs/value-representation)). With `--seed 42`, the first three inputs of a fuzz test over 1 to 100,000 are 97, 6402 and 1 under elm-test-rs and under `eco test --target js`, but 36, 43817 and 201 natively. To replay a failure that elm-test-rs found, use `--target js`, or write the failing value into a test of its own.

## Suites too large to hold

An ordinary `Test` is a tree that exists in full before its first test runs, and every worker holds the whole of it. That is fine for thousands of tests and slow for millions. For generated suites, eco comes with a module that describes a suite by a name, a size and a function from an index to a test:

```elm
starts : IndexedSuite
starts =
    Test.Indexed.indexed "every start reaches 1" 1000000 <|
        \i ->
            Test.test "in under 1000 steps" <|
                \_ -> Collatz.steps (i + 1) |> Expect.lessThan 1000
```

A worker builds one test, runs it and drops it, so its memory does not grow with the size of the suite. On a desktop machine with 28 hardware threads this million took under a second to run, after about two seconds of compiling. The module is part of eco's own package, which `eco test` supplies. A project that must also run under elm-test-rs needs a copy of it, which is one file of plain Elm.

## Limits

- Every worker holds the whole list of an ordinary suite, so a very large one costs its memory and its start-up time once per worker. Write it as an indexed suite.
- If one index of an indexed suite holds several tests and a signal kills the worker, results of the earlier ones that were not yet written can be lost without a report.
- If every test at one index of an indexed suite is skipped, the run can still be reported as passed, with exit code 0. The summary then counts fewer passes than the run had tests.
- For a package, `eco test` tests against the newest versions its ranges allow. The `oldest` strategy of elm-test-rs is not supported.
- Tests that only pass because of side effects between them, such as the order of `Debug.log` lines, are not supported: neither the order nor the number of times a test runs is promised.

> **Designs we didn't use.** We did not make the reports identical to elm-test-rs's, character for character. That would fix the layout for good and copy its faults along with it, such as JUnit reports whose attributes are not escaped.

## Further reading

- [How we know it works](/docs/verification) — how eco itself is tested, which is a separate harness.
- [Incremental builds](/docs/incremental-builds) — what the compiler reuses between one build of a project and the next.
- [Running without building](/docs/eco-run) — `eco run`, the other command that compiles and runs in one step.
- [Kernels](/docs/kernels) — the functions beneath the worker that Elm cannot express.
- The full design document: [eco-test theory](https://github.com/eco-lang/eco-compiler/blob/master/design_docs/theory/eco-test.md)
- Source: [`eco-test`](https://github.com/eco-lang/eco-compiler/tree/master/eco-test)
