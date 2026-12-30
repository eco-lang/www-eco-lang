---
title: "Getting started"
description: "How to install an eco 0.3.0 nightly build on Linux, macOS or Windows, run and build the hello world example, start a project with tests, and write a first eco/system program."
section: "Introduction"
sectionOrder: 1
order: 2
---

eco is distributed as one self-contained bundle per platform. The stable release is 0.2.0, and 0.3.0 is published as nightly builds. This page uses the 0.3.0 nightly. It installs the bundle, runs and builds hello world, starts a project with tests, and introduces `eco/system`, the package for programs that run outside the browser. Expect bugs, and expect the IO libraries to change.

## Download

Both versions are on the [GitHub releases page](https://github.com/eco-lang/eco-compiler/releases):

- **0.3.0 nightly**, under the tag `v0.3.0-nightly`. The tag moves with every build, so a nightly is not a fixed version. Everything on this page is in it.
- **0.2.0**, under the tag `v0.2.0`. It installs in the same way, but it has no `eco run`, no `eco test` and no development mode.

There is one bundle per platform. The file names carry a build number and a commit hash, which differ from one nightly to the next:

| Platform | 0.3.0 nightly |
|---|---|
| Linux x86_64, Debian package | `eco_0.3.0.b<N>.g<hash>_amd64.deb` |
| Linux x86_64, archive | `eco-0.3.0-b<N>.g<hash>-x86_64-linux-musl.tar.gz` or `.zip` |
| macOS 15 or later on Apple Silicon | `eco-0.3.0-b<N>.g<hash>-arm64-darwin.tar.gz` |
| Windows x86_64 | `eco-0.3.0-b<N>.g<hash>-x86_64-windows.zip` |

Use the name of the file you downloaded in the commands below. `SHA256SUMS`, next to the bundles, lists their checksums. The x86_64 bundles, and the programs they build, need a processor with AVX2, which most have had since about 2013.

## Install

**Linux, Debian-based.** The `.deb` installs into `/usr/local`:

```text
sudo dpkg --install eco_0.3.0.b<N>.g<hash>_amd64.deb
```

**Linux, any distribution.** Unpack the `.zip` or `.tar.gz` into `/usr/local`, or anywhere else and add its `bin` directory to your `PATH`. The Linux bundle is statically linked and carries its own linker, so it needs nothing from the host system.

**macOS.** `eco make` links programs with Apple's linker, so install the Xcode Command Line Tools once if you do not already have them:

```text
xcode-select --install
```

Then copy the link of the `arm64-darwin` file from the releases page, and download and unpack it with `curl`:

```text
curl -L <link to the arm64-darwin .tar.gz> \
    | sudo tar -xz -C /usr/local
```

Use `curl` rather than a web browser. A browser marks the download as quarantined, and macOS then refuses to run `eco`, because it is not signed by a registered Apple developer. If that happens, clear the mark with `xattr -dr com.apple.quarantine` on the unpacked files.

**Windows.** Unpack the `.zip` and add its `bin` directory to your `PATH`. On Windows, `eco make` links native programs through `clang-cl`, so it needs the Visual Studio 2022 Build Tools and the Windows SDK, with `clang-cl` on the `PATH` (a Developer Command Prompt sets this up).

`eco --version` prints the version and shows that the command is found. The rest of this page assumes the bundle is in `/usr/local`; adjust the paths if you put it elsewhere.

## Run and build hello world

The bundle includes three example projects in `share/eco/examples`: `system` (hello world and small command-line and network programs), `benchmarks`, and `cpp-ports` (Elm code inside a C++ program). Copy them somewhere you can write to, then run hello world:

```text
cp -R /usr/local/share/eco/examples ~/
cd ~/examples/system
eco run src/Hello.elm
```

`eco run` compiles the program and runs it in memory, and writes no executable. The first run of a project may download Elm packages. Arguments for the program go after `--`:

```text
eco run src/Cat.elm -- elm.json
```

`eco make` builds an executable that you can keep and copy to another machine:

```text
eco make src/Hello.elm --output=hello
./hello
```

On Windows, treat `eco run` as experimental: it is not verified there, and the garbage collector can miss live values in a program run that way. Build with `eco make` there for anything that matters. [Running without building](/docs/eco-run) explains how `eco run` works.

## Development and optimised builds

By default `eco make` and `eco run` build in development mode, which compiles fastest and keeps its results for the next build. For a program you want to ship or measure, add `--optimize`:

```text
eco make src/Hello.elm --optimize --output=hello
```

An optimised build takes longer, and compute-heavy code can run several times faster for it. It also refuses the `Debug` module, so that a stray `Debug.log` cannot end up in a release. If you want optimised code that keeps its `Debug` calls, ask for both:

```text
eco make src/Main.elm --optimize --debug --output=main
```

For `.js` and `.html` output the two flags mean what they mean to `elm make`: `--debug` is the time-travelling debugger, and it cannot be combined with `--optimize`.

## What `--output` produces

The extension of the output name chooses what eco builds:

| Output name | Result |
|---|---|
| no extension (e.g. `hello`) | a native executable |
| `.o` | a native object file |
| `.so` | a shared library (Linux) |
| `.node` | a Node addon (Linux) |
| `.js` | JavaScript, as `elm make` produces |
| `.html` | a web page, as `elm make` produces |
| `.mlir` | the compiler's intermediate code, before the back end |

eco can also produce a `.jar` for a Java virtual machine, but the release bundles are built without that back end ([The JVM backend](/docs/jvm-backend)).

MLIR is written as compact binary bytecode by default. Add `--text-mlir` to get readable text instead. We find this the easiest way to see what the compiler did with a program:

```text
eco make src/Hello.elm --text-mlir --output=hello.mlir
```

## Start a project and test it

`eco init`, run in an empty folder, asks before it creates an `elm.json` that already lists `eco/system`, and a hello world in `src/Main.elm`. `eco test init` adds a first test module:

```text
mkdir ~/my-project && cd ~/my-project
eco init
eco run src/Main.elm
eco test init
eco test
```

The last command compiles the tests to native code and runs them:

```text
Running 2 tests. To reproduce these results later,
run eco test with --seed 3350453240 and --fuzz 100


TEST RUN PASSED

Duration: 0 ms
Passed:   2
Failed:   0
```

The tests are ordinary `elm-explorations/test` modules in the `tests` folder, and the command takes the options of `elm-test-rs`, such as `--filter`, `--fuzz`, `--seed` and `--watch`. A test that crashes counts as one failure and the rest still run. See [Running Elm tests](/docs/eco-test).

## Writing programs with eco/system

`eco/system` is the package for command-line and server programs: files and directories, child processes, standard input, output and error as streams, the terminal, TCP, UDP, TLS and Unix sockets, an HTTP server (with HTTPS, HTTP/2 and WebSockets), and streaming HTTP bodies on top of `elm/http`. It is resolved from the bundle automatically. `eco init` puts it in a new project's `elm.json`, and `eco install eco/system` adds it to an existing one.

A program's `main` is a `Platform.Program` whose flags are a `System.Environment`, which eco builds when the program starts. `System.simpleProgram` makes a one-shot program that runs a task:

```elm
module Hello exposing (main)

import Stream
import System


main : Platform.Program System.Environment () ()
main =
    System.simpleProgram
        (\env -> Stream.logLine "Hello World!" env.stdout)
```

The environment gives the program its arguments (`env.args`, with the program name first), its standard streams (`Stream.readLine env.stdin` reads a line), the time it started, the platform and CPU architecture, and the path of its executable. A long-running program with a model, `update` and subscriptions is an ordinary `Platform.worker` whose `init` receives the environment.

The `system` examples are small complete programs to start from:

```text
cd ~/examples/system
eco make src/Cat.elm --output=cat && ./cat elm.json
eco make src/Ls.elm --output=ls && ./ls src
eco make src/HttpEcho.elm --output=http-echo
./http-echo 8080 &
curl -d hello http://127.0.0.1:8080/some/path
```

There are also TCP, UDP, TLS and WebSocket examples (`TcpEcho.elm`, `UdpEcho.elm`, `TlsGet.elm`, `WsEchoServer.elm`, `WsClient.elm`, `WsChat.elm`). For HTTP requests, use `elm/http` as usual. For random numbers, use `Random.step`: a nightly may lack native support for `Random.generate`, and then the command does nothing and its message never arrives. The API of `eco/system` is a port of [gren-lang/node](https://github.com/gren-lang/node) and Gren's `Stream`. Because it is a port, Gren's documentation and examples largely carry over, with lists in place of arrays and `()` in place of `{}`. The package documentation is in the bundle at `share/eco/system/system-kernel/docs.json`.

## Elm inside a C++ program

`examples/cpp-ports` builds three Elm programs as shared libraries, each driven by a small C++ program through its ports. It needs Linux and a C++20 compiler:

```text
cd ~/examples/cpp-ports
make
./upcase < README.md
```

[Ports and embedding](/docs/ports-and-embedding) describes how values cross between the two.

## Benchmarks

`examples/benchmarks` is a separate project of compute benchmarks. Build and run it with:

```text
cd ~/examples/benchmarks
eco make src/Bench.elm --optimize --output=bench
./bench            # all workloads; ./bench --list shows them
```

With the official `elm` compiler and `node` also installed, `node run.mjs` in the same folder builds every workload with both compilers and prints a table comparing official Elm, eco's JavaScript output and eco native. See [Performance](/docs/performance) for our own results.

## Further reading

- [Why eco](/docs/why-eco) — what eco is for and why Elm suits native compilation.
- [A tour through the compiler](/docs/tour) — what happens to a program between `eco make` and the executable.
- [Running without building](/docs/eco-run) — what `eco run` does, and why it starts quickly.
- [System libraries](/docs/system-libraries) — what `eco/system` provides and how it is built.
- The full design document: [System libraries theory](https://github.com/eco-lang/eco-compiler/blob/master/design_docs/theory/kernels/system-libraries.md)
- Source: [`examples`](https://github.com/eco-lang/eco-compiler/tree/master/examples)
