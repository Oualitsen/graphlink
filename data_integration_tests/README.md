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
| `schema/users.graphql`, `cases/binder_cases.json` | The command contract (below) |
| `schema/engine.graphql` | Generated and hand-written resolvers together (the resolution engine), all but Swift |

## Store cases

Values are Extended JSON (`$oid`, `$date`, `$numberDecimal`), as an adapter passes them.

- `cases`: `fromStore(store)` must write back `store` (or `toStore` when given), have `json` as its `toJson`, and survive
  a second pass through both pairs. A missing key equals a null one.
- `invalid`: `fromStore` must fail, also on an enum value the schema does not declare.
- `unwritable`: `fromJson(json)` reads an unknown enum value as the fallback; `toStore` must fail on it.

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
