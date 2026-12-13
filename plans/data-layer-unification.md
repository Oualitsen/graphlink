# Data layer: one behaviour in every language (plan)

Source: the history of rounds 2 to 5 (`plans/data-layer-round*.md`, `plans/data-layer-release-review.md`). Several bugs
were fixed in one language, then found again in another, because the same command or the same refusal was produced
differently per target. Round 4 fixed `Long` in TypeScript; round 5 found it in Python and Dart; #660 and #661 made
`$numberLong` the same in every language. Three causes are left. Each is a task below.

Languages: Java, Kotlin, TypeScript, Python, Go and Dart have a MongoDB suite. Swift has the store only (no adapter, no
database), so Swift is checked by `make store-swift` and by nothing else here.

Rules as before: decisions live in the IR, runtime templates live in `*_data_runtime_constants.dart` and
`store_runtime_constants.dart`, IR tests first, then one integration test in all six languages and a name in
`tests.json` (`make parity` must stay green).

---

## U1. The command contract runs in every language

**Problem.** `cases/binder_cases.json` says what a command is and what it does on a database. Only Java runs it, and
through a hand-written `OracleAdapter`, not the generated `GLMongoAdapter`. So a generated adapter that reads a tag
differently (the whole `$numberLong` story) is found by accident, in a feature test, one language at a time.
`plan` + `vars` -> `command` is checked nowhere (README: "checked once the runtime binds them").
`make parity` reports `command-contract: file missing` for TypeScript, Python, Go and Dart.

**Two halves, both in all six languages.**

1. **Bind.** `GLDbBinder.bind(plan, vars)` equals `command`. No database. Needs the binder entry point of each
   runtime to be callable from a test (check each; the Java one is).
2. **Execute.** Seed the database, run `command` through the language's **generated** `GLMongoAdapter.execute`, compare
   with `result` and, when present, `after`. Java keeps `OracleAdapter` as a second run of the same cases.
   Numbers compare by value (the table says `2`; drivers return `Long` or `Double`), `"*"` means any value for
   `upsertedId` and `insertedId`. Fall back to port 27917 without `MONGO_URI`.

**Type check (new).** Comparing by value hides the exact bug class this plan is about (int32 vs int64). A case may
carry `"types": { "<collection>": { "<path>": "long" } }`; the test counts documents whose path is **not** of that
`$type` and expects 0. Without it the contract would have passed with the Python and Dart bug.

**New and finished cases.**
- Finish the drafts: `count`, `updateMany`, `deleteMany`, `findOneAnd*`. Add inserts (none today), an upsert, and
  `distinct`/aggregate only if the adapter runs them.
- `Long`: a write of `{"$numberLong": "5"}` with `types` long (small, beyond 2^31, beyond 2^53); a `$inc` of a tagged
  amount on a missing field.
- One case per tag: `$oid`, `$date`, `$numberDecimal`, `$numberLong`, as a value, in a filter operator, in a list and in
  an embedded document.
- Errors (after U3): a duplicate key gives `DUPLICATE_KEY`.

**Check first.** `schema/users.graphql` may not generate adapters in every language's `config.json`
(`generateAdapters`); if not, enable it for that schema only.

**Done when.** All six languages run every case, `make parity` lists no missing `command-contract`, and the tests are
in `tests.json` ("expected commands behave on a real database", "plan and vars bind to the command").

---

## U2. A `Long` literal in a native command is stored as 64-bit

**Problem.** #661 accepts `{"$numberLong": "5"}` in a native command, but a developer who writes `"hits": 5` gets
whatever the driver picks (int32 in pymongo and mongo_dart). The command is then not the same in every language in effect.

**Step 0, a probe (before any change).** Two native operations on `Counter.hits: Long`: a bare literal
(`"$set": {"hits": 5}`) and a `Long` slot (`{"$gl": "hits"}`). Run them in Python and Dart and read `$type`. My
reading of the code is that slot arguments already go through `GLStore.wide` (the native binder uses `toJsonExpr` in
store form, and `storeTagOf` maps `Long` to `wide`); I have not run it. Only the literal is expected to fail.

