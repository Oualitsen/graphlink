# Data layer: round 16 fixes (generated locals left after round 15)

**Status (2026-12-14): ready for implementation. No decision needed.**

Findings: `plans/data-layer-release-review.md`, "Round 16". Run on `main` with round 15 (#678) merged. Round 15 renamed
the locals of the operations its test used (`variables`, `result`); this round listed every local the six data
serializers still write with a plain name and tried each as an argument name, on every operation shape.

| # | Finding | Severity |
|---|---|---|
| R16-1 | Native operations still write plain locals (`document`, `found`, `e0`, `decoded`): an argument with one of those names does not build in Java (7 shapes), TypeScript and Dart (`findAndModify`) | Medium |

| # | Test gap |
|---|---|
| T1 | Round 15's test covers two names on one shape; nothing checks every local on every shape |

Clean in this round: field names like the generated locals (`document`, `query`, `update`, `prefix`, `operators`,
`value`, `json`, ...) in entities, inputs, filters and patches, round-tripped in Dart and Python and built in Go, Java and
TypeScript; enum values that are keywords (`class`, `in`, `None`, `this`, `is`, ...) stored under their GraphQL name
in all six; keyword arguments (`this`, `self`) renamed and still bound to their slot; entity operations (find, findOne,
count, update, upsert, findOneAndUpdate, delete, findOneAndDelete, create, createMany) with 22 argument names, built in
Java and Go.

---

## R16-1. Plain locals left in native operations (Medium)

**Bug.** One native operation per shape (list, single, count, distinct, aggregate, update, upsert, delete,
findAndModify) and per name, built with `javac`, `tsc`, `dart analyze`, `go build`; Python run with a recording
adapter; Kotlin read.

| Argument | Java | TypeScript | Dart | Kotlin (read) | Go, Python |
|---|---|---|---|---|---|
| `document` | no build: list, aggregate, findAndModify | no build: findAndModify | no build: findAndModify | shadowed after use (warning) | ok |
| `found` | no build: list, aggregate | ok | ok | ok | ok |
| `e0` | no build: distinct | ok | ok | shadowed after use (warning) | ok |
| `decoded` | no build: upsert | ok | ok | shadowed after use (warning) | ok |

`document` is a natural argument name for a native write. Java forbids a lambda parameter or a local named like a
method parameter, so every `document -> ...` lambda and `found` / `decoded` local breaks there.

**Where.** The locals listed in the Java output (`GraphLinkDataQueries.java`, `GraphLinkDataMutations.java`) for all
test configs: `document` (133 uses), `where`, `store`, `key`, `found`, `value`, `changes`, `resolved`, `stored`, `rows`,
`row`, `e0`, `update`, `decoded`, `item`, `ids`, `id`. Most did not clash in this round only because the operation
that writes them takes no argument of that name today (entity operations name their arguments `filter`, `patch`, ...
but the user chooses those names too). In `java_data_serializer.dart`: `found` at `:737`, `:825`, `:866`; the
`document ->` lambdas and the `e0` / `decoded` locals in the native paths. Same `document` local in the TypeScript and
Dart `findAndModify` path.

**Fix.** Finish round 15's rule for every local, lambda and loop variable the six data serializers write in an
operation method: a reserved name (`glDocument__`, `glFound__`, `glDecoded__`, `glE0__`, ... in each language's
spelling), not only `variables` and `result`. Keep the rule in one place per language (the `*_client_vars.dart` style
constants), so a new local cannot be added with a plain name.

## T1. Every local on every shape

Extend round 15's `native-queries` test: one native operation per shape (list, single, count, distinct, aggregate,
update, upsert, delete, findAndModify) taking an argument named `document`, plus `found` on a list and `decoded` on an
upsert. "arguments named like generated code are passed as given" then covers them. Java, TypeScript and Dart do not
build today.

And an IR or generator test that fails when a data serializer writes a local without the reserved prefix: render the
operations of the data test schemas for the six languages and check that every declared local matches the reserved
pattern. This is what would have caught round 16 after round 15.

## Order of work

1. T1 (red in Java, TypeScript, Dart).
2. Reserved names for every local in the six data serializers.
3. Run `fvm dart test test/data_layer/` and the `native-queries` suite in the six languages.
4. `CHANGELOG.md`: "Data layer: an argument named `document`, `found`, `decoded` or `e0` no longer breaks the build of a
   native operation (Java, TypeScript, Dart)."
