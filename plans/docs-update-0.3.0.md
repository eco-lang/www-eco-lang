# Plan: Update the Docs for eco 0.3.0

**Status: written and reviewed, 2026-12-30. Not committed or published.**

`content/docs/` describes eco 0.2.0. The compiler's theory documents (`THEORY.md`, `design_docs/theory/`) have been
brought up to date with 0.3.0. This plan brings the articles into line and adds articles for the parts of eco that did
not exist before. Style is `docs-voice.md`, plus sections 1, 2 and 12 of `docs-rewrite-for-outsiders.md`.

## New articles

| Article | Section, order | Theory source | Why it earns a page |
|---|---|---|---|
| `constructor-representation.md` "Constructor representation" | The compiler, 7 | compiler/constructor-representation | wrappers and `Maybe` that cost nothing |
| `span-fusion.md` "Span fusion" | The compiler, 9 | compiler/span-fusion | loops over String, List, Array and Bytes compiled in place |
| `incremental-builds.md` "Incremental builds" | The compiler, 13 | incremental-builds | reuse in a whole-program compiler, and why output must not change |
| `eco-run.md` "Running without building" | The backend, 4 | backend/eco-run, backend/jit-tiering | `eco run`: lazy compilation, then hot code compiled again |
| `jvm-backend.md` "The JVM backend" | The backend, 5 | backend/jvm-backend | a second target from the same dialect |
| `value-hash.md` "Hashing any value" | The runtime, 5 | runtime/value-hash | one hash for every Elm value; HashedDict, SeqDict |
| `ports-and-embedding.md` "Ports and embedding" | The runtime, 8 | runtime/ports-and-embedding | typed values and zero-copy buffers between eco and a host program |
| `eco-test.md` "Running Elm tests" | Getting it right, 2 | eco-test | `eco test`, compatible with elm-test-rs |

Not a page of their own: `Dynamic`, `Json.Auto` and `Tensor` (experimental; a section of `system-libraries.md`), and the
theory's internal documents (design notes, development practice, build system, the individual test suites).

## Existing articles

- **Rewrite in large part:** bytes-fusion (the `bf` dialect is gone), build-driver (reuse, modes, hosts), mlir-generation,
  global-optimization, local-optimization, monomorphization, tour (all its listings), optimisations, getting-started,
  performance (0.2.0 figures and a list of differences that are mostly fixed).
- **Update in place:** theory, why-eco, glossary, compiler, front-end, lambda-set-specialization, javascript-output,
  backend, eco-dialect, lowering-passes, runtime, value-representation, closures-and-calls, data-structures,
  garbage-collector, scheduler-and-services, kernels, system-libraries, verification, concurrency-models, invariants,
  bootstrap, reification.

## Rules for this update

- Public facts: 0.2.0 is the stable release (November 2026). 0.3.0 is published as nightly builds, tag `v0.3.0-nightly`,
  and is what these articles describe. The release bundles have no JVM backend.
- Every listing of compiler output is regenerated from the current compiler, never edited by hand beyond trimming.
- Symbol names now end in a long stable number. Listings keep it, or shorten it to `…` and say so.
- Known faults are stated once, plainly, where a reader would meet them. Unconfirmed ones are not published.
- Benchmark figures come from one run of `examples/benchmarks` with the public bundle.
- New glossary terms: Span, Fragment, Stored form, Tiering, Value hash, Lent memory.

## Record

- The programs behind the new listings are in `docs-update-0.3.0-examples/`. Compile them with a compiler built from
  source: the public nightly of 2026-12-18 still ends symbol names in a counter.
- Benchmarks: two runs of the 62 general workloads with the public nightly (2.52x and 2.51x in total). The shipped
  `run.mjs` stops without results when it reaches `list-indexed-map`, which the stock Elm half lacks, so the
  workloads were named on the command line.
- When a newer nightly is published, remove the notes about what the nightly lacks: search `content/docs` for "nightly".