**Fix (IR only, no serializer change).** Where the generation-time write check already resolves a key to a stored field
(`_resolve` in `gl_grammar_native_write_types_extension.dart`), a plain integer literal on a `Long` field is rewritten
in the template to `{"$numberLong": "<n>"}`. The template is the same JSON in every language, so every language emits
the tag. Places:
- `$set`, `$setOnInsert`, `$min`, `$max`: the value;
- `$inc`, `$mul`: the amount when the target is `Long` (`$inc` on a missing field creates it with the amount's type);
- `$push`, `$addToSet`, `$pullAll`: elements of a `[Long]`;
- the same keys in a pipeline update (`$set`, `$addFields`) when the value is a literal, not an expression;
- an input object written to an embedded field: its `Long` members are already tagged by `toStore`.
Not touched: filters (a number equality matches int32 and int64 alike), and arithmetic inside an expression.

**IR tests first** (`native_write_ir_test.dart`): the rewritten template for each place above; `Int` and `Float` fields
are left alone; an expression is left alone; a `Long` literal beyond 2^63 is refused at generation.

**Integration test** (`edge-cases`, six languages, `tests.json`): "a Long literal in a native command is stored as a
64-bit integer", for `$set`, `$inc` on a missing field and an upsert's `$setOnInsert`, asserted with `$type`.

**Decision D-U2.** (a) Recommended: rewrite silently, and document it in `data-layer.md`. (b) Refuse a bare integer on a
`Long` field with `write {"$numberLong": "5"}`: stricter, and no hidden rewrite, but every Long write in a native command
needs the tag.

---

## U3. One error type (release review, point A)

**Problem.** The same refusal throws a different thing per language: `IllegalArgumentException`,
`IllegalStateException`, `ClassCastException`, `DateTimeParseException` and driver exceptions in Java; `ValueError`,
`bson.InvalidId` and `PyMongoError` in Python; a plain `Error` in TypeScript; `GLDbException` and `MongoDartError` in
Dart; `GLDbError` or a plain `error` in Go. Handling "duplicate key" needs the driver's own types, which a SQL backend
would break. The runtimes already have a base class (`GLDbException`, `GLDbError`); most refusals do not use it.

**Design.** The base class gets a `kind` and the driver error as its cause:

| Kind | When |
|---|---|
| `INVALID_ARGUMENT` | refused before the database (empty filter, element edit in an upsert, bad value) |
| `DECODE` | a stored document or a value cannot be read into the type |
| `DUPLICATE_KEY` | the database refused a write on a unique key (code 11000) |
| `DATABASE` | any other driver error |

- Every refusal in the runtimes (`GLUpdate`, `GLDbBinder`, `GLStore`, the generated `toStore` / `fromStore`, the
  client) raises the base class with `INVALID_ARGUMENT` or `DECODE`.
- Each adapter maps driver errors: `MongoWriteException` / `MongoBulkWriteException` / `WriteError`/ `BulkWriteError` /
  `mongo.WriteException` / `MongoServerError` / `MongoDartError` to `DUPLICATE_KEY` or `DATABASE`.
- Compatibility: the base class keeps its present parent (`IllegalArgumentException` in Java and Kotlin, `ValueError` in
  Python, `Error` in TypeScript), so code and tests that catch those still work. The suites that accept "whatever the
  language throws" (hardening tests) are tightened to the new type.
- Go: one `*GLDbError` with `Kind` and `Unwrap`, so `errors.As` and `errors.Is` work.

**Tests.** IR: none (runtime only). Integration, six languages, one test per kind: a duplicate `_id` insert gives
`DUPLICATE_KEY` with the driver error as cause; a refused argument gives `INVALID_ARGUMENT`; an undecodable stored
document gives `DECODE`; a closed connection gives `DATABASE`. The contract (U1) gets an `"error"` field for the
duplicate key case.

**Decisions.**
- D-U3a. Names of the kinds and of the class (keep `GLDbException`, `GLDbError`, or one name everywhere).
- D-U3b. Does `fromStore` / `toStore` on a store class (no client, no database) also raise `DECODE` / `INVALID_ARGUMENT`,
  or only the client does? Recommended: both, they are the same refusals.
- D-U3c. This changes the public API before the release. Recommended: do it now, as the review says.

---

## Order and cost

1. **U1** first: it is the net that would have caught round 5. Cost: five new test files, one helper, `Makefile` and
   `tests.json` entries.
2. **U2** step 0 probe, then the IR rewrite and the six integration tests.
3. **U3** last: it touches every runtime. U1's contract gets the error case once it is in.

Docs and changelog with each task: `site/docs-src/data-layer.md` (native literals; errors), `CHANGELOG.md`, and the
README of `data_integration_tests` (command contract no longer "checked once the runtime binds them").

**Not covered.** Swift has no MongoDB suite: U1 and U3 do not reach it. TypeScript's 2^53 limit stays a language rule.
Dart's `skip: 0` workaround stays an adapter detail.
