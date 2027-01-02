# Data layer integration tests

Plan: `../plans/data-layer-mongo.md`. Needs Docker, a JDK, Maven and the toolchain of each language.

```bash
make store          # toStore / fromStore in all seven languages on fixtures/store_cases.json, no database
make store-mongo    # the same on those documents as a real MongoDB returns them
make store-go       # one language (java, kotlin, dart, typescript, python, swift, go)
make java           # the command contract against MongoDB, plus the Java store suite
make kotlin         # the generated Kotlin client (coroutine driver) against MongoDB
make typescript     # the generated TypeScript client (mongodb driver) against MongoDB
make python         # the generated Python client (pymongo) against MongoDB
make go             # the generated Go client (mongo-go-driver v2) against MongoDB
make dart           # the generated Dart client (mongo_dart, a community driver) against MongoDB
make ci             # java, kotlin, typescript, python, go, dart and store-mongo
```

CI runs them in `.github/workflows/data-layer.yml` (Swift on macOS, without MongoDB). `DART` (default `fvm dart`)
sets the Dart command.

`MONGO_PORT` (default 27917) and `MONGO_IMAGE` (default `mongo:7`) can be overridden. TypeScript uses
`NODE_BIN` (default `/opt/homebrew/bin`, Node 18 or later). The Swift suite is a plain executable, so Xcode is not needed.

| Path | Content |
|---|---|
| `schema/store.graphql` | The schema every language generates its store classes from |
| `fixtures/store_cases.json` | Documents shared by every language |
| `<language>/` | Its `config.json` (`mongodbConfig` only) and suite; generated code is not committed |
| `fixtures/store_nulls_cases.json`, `<language>/nulls_config.json` | `mongodbConfig.includeNulls: true` over a top-level `false`: `toStore` writes the nulls `toJson` leaves out, compared exactly |
| `schema/users.graphql`, `cases/binder_cases.json` | The command contract (below) |
| `schema/engine.graphql` | Generated and hand-written resolvers together (the resolution engine), all but Swift |

## Store cases

Values are Extended JSON (`$glOid`, `$glDate`, `$glDecimal`), as an adapter passes them.

- `cases`: `fromStore(store)` must write back `store` (or `toStore` when given), have `json` as its `toJson`, and survive
  a second pass through both pairs. A missing key equals a null one.
- `invalid`: `fromStore` must raise the language's `GLDbException` (`GLDbError` in Go) of kind `DECODE`, also on an enum
  value the schema does not declare. Any other error, a raw `TypeError` or `ValidationError` included, fails the test.
- `unwritable`: `fromJson(json)` reads an unknown enum value as the fallback; `toStore` must raise `GLDbException` of kind
  `INVALID_ARGUMENT`. A case with
  `"fromJsonMayRefuse": true` may also fail in `fromJson`, where the language's own type cannot hold the value (a Java `int`).
- `writable`: the edges of the rules (34-digit decimals, exponent limits, leap days, offsets, 0001 and 9999): `fromJson(json)`
  then `toStore` must succeed.

`store-mongo` inserts every `cases` document, reads it back and writes `fixtures/.from_mongo.json`. The `invalid`
documents are not sent to the database. Dates in the fixtures are written as MongoDB returns them (no `.000`, after
1970), decimals in its canonical form, and longs stay within 2^53 - 1.

## Command contract

`plan` + `vars` must bind to `command`; running `command` on the `seed` data must give `result` (`"*"` = any value) and,
when present, leave the collection as `after`. `vars` are already in store shape.

Every language but Swift runs the cases twice: `plan` + `vars` bound by its own `GLDbBinder` must equal `command`, and
`command` run through its **generated** `GLMongoAdapter` must give `result` and `after`. Java also runs them through the
hand-written `OracleAdapter`. Numbers compare by value; the table says `2`, a driver returns an int, a long or a double.
A case may carry `"types": {"<collection>": {"<path>": "<$type>"}}`: no document may hold that path with another BSON
type, which is how the 32-bit against 64-bit bug is caught. A decimal keeps its trailing zeros in every language but Dart
(`Decimal` of the `decimal` package has no scale), so the cases use `1.25`.

A case may also carry `"error": "<KIND>"` instead of `result`: running `command` must raise the language's `GLDbException`
(`GLDbError` in Go) of that kind (`inserting an existing id is a duplicate key`).

A native command is a case whose `plan` and `command` are `{"native": <the raw MongoDB command>}`, the form the generated
client hands to its adapter: an update with `upsert`, a pipeline update, a delete with `limit` 0 and 1, a `findAndModify`,
an aggregate, and the errors a native write raises (`DUPLICATE_KEY` through an upsert, `DATABASE` through a bad `$inc`).

## Errors

Every refusal and failure is one type with a kind: `INVALID_ARGUMENT` (refused before the database, in `toStore` too),
`DECODE` (a stored document or value cannot be read, in `fromStore` too), `DUPLICATE_KEY` and `DATABASE` (both from an
adapter, with the driver error as the cause). Each of the six languages has an `errors` suite (`test_errors.py`,
`errors.test.ts`, `errors_test.go`, `errors_test.dart`, `ErrorsTest.java`, `ErrorsTest.kt`) with one test per kind. The
"refused by the generated code, not by the server" helpers of the hardening and edge-case suites also fail on a
`DATABASE` or `DUPLICATE_KEY` kind. In Python, TypeScript, Go and Dart the `complex` and `users` clients each have their
own error class, so a test catches the class of the client it called. Swift's store throws `GLDbException` with a kind too
(`GraphLinkDecodeError` is its alias for a decode error).

