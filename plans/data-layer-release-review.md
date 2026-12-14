# Data layer: release review (2026-12-13)

Goal: one release strong enough for production. The same probes were written for the six languages that run against
MongoDB (Swift has no MongoDB suite). Each failing test is a bug or a missing guard. Fix the generator and the test turns
green. Do not change the test, except where a decision below says so.

Round 1 (below "Round 1") is fixed: every language's full suite passed before round 2 started. Rounds 2 to 19 are fixed too.

# Round 20 (native writes on scalars with a stored type)

Run on `main` with round 19 (#682) merged. Plan: `plans/data-layer-round20.md`.

## What was done

On a throwaway MongoDB 7 (removed afterwards), round 19's tag followed into every write path of a `Millis` / `Seconds`
field (`"db": {"store": "long"}`):
- Declared patch with operators (`inc`, `max`, ...): tagged `GLStore.wide`. Clean.
- Native write with a `$gl` argument typed `Millis`: long in Python, TypeScript, Go, Dart (run). Clean.
- Native write with number literals: the BSON type read with `$type` in Python, TypeScript, Go, Dart (run); Java and
  Kotlin read from the generated constants.
- Native literals of the wrong type on `Millis`, `BigDecimal` (`decimal`) and `Ref` (`objectId`) fields: generated, run
  (Python), then the collection read back.

## Findings

| # | Finding | Severity |
|---|---|---|
| R20-1 | A native number literal on a scalar stored as a number is not tagged: `86400` stored as int32 in all six (Java and Kotlin read, not run), `1734180000000` as a double in TypeScript | Medium |
| R20-2 | A native write accepts any literal on a scalar with a `db.store` or a `BigDecimal` (`"abc"`, `true`, `1.5`, a `$date`); no read decodes the document afterwards | Medium |
| L20-1 | Native `$inc` / `$mul` refused on a scalar stored as a number or a decimal, which the declared patch allows | Low |

One cause: `gl_grammar_native_write_types_extension.dart` classifies fields by GraphQL type name instead of `storeTagOf`.

## Decisions to take

D1: a bare number on a decimal field in a native write. Recommendation: refuse, ask for `$numberDecimal`.

## GA rule

**Not met**: R20-1 and R20-2 are Medium. A round after their fix is needed.

# Round 19 (scalars stored as numbers)

Run on `main` with round 18 (#681) merged. Plan: `plans/data-layer-round19.md`.

## What was done

On a throwaway MongoDB 7 (removed afterwards), an entity with `stamp: Millis!` and `secs: Seconds!` mapped as in the
aggregate configs (`"db": {"store": "long", "epoch": "millis" | "seconds"}`):
- The same update written through the generated client of each of the six languages, then the BSON type read with
  `$type`.
- `find`, a day cut (`trunc: DAY`) on millis and on seconds, and a month part, on each language's document and on
  documents seeded as int32 (small and negative) and as long.

## Findings

| # | Finding | Severity |
|---|---|---|
| R19-1 | A scalar stored as `long` (also `int`, `double`) is written raw: stored as long (Go, Java, Kotlin), int32 for small values (Python, Dart), double or int32 (TypeScript). `_tagsByStore` has no numeric entry | Medium |
| L19-1 | Epoch day cuts pass the field to `$toDate`, refused by MongoDB for an int32 (`DATABASE`) | Low |

## GA rule

**Not met**: R19-1 is Medium. A round after its fix is needed.

# Round 18 (data behaviour)

Run on `main` with round 17 (#680) merged. Plan: `plans/data-layer-round18.md`.

## What was done

On a throwaway MongoDB 7 (removed afterwards):
- **`isNull` in element edits** (the R10 `$not` form in array filters): `nights: {isNull: true}` finds a null and a
  missing value; `nights: {ne: 2, isNull: false}` changes every stay but the one with 2; a nested edit
  (`guests` inside `stays`) with `age: {isNull: true}` changes only that guest and leaves stays without guests alone.
  Python client.
- **Objects stored as columns**: an upsert of an entity whose required object is stored as columns (`ward_c`,
  `ward_floor`, `ward_bed_number`, `rn_name`) inserts a document that reads back; a replace removes the columns the new
  value lacks; an omitted optional object is left as is. Python client.
- **Numbers and dates written by another app**: 16 BSON variants (an `Int` stored as int64, `42.0`, decimal; a `Long`
  as int32, `5.0`, decimal; a `Float` as int32, int64, decimal; a decimal as int32, int64, double; a `DateTime` as
  epoch milliseconds and as text; a `Boolean` as `1`) read through the real adapter in all six languages (Java and
  Kotlin compiled and run, Go, Dart, Python, TypeScript). The six agree on every case and match the docs.
- **`fromStore` on tagged Extended JSON**: 12 cross-tag cases through the store fixture in Python, Go, TypeScript, Dart
  and Swift (Java and Kotlin read, not run), and `fromStore(toStore(x))` in TypeScript.

## Findings

| # | Finding | Severity |
|---|---|---|
| R18-1 | TypeScript `fromStore` refuses its own `toStore` output for every `Long` (`{"$numberLong": "5"}`: "5 is beyond 2^53") | Medium |
| L18-1 | `fromStore` refuses a number tagged with another number type (`{"$numberLong": "42"}` for an `Int`), accepted untagged and through the adapters. All seven | Low |
| L18-2 | Text in a number field: `Expected an integer, got 42` does not show it is text (Dart) | Low |

## Decisions taken

Numbers are read by value whatever their tag; limits from the declared GraphQL type (an `Int` is 32 bits in every
language); no wrapper type, no strict read mode. Writes unchanged.

## GA rule

**Not met**: R18-1 is Medium. A round after its fix is needed.

# Round 17 (aggregations, resolved fields, Swift, Kotlin compiled; one naming rule)

Implementation plan: `plans/data-layer-round17.md`. Round 16 (#679) is merged.

## What was done

- Aggregation result fields and arguments named like generated locals; resolved fields named `keys`, `context`,
  `found`, `result`, `below` on every resolver kind; built in Java, Go, TypeScript, Dart and Kotlin, imported in Python.
- Swift store with round 16's field and enum names: `swift build` and run, clean.
- Kotlin compiled with Gradle for every name probe of rounds 16 and 17 (it was only read before): clean.
- Counted how the data serializers spell their reserved names: string literals everywhere, no shared constants.

## Findings

| # | Finding | Severity |
|---|---|---|
| R17-1 | Go: a composite resolution key whose field is named `document`, `found` or `err` does not build (the key extractor names its locals after the key fields) | Medium |
| R17-2 | Root cause of R15-1, R16-1, R17-1: reserved names are ad hoc string literals in the data serializers (about 560 uses), not the `*_client_vars.dart` constants, and the reserved-locals test lists names already hit instead of checking the rule | Medium |

The plan replaces the per-name patches with one rule (reserved constants, `codeName` parameters, qualified access),
a positive test on a hostile schema, and the rule in `CLAUDE.md`.

## Decisions to take

None.

## GA rule

Not met: R17-1 and R17-2 are Medium. Round 18 goes back to data behaviour.

# Round 16 (names in types, enums and every operation shape)

Implementation plan: `plans/data-layer-round16.md`. Round 15 (#678) is merged.

## What was done

- Fields named like generated locals (20 names) in an entity, its input, filter and patch: round-tripped in Dart and
  Python, built in Go, Java, TypeScript. Clean.
- Enum values that are keywords (`class`, `default`, `in`, `None`, `self`, `this`, `var`, `func`, `type`, `struct`,
  `when`, `object`, `is`): stored under the GraphQL name in all six. Clean.
- Keyword arguments (`this`, `self`) after round 15: renamed and bound to their slot. Clean.
- Every plain local of the generated operations listed; entity operations (10 shapes, 22 names) and native operations
  (9 shapes, 21 names) built or run in all six.

## Findings

| # | Finding | Severity |
|---|---|---|
| R16-1 | Native operations still write plain locals: an argument named `document`, `found`, `e0` or `decoded` does not build in Java (7 shapes), TypeScript and Dart (`findAndModify`, `document`) | Medium |

Test gap: round 15's test covers two names on one shape (T1).

## Decisions to take

None.

## GA rule

Not met: R16-1 is Medium.

# Round 15 (literal edges, generated names)

Implementation plan: `plans/data-layer-round15.md`. Round 14 (#677) is merged.

## What was done

- Native literals at the edges (64-bit and 32-bit limits, the largest double, `1e21`, `-1e-7`, control characters,
  `"""`, backslashes, `$`) generated in all six; Java, Go, Dart built, Kotlin checked with `kotlinc`.
- Operation arguments named like the generated locals or a keyword (17 names, native and entity operations) generated
  in all six; compiled (Java, Go, TypeScript, Dart), run (Python), read (Kotlin).

## Findings

| # | Finding | Severity |
|---|---|---|
| R15-1 | An argument named like a generated local (`variables`, `result`, `c`, `ctx`, `err`, `documents`, `adapter`, `found`) or a keyword (`this`, Python `self`) breaks the client: no build in Go, Java, TypeScript, Dart; `variables` sends the wrong value in Python, Dart, Kotlin | Medium |
| L15-1 | Kotlin: the literal `-9223372036854775808` in a native command does not compile | Low |

Test gap: no test names an argument like generated code (T1).

## Decisions to take

None.

## GA rule

Not met: R15-1 is Medium.

# Round 14 (literals, operation shapes, other adapters)

Implementation plan: `plans/data-layer-round14.md`. Round 13 (#676) is merged.

## What was done

- Go, Java and Kotlin adapters read for the R12/R13 pattern (a server error turned into an answer): none; Go checks
  every driver error, the Java and Kotlin drivers throw.
- A native command with tricky literals (escapes, unicode, `$`, `-0.0`, exponents, 32-bit, 53-bit and 64-bit integers)
  generated in all six; Java compiled with `javac`.
- Operation shapes: aliases (refused), fragments and inline fragments (right projection), unions and interfaces in an
  entity (refused), an empty batch insert (returns `[]` without the database in all six), a required resolved field
  without a value (already tested).

## Findings

| # | Finding | Severity |
|---|---|---|
| R14-1 | Java: an integer literal beyond 32 bits in a native command is written without `L`; the generated client does not compile | Medium |
| L14-1 | TypeScript: an integer literal beyond 2^53 in a native command is rounded with no error (the documented `Long` limit, met in a literal) | Low |

Also seen, outside the data layer: an alias on an object field (`where: address { city }`) is refused by the shared
fragment pass with a stack trace, before the data layer's own "aliases are not supported" message. Low.

Test gap: no native command holds an integer beyond 32 bits (T1).

## Decisions to take

None.

## GA rule

Not met: R14-1 is Medium.

# Round 13 (server errors on every operation)

Implementation plan: `plans/data-layer-round13.md`. Round 12 (#675) is merged.

## What was done

- Every entity operation of `users` and native `count`, `distinct` and `aggregate` sent a filter the server refuses
  (`regex: "("`) on a throwaway MongoDB 7 (removed afterwards): all in Dart, `countUsers` in Python and TypeScript.
- Listed every `mongo_dart` call in the Dart adapter template and which ones check the server's answer.

## Findings

| # | Finding | Severity |
|---|---|---|
| R13-1 | Dart: a `count` (entity or native) or a native `distinct` the server refuses returns `0` / `[]` instead of throwing (`modernCount` / `modernDistinct` do not throw on `ok: 0`) | Medium |

Test gap: no test sends a refused command to a read (T1).

## Decisions to take

None.

## GA rule

Not met: R13-1 is Medium.

# Round 12 (on top of round 10)

Implementation plan: `plans/data-layer-round12.md`. Round 10 (#674) is merged; round 11 ran without it, so this round
counts for the GA rule.

## What was done

- Regenerated every client in all six languages; the new `isNull` form (`$not`) is the same in all six and does not
  disturb the code that reads filters (empty-filter guard, upsert guard, element filters).
- Error mapping: refused writes of every kind against a throwaway MongoDB 7 with a unique index, generated Dart and
  Python clients (removed afterwards).

## Findings

| # | Finding | Severity |
|---|---|---|
| R12-1 | Dart: a `findOneAndUpdate` or `findOneAndDelete` refused by the server (duplicate key, update error) returns `null` instead of throwing; the native `findAndModify` path already checks it | Medium |

Test gap: `DUPLICATE_KEY` is tested on an insert only (T1).

## Decisions to take

None.

## GA rule

Not met: R12-1 is Medium.

# Round 11 (writes, upserts, element edits, aggregations)

Run on `main` at round 9 (#673), with round 10 (R10-1, `isNull`) planned but not merged; filters were round 10's scope.

## What was done

- Patches and update operators (`inc`, `mul`, `min`, `max`, `unset`, `setOnInsert`, list operators, custom scalars such as
  `Cents`) compared in the generated clients; refusals run through the generated Python client with a recording adapter.
- Upsert guard: generated test schemas with required embedded objects, merge patches and embedded filters.
- Element edits (array filters, the "matches every element" check), the empty-filter guard on deletes, sorts on
  renamed fields, `findOneAndUpdate` in the six adapters, native argument conversion and slot dropping.
- Aggregations: 20 wrong result types, nullability cases and shapes run through the IR.
- Stored-name clashes (two fields renamed to one name, a rename onto another field or onto `_id`).

No problem in any of these: `setOnInsert` outside an upsert is refused, an upsert that could insert a document without a
required embedded object is refused at generation, every adapter returns the document after `findOneAndUpdate`,
the aggregation result rules refuse every wrong type tried, and clashing stored names are refused.

## Findings

| # | Finding | Severity |
|---|---|---|
| L11-1 | A list whose elements may be null (`nicknames: [String]!`) gets the update type of `[String!]`: `push`, `pushAll`, `pull` and `pullAll` cannot add or remove a null element (refused by the type). `set` of the whole list still works | Low |

## Decisions to take

None. L11-1 can wait.

## GA rule

Not met yet. Round 11 found only a Low issue, but it ran without the R10-1 fix. GA needs R10-1 merged, then one more round on top of it that finds only Low issues.

# Round 10 (filters built at run time)

Implementation plan: `plans/data-layer-round10.md`. Round 9 (#673) is merged. Filters are built by each language's
generated `toStore()`, not from a shared template; this round compared what they send.

## What was done

- Generated every client in all six languages and compared the filter `toStore()` code operator by operator; ran the
  suspect filters through the generated Python client.
- Checked the current and the proposed `isNull` forms on a throwaway MongoDB 7 (removed afterwards).
- Also checked, no problem: stored names with `.`, `$`, quotes or control characters are refused at generation;
  `upsertedId` is read per id type; an empty `in` list matches nothing and is tested in all six.

## Findings

| # | Finding | Severity |
|---|---|---|
| R10-1 | `isNull` is written into the same `$eq` / `$ne` key as `eq` / `ne` and replaces them (all six): `{ne: "bob", isNull: false}` sends `{"$ne": null}`, so reads return bob and updates and deletes change him too | High |

Test gap: no test combines `isNull` with `eq` or `ne` (T1).

## Decisions to take

None.

## GA rule

Not met: R10-1 is High.

# Round 9 (stored values read outside `fromStore`)

Implementation plan: `plans/data-layer-round9.md`. Round 8 (#672) is merged. Round 8 checks every `fromStore`; this
round looked for stored values the generated code reads without it.

## What was done

- Generated every client in all six languages and searched the read paths that do not go through `fromStore`.
- Added two operations in a scratch copy, ran a resolved field with a wrongly typed key against a throwaway MongoDB 7
  in all six, and ran `distinct` reads (enum and `String`) through a fake adapter in all six (nothing added to the repo).

## Findings

| # | Finding | Severity |
|---|---|---|
| R9-1 | The key of a resolved field stored with the wrong type (an ObjectId, a number, a document): raw `ClassCastException` (Java, Kotlin), raw `TypeError` (Dart, Python), a plain Go `error`, `INVALID_ARGUMENT` (TypeScript, Python for a number); no `DECODE`, no field named | Medium |
| R9-2 | A `distinct` value of the wrong type or `null`: for a `[String!]!` Python and TypeScript return the wrong values silently, Java returns a `null`, Java, Kotlin and Dart raise raw cast errors, Go a plain `error`; no language gives `DECODE` | Medium |

Test gaps: no test reads a wrongly typed resolved key (T1) or `distinct` value (T2).

## Decisions to take

None.

## GA rule

Not met: R9-1 and R9-2 are Medium.

## Checked, no problem

- Aggregate results go through the generated `fromStore`. The child rows of a reverse resolved field come from a `$in`
  on the right type.

# Round 8 (what the tests missed)

Implementation plan: `plans/data-layer-round8.md`. Round 7 (#671) is merged. This round looked at the tests: what they
check, what they let through, and what a round-7 rule left untested.

## What was done

- Regenerated the store output of all seven languages in a scratch copy and ran the store fixture through harnesses
  that print the error type and kind of every `invalid` and `unwritable` case (nothing added to the repo).
- Ran 33 wrong-type documents and 31 valid and 37 invalid edge values of the decimal and date rules through all seven; ran the same edge values through the IR literal check.
- Read the round-7 tests of the six languages against the plan.

## Findings

| # | Finding | Severity |
|---|---|---|
| R8-1 | A stored value of the wrong JSON type: raw `TypeError` in TypeScript (any non-list where a list goes), raw pydantic `ValidationError` in Python (string, ID and string-list fields), also through the client; `DECODE` in the other five | Medium |
| R8-2 | Kotlin stores an unknown enum value with a raw `IllegalArgumentException`; `INVALID_ARGUMENT` in the other six | Medium |
| R8-3 | A date in year 0000, or moved out of 0001 to 9999 by its offset, passes the rule and the IR, then fails in the Python adapter only | Low |

Test gaps: the store runners accept any exception (T1, all seven); one list field has a wrong-type case (T2); two
edge-case tests still accept two outcomes (T3); the edges of the round-7 rules are not locked (T4); Swift's `real` and
`wide` checks have no test (T5).

## Decisions to take

None: each fix is the recommended one in the plan.

## GA rule

Not met: R8-1 and R8-2 are Medium.

## Checked, no problem

- All seven agree on every edge value of the decimal and date rules, and the IR literal check agrees with them.
- The number tags the IR accepts in a native command are parsed by every adapter.
- The round-7 native null tests check a stored `null`, not a missing key. No test is skipped in any language.

# Round 7 (hardening and cross-language unification)

Implementation plan: `plans/data-layer-round7.md`. Round 6 (#669) is merged. This round looked for inputs that behave
differently from one language to another, and for bugs missed or created by earlier rounds.

## What was done

- Generated the seven test clients in all six languages and compared the runtimes (store, binder, adapters) and the
  command templates side by side.
- Ran 50 edge documents through `fromStore` in all seven languages with a probe fixture (`FIXTURES=...`, nothing added
  to the repo).
- Tested each driver's date parser and Decimal128 conversion directly. Ran throwaway generated Python and TypeScript
  clients against MongoDB 7 (removed afterwards). Probed native writes by generation, and checked results in `mongosh`.
- No test was added to the repo: the plan names each test.

## Findings

| # | Finding | Severity |
|---|---|---|
| R7-1 | A literal `null` in a native command is dropped by the binder in all six: `{"status": "A", "deletedAt": null}` deleted a document already marked deleted, `{"deletedAt": null}` returns every document, `$set: {"nick": null}` does nothing, a `$match` stage vanishes | High |
| R7-2 | A decimal beyond Decimal128 (35 digits, `1e7000`): Dart stores `0` or a wrong number without error, Python raises a raw `decimal.Inexact`, the others `INVALID_ARGUMENT` | Medium |
| R7-3 | Dates: lowercase `t`/`z` stored by three languages, refused or raw errors in the others; the native literal check accepts February 30 (TypeScript and Dart run it as March 2); `{"$date": {"$numberLong": ...}}` passes generation and fails in all six | Medium |
| R7-4 | Java, Kotlin, TypeScript and Python adapters let some failures escape without a kind (`ValueError`, `ClassCastException`, `TypeError`, ...); Go and Dart wrap every one | Medium |
| R7-5 | Reads differ: an `Int` beyond 32 bits is read by 5 of 7 (docs say refused), a decimal stored as a double is refused by Go and Swift (D5 says read), Python reads a `Long` beyond 64 bits, Swift reads NaN | Medium |
| R7-6 | Swift's store got the round-6 tags without the checks: `{"$numberInt": "3000000000"}`, `{"$numberDouble": "nan"}`, unchecked ids, dates and decimals | Medium |
| R7-7 | TypeScript cannot read a `Long` beyond 2^53 written by the others (documented) | Low |
| R7-8 | A `Birthday` stored at another time of day reads as its UTC date, a day early east of UTC (all seven) | Low |
| R7-9 | `make store-typescript` runs the shell's `npm` on macOS make 3.81 and rewrote `package-lock.json` (restored) | Low |

## Decisions to take

- R7-1 decided: a `null` written in a native command is kept and sent with MongoDB's meaning (filters and updates); only a slot bound to null is removed. No `$glIsNull`.
- D15 decided: Dart keeps the scale of a decimal (its own Decimal128 encoder, `12.50` stays `12.50` both ways).
- D16 decided: a date with a lowercase `t` or `z` is refused (`INVALID_ARGUMENT`), in the store and in native literals.
- D17 decided: Swift's store throws `GLDbException` with kinds like the six (implemented in #671).
- D19 decided: TypeScript keeps `number` for `Long`; the 2^53 limit is documented (unification is about the generator, not a language's types).

## GA rule

Not met: R7-1 is High and R7-2 to R7-6 are Medium.

## Checked, no problem

- Command templates are identical in all six languages (rendered once from the IR).
- The date text of a read, `matchesAll`, `requireFilter`, `requireUpdate`, read options and `limit(0)` are the same in
  all six.
- Every language refuses a null in a non-null list, an unknown enum, the wrong JSON type and a missing required field on
  read.
- D12, D9 and the upsert checks refuse `$min`, `$max`, `$currentDate`, `$push`, `$addToSet`, `$replaceWith`, `$unset` of
  a required field and `$set: null` on one.

# Round 6 (hardening)

Implementation plan: `plans/data-layer-round6.md`. Round 5 (#659), the Long tag (#660, #661) and the unification
U1 to U3 (#663, #664) are merged. This round probes what came after round 5.

## What was done

- Probes by generation (scratch schemas), reading the generated TypeScript, `mongosh` on MongoDB 7, and short
  throwaway runs of the generated TypeScript and Python clients (removed afterwards). No test was added to the repo:
  the plan names each test.
- `make parity` passes.

## Findings

| # | Finding | Severity |
|---|---|---|
| R6-1 | A native write on a dotted path (`stats.hits`, `items.3`, `items.2.sku`, `$rename` into `stats.label`) creates a partial embedded object, a list padded with null, or an object in place of a list: no read can decode the document | High |
| R6-2 | TypeScript stores a whole-number `Float` (`ratio: 2`) as int32 (measured); a native whole literal or `Int` argument on a `Float` field does the same in every language | Medium |
| R6-3 | An `Int` argument written to a `Long` field is bound as int32; a `Long` literal in an upsert filter is copied untagged into the inserted document | Medium |
| R6-4 | Kotlin's `require(...)` (native write guards, `GLUpdate`), Java/Kotlin "more than one result" (`IllegalStateException`) and Python's Long beyond 64 bits (`OverflowError`) escape `GLDbException` | Medium |
| R6-5 | `$date`, `$oid`, `$numberDecimal` contents in a native command are not checked; TypeScript stores a bad `$date` as 1970-01-01 | Low |

Missed tests: the command contract has no native command (T1); each error kind is tested through one path only (T2);
no test writes a whole-number Float (T3).

R6-2 decided: every Int, Long and Float is tagged (`$numberInt`, `$numberLong`, `$numberDouble`) in every language;
the store refuses an Int outside 32 bits. R6-5 decided: check tag formats of hand-written literals at generation.
Decisions: D12 decided (a): refuse a dotted write through a nullable embedded object, D13 decided (a): bind a slot with the target field's tag, D14 decided (a): "more than one result" is `DECODE`. Q1 decided: the Long overflow test calls `GLStore.wide` with 2^63 in all six languages.

## Checked, no problem

- `$numberLong` text out of range or not a number: refused at generation.
- `$unset` of a required embedded member (`stats.label`), in an update and in a pipeline: refused.
- `$push` with `$position` beyond the end: MongoDB appends, no padding.
- Native update and findAndModify write errors are mapped to a kind in every adapter (Dart checks `hasWriteErrors` and
  the findAndModify response).
- Python stores a whole-number `Float` as double.
- `make parity`: ok.

# Round 5 (hardening)

Implementation plan: `plans/data-layer-round5.md`. Round 4 is merged (#655).

## What was added

- **Test**, in all six languages and `tests.json` (`make parity` passes for it): "a small Long is stored as a 64-bit
  integer" (`edge-cases`). It writes `hits: 5` with `createCounter` and `hits: 7` with `saveCounter`, then counts
  `{ hits: { $type: "long" } }`.
- Probes by generation (scratch schemas), reading the generated TypeScript, and `mongosh`. Most findings are
  generation-time rules, so the plan gives them IR tests.

| Test | Java | Kotlin | TS | Python | Go | Dart |
|---|---|---|---|---|---|---|
| A small Long is stored as a 64-bit integer | ok | ok | ok | R5-3 | ok | R5-3 |

Every other test passed in all six languages. `make parity` fails only on the old `command-contract` item.

## Findings

- **R5-1.** The round 4 write check ignores nullability one level down. A pushed input with a nullable field writes an
  element without a required field, and a `[String]` argument stores `null` in a `[String!]` list.
- **R5-2.** A pipeline update with `$project` removes required fields, and `$unset` of `items.0` leaves `null` in a
  list of non-null elements.
- **R5-3.** Python and Dart store a `Long` that fits 32 bits as int32. The other four store int64.
- **R5-4 (decision D11).** An upsert with an element edit fails with a raw MongoDB error whenever it would insert,
  including a document without the optional list (D10 guard).
- **R5-5.** Update operators the check does not know pass unchecked (`$currentDate` into a `String`, `$rename` into
  another type). An enum literal that is not a value and a string in a `DateTime` are accepted.

## Checked, no problem

- A nullable slot into a required field at the top level: the binder drops a null slot, nothing is written.
- `Long` arguments of native commands are tagged (`GLStore.wide`) in TypeScript.
- `$replaceWith` / `$replaceRoot` / replacement documents in native updates are refused.
- Element edits with an inner optional list get the array-filter guard.
- An `Int` beyond 32 bits: covered by "an int beyond 32 bits reads exactly or names the field".

# Round 4 (hardening)

Implementation plan: `plans/data-layer-round4.md`. Round 3 is fixed (#654): all six full suites passed before this round.

## What was added

- **Schema.** `schema/native_writes.graphql` gained `setFirstItem(id, item: OrderItemInput!)`, which writes
  `items.0.s`, `qty`, `addedAt` and `note.t` from dotted slots (`item.sku`, `item.note.text`, ...).
- **Tests**, in all six languages and `tests.json` (`make parity` passes for them):
  1. "a dotted argument reads a renamed input field" (`native-writes`)
  2. "a Long is stored as a 64-bit integer" (`edge-cases`; TypeScript also checks that `2 ** 53` and `1e20` are refused)
- Probes run by generation (scratch schemas) and in `mongosh`. Their findings are generation-time rules, so the plan
  gives them IR tests.

| Test | Java | Kotlin | TS | Python | Go | Dart |
|---|---|---|---|---|---|---|
| A dotted argument reads a renamed input field | R4-3 | R4-3 | R4-3 | R4-3 | R4-3 | R4-3 |
| A Long is stored as a 64-bit integer | ok | ok | R4-5 | ok | ok | ok |

Full suites: one failure in each of Java (of 254), Kotlin (233), Python (182), Go and Dart; two in TypeScript (of 233).
All of them are the new tests.

## Findings

- **R4-1 (security).** A slot is accepted where MongoDB runs JavaScript: `$where`, `$function.body`, `$accumulator`.
  The caller's text runs on the server. Found by generation.
- **R4-2 (security).** A slot is accepted where MongoDB reads a name: `distinct.key` (any field, e.g. a password
  hash), `$lookup.from` / `$unionWith.coll` (any collection), `$unwind`, `$count`, `$unset`. Found by generation.
- **R4-3 (silent data loss).** A dotted slot looks up GraphQL names in the stored form of the input:
  `item.sku` with `sku @glField(name: "s")` is never written, and the rest of the update goes through. A path to a
  missing field, or through a scalar or a list, is accepted and is null at runtime.
- **R4-4 (D9 to decide).** A native write can `$unset`, `$rename` or null a required field, write `5` into a
  `String`, or bind a `String` argument into a `Float` field. Each leaves documents no read can decode. An upsert
  whose update unsets a field its query sets passes the D7 check.
- **R4-5 (TypeScript).** A `Long` is stored as a double (`js-bson` writes non-int32 numbers as doubles), `2 ** 53` is
  accepted though it has already lost digits, and `1e20` is accepted and then cannot be read by TypeScript, Java or
  Kotlin.
- **R4-6 (D10 to decide).** An element edit on an optional list fails when one matched document has no list.
  Checked in `mongosh`: `updateMany` changed the first document, then failed, and the third document was not changed.
- **Nits.** The native upsert check refuses `"$set": {"$gl": "input"}` and ignores `$and` equalities (false
  refusals). The TypeScript error for an int64 beyond 2^53 says `expected integer, got object`.
- **Checked, no problem:**
  - A native command on another collection is refused.
  - An unsupported key (`collation`) is refused rather than dropped.
  - Element filters on decimals, and with `not`, `in`, `and` and `isNull`, match the right elements.
  - A patch that changes a path twice is refused.
  - Java and Kotlin read a whole double in a `Long`.

## Suggestions

- **Run the binder cases in all six languages.** R4-3 lived in the binder. `cases/binder_cases.json` runs in Java
  only (the open `command-contract` parity item). One shared table of bind cases (slot, variables, expected command)
  would have caught it in every language.
- **Design point B (a context on the adapter) matters more now.** A timeout per call is the only defence against a
  slow `$regex`, or a slow native query written in the schema.

# Round 3

Implementation plan: `plans/data-layer-round3.md`.

Round 2 is fixed: before this round, all six full suites passed, the 16 `edge-cases` probes included.

## What was added

- **Schema.** `schema/native.graphql` gained six native queries, one per stage that can hold an argument:
  `echoFacet` (`$facet`), `echoLookup` (`$lookup.let`), `echoWindow` (`$setWindowFields`), `echoUnion` (`$unionWith`),
  `countBy` (`$sortByCount`), `amountBuckets` (`$bucket.boundaries`), with the result types `Echo`, `EchoFacet`,
  `EchoLookup`, `CountOf`, `BucketOf`.
- **Tests.** Four tests appended to the `edge-cases` suite in all six languages, and to `tests.json`
  (`make parity` passes for them):
  1. a string argument of any aggregation stage is a literal
  2. a list argument is the boundaries of a bucket stage
  3. an Int with a fraction is refused before the database
  4. NaN and infinities are refused before the database
- Where the type of a language already rules a case out (an `Int` holding 1.5 in Java, Kotlin, Go and Dart), the test
  shows the refusal through reflection or a dynamic call, as in round 2. Go also goes through `CustomerInputFromJson`.

Full suites, with MongoDB:

| Language | Failing | Of which new |
|---|---|---|
| Java | 3 of 252 | 3 |
| Kotlin | 3 of 231 | 3 |
| TypeScript | 4 of 231 | 4 |
| Python | 3 of 180 | 3 |
| Go | 4 | 4 |
| Dart | 3 | 3 |

## Results

| Test | Java | Kotlin | TS | Python | Go | Dart |
|---|---|---|---|---|---|---|
| A string argument of any aggregation stage is a literal | R3-1 | R3-1 | R3-1 | R3-1 | R3-1 | R3-1 |
| A list argument is the boundaries of a bucket stage | R3-1 | R3-1 | R3-1 | R3-1 | R3-1 | R3-1 |
| An Int with a fraction is refused before the database | ok | ok | R3-4 | ok | R3-4 | ok |
| NaN and infinities are refused before the database | R3-5 | R3-5 | R3-5 | R3-5 | R3-5 | R3-5 |

## Findings

- **R3-1.** Arguments are still read as field paths in `$facet`, `$lookup`, `$unionWith`, `$sortByCount` and
  `$setWindowFields` (`"$status"` reads `PAID`; `"$$ROOT"` reads the whole document). And R2-1 broke `$bucket`: its
  `boundaries` slot is wrapped in `$literal`, which MongoDB refuses. A `$unset` stage in a pipeline update would break the
  same way.
- **R3-2 (D6 decided: refuse at generation time).** A null argument inside an expression list removes the element and moves the others:
  `$concat: ["$customerId", sep, "$status"]` with `sep: null` gives `c1PAID` silently, and `$subtract` is refused by the
  server. Checked with MongoDB and by generation, no suite test.
- **R3-3 (D7 decided: check at generation time).** Native upserts have no required-field check. The suite's own `saveTotals` inserts an `Order`
  without `status`, `items` and `createdAt`. Found by reading.
- **R3-4.** TypeScript stores `score: 1.5` (an `Int`) and `matrix: [[1, 2.5]]`, and then cannot read the document. Go's
  `glInt64` cuts any `float64` (`1.5` → `1`, `1e300` → the largest `int64`); it is the shared Go JSON runtime, so it
  also touches API clients that build maps without `UseNumber`.
- **R3-5 (D8 decided: refuse).** All six languages store `NaN` and the infinities in a `Float`. TypeScript then fails to read
  them with `expected number, got number`.
- **R3-6 (nit).** Every language refuses `2026-02-30T10:00:00Z` with "A date holds milliseconds at most".
- **Checked, no problem:** aggregation keys and sums through a renamed nested field (`ship.z`) and a `@glColumns` object
  (`bill_city`); sort fields and nested filters use stored names; `in` lists check dates, decimals and ids; native
  arguments check dates and ids; an `or` with an empty alternative counts as matching everything for the empty-filter guard.
- **Left alone:** `Int` beyond 32 bits written by TypeScript, Python, Go or Dart (the earlier decision: no 32-bit checks
  outside Java and Kotlin).

# Round 2

Implementation plan: `plans/data-layer-parity-and-round2.md` (same tests in every language, then these fixes).

## What was added

- **Parity.** Every language already reads the same schema files with the same config options. Tests that only some
  languages had were added to the others:
  - Java and Kotlin: "a text that is no date is refused" (`HardeningTest`).
  - Kotlin, TypeScript, Python, Go and Dart: "sends no read for no documents" (resolution engine) and "changes one
    matching element" (element edits).
  - Kotlin, Go and Dart: a second "changes 'lines' twice" case (a whole list plus an element edit). TypeScript and
    Python cannot express it: there a member is either a value or an update, never both.
  - Python: "needs every resolver" (a `None` resolver). Kotlin, TypeScript and Dart refuse it at compile time; Go is
    left out, see R2-6.
  - Left as they are: TypeScript's "refuses unknown members" (only TypeScript can pass one), and tests that one
    language merged into one test while another split them (same assertions).
- **New probes.** One file per language, the same 16 tests: `EdgeCasesTest.java`, `EdgeCasesTest.kt`,
  `edge-cases.test.ts`, `test_edge_cases.py`, `edge_cases_test.go`, `edge_cases_test.dart`. They use the users, complex
  and native-writes schemas.
- **Schema.** One operation was added to `schema/native_writes.graphql` (so every language has it): `assignWorker`, a
  pipeline update (`"u": [ { "$set": { "worker": {"$gl": "worker"} } } ]`).

Full suites, with MongoDB, after these changes:

| Language | Failing | Of which new probes |
|---|---|---|
| Java | 9 of 245 | 9 |
| Kotlin | 9 of 214 | 9 |
| TypeScript | 9 of 217 | 9 |
| Python | 7 tests (10 subtests) of 165 | 6 tests, plus `test_needs_every_resolver` |
| Go | 1 | 1 |
| Dart | 8 of 207 | 8 |

Only the new tests fail. No existing test was changed.

## Results

| Probe | Java | Kotlin | TS | Python | Go | Dart |
|---|---|---|---|---|---|---|
| Sorts by id descending across pages | ok | ok | ok | ok | ok | ok |
| An empty batch creates nothing | ok | ok | ok | ok | ok | ok |
| A malformed id in a filter is refused | ok | ok | ok | ok | ok | ok |
| A list stored as a value names the field | ok | ok | ok | ok | ok | ok |
| An upsert counts only the equalities of its filter | ok | ok | ok | ok | ok | ok |
| A long beyond 2^53 reads exactly or names the field | ok | ok | ok | ok | ok | ok |
| **A string argument of a pipeline update is a literal** | R2-1 | R2-1 | R2-1 | R2-1 | R2-1 | R2-1 |
| Impossible calendar dates are refused | R2-2 | R2-2 | R2-2 | ok | ok | R2-2 |
| A bad date in a patch is refused | R2-2 | R2-2 | R2-2 | ok | ok | R2-2 |
| Bad values in a filter are refused | R2-2 | R2-2 | R2-2 | R2-3 | ok | R2-2 |
| Bad values in a patch are refused | R2-2/3 | R2-2/3 | R2-3 | R2-3 | ok | R2-2 |
| Bad birthdays are refused | R2-3 | R2-3 | R2-3 | ok | ok | R2-3 |
| A date stored as text names the field | R2-4 | R2-4 | R2-4 | R2-4 | ok | R2-4 |
| An embedded document stored as a value names the field | ok | ok | R2-4 | R2-4 | ok | ok |
| An Int beyond 32 bits reads exactly or names the field | R2-4 | R2-4 | ok | ok | ok | ok |
| A decimal stored as a double reads or names the field | D5 | D5 | D5 | D5 | ok | D5 |

Run only the new tests, with MongoDB on port 27917:

```bash
cd data_integration_tests/java && mvn -B -q test -Dtest=EdgeCasesTest
cd data_integration_tests/kotlin && ./gradlew test -q --tests '*EdgeCasesTest'
cd data_integration_tests/typescript && npx vitest run test/edge-cases.test.ts
cd data_integration_tests/python && .venv/bin/python -m unittest tests.test_edge_cases
cd data_integration_tests/go && go test -count=1 -run 'TestEdge' ./tests/
cd data_integration_tests/dart && fvm dart test test/edge_cases_test.dart
```

## Round 2 fixes

### R2-1. A string argument of a native pipeline is evaluated (all six, the most severe)

In a pipeline update (`"u": [ ... ]`) a string that starts with `$` is a field path, and `$$` a variable. The binder
puts the argument there as is:

| Argument `worker` | Stored |
|---|---|
| `"$status"` | `"PENDING"`, the job's status |
| `"$$ROOT"` | the whole document |
| `"$$NOW"` | the current date |

A caller who passes user text can read any field of the document into another one. The same holds for every
expression place: pipeline stages other than `$match` (`$set`, `$addFields`, `$project`, `$group`, `$replaceWith`), and
`$expr` anywhere.

Fix: the IR knows where each `{"$gl": slot}` sits in the template. When the slot is in an expression place, the binder
writes `{"$literal": value}`. A slot in a query place (`find` filter, `$match` without `$expr`, `q` of an update) stays
as it is, because there a string is always a value. Test the rule on the IR first: which slots of a template are
expression slots.

### R2-2. A date is checked by its shape, not by the calendar

The runtime checks dates with a regular expression only, so `2026-02-30T10:00:00Z` passes and the next step decides:

| Language | `2026-02-30T10:00:00Z` | `2026-13-01T10:00:00Z` | `…T24:00:00Z` | `…T10:60:00Z` |
|---|---|---|---|---|
| TypeScript | stored as 2026-03-02 | stored as **1970-01-01** | stored as the next day | stored as **1970-01-01** |
| Dart | stored as 2026-03-02 | stored as 2027-01-01 | stored as the next day | stored as 11:00 |
| Java, Kotlin | `DateTimeParseException` (not the refusal type) | same | same | same |
| Python, Go | refused | refused | refused | refused |

The same holds for dates in filters (`since: {gt: ...}`) and patches. TypeScript and Dart write a different date than
the caller gave, without a word.

Fix, in `GLStore.date` of each runtime: after the regular expression, parse the text and check that year, month, day,
hour, minute and second come back unchanged (TypeScript: `Date.UTC` parts; Dart: `DateTime` parts). Java and Kotlin:
catch `DateTimeParseException` and throw `GLDbException`.

### R2-3. Birthdays (`store: "date"`) and decimals are not checked at all

`GLStore.day` adds `T00:00:00Z` and `GLStore.decimal` tags the text, without any check:

| Input | TypeScript | Dart | Java, Kotlin | Python |
|---|---|---|---|---|
| born `1990-02-30` | stored 1990-03-02 | stored 1990-03-02 | `DateTimeParseException` | refused |
| born `1990-13-01` | stored **1970-01-01** | stored 1991-01-01 | `DateTimeParseException` | refused |
| born `06/05/1990` | stored **1970-01-01** | refused | `DateTimeParseException` | refused |
| balance `abc` | refused | refused | refused, by `Decimal128.parse` in the adapter | `decimal.InvalidOperation` |

Fix: `GLStore.day` checks `YYYY-MM-DD` and the calendar, like R2-2. `GLStore.decimal` checks the text against a decimal
pattern (`^[+-]?(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?$`, or the language's decimal parser) and raises the refusal type.

### R2-4. Read errors that do not name the field

Round 1 fix 5 named the field for a wrong type. These cases still do not:

| Stored | Error today | Languages |
|---|---|---|
| `createdAt: "2026-01-01T00:00:00Z"` (text, not a date) | `Expected {"$date": string} in the stored document, got 2026-…` | Java, Kotlin, TypeScript, Python, Dart |
| `stock: 3000000000` in an `Int` | `ArithmeticException: Overflow` | Java, Kotlin |
| `address: "Paris"` (text, not a document) | TypeScript reads `{city: null, zip: null}` without an error; Python raises `AttributeError: 'str' object has no attribute 'get'` | TypeScript, Python |

Fix: run `readDate`, `readDecimal`, `readOid` and the `Int` conversion inside the existing `GLStore.field(path, ...)`
wrapper, so every failure carries the path. TypeScript and Python: check that an embedded value is a document before
decoding it (the TypeScript case is silent data loss, not only a bad message).

### R2-5. Python: a missing resolver is accepted

`GraphLinkDataClient(adapter, None, resolvers)` builds a client that fails later, at the first read that needs the
resolver. Java throws at construction. Fix: check every resolver in `__init__` and raise `ValueError`
(`test_needs_every_resolver`).

### R2-6. Go: same as R2-5, no test

`NewGraphLinkDataClient(adapter, nil, r)` is accepted too. A Go constructor that returns no error can only panic.
Recommendation: panic with the resolver's name, like a nil map write would, and add the test then. No test was written
because it needs this choice first.

## Round 2 decision

### D5. A decimal stored as a double

Another program stored `price: 1.5` (a double) where the schema says `BigDecimal`. Go reads `"1.5"`. The five others fail
with `Expected {"$numberDecimal": string} … got 1.5`, without the field name.

- **Read it** (what Go does): turn the double into its shortest text (`1.5`, `0.1`). Same spirit as round 1 fix 6 (a
  whole double reads as an integer), and it matches data written by other apps.
- **Refuse it**, naming the field: strict, but one legacy document breaks the whole read.

Recommendation: read it, like Go. The test accepts both, as long as a refusal names the field.

## Found by reading, no test yet

- **Required fields under an embedded object.** Not a bug: `glink` already refuses a merge into an optional object
  that does not set every required member (`_requireComplete`), and an upsert needs a complete, non-null merge for a
  required object (`_covers`). An earlier version of this item said otherwise; it was wrong. Tests and docs for it:
  `plans/data-layer-parity-and-round2.md`, Part 3.
- **Go test config.** `go/complex_config.json` reads `Cents` with `n, _ := strconv.Atoi(...)`, so bad text becomes `0`.
  This is test setup, not the generator, but it hides a decode error.

# Round 1

## The tests

| Language | Files | Failing |
|---|---|---|
| Java | `java/src/test/java/dev/graphlink/data/HardeningTest.java`, `AggregateHardeningTest.java` | 15 of 39 |
| Kotlin | `kotlin/src/test/kotlin/dev/graphlink/data/HardeningTest.kt`, `AggregateHardeningTest.kt` | 15 of 39 |
| TypeScript | `typescript/test/hardening.test.ts`, `aggregate-hardening.test.ts` | 15 of 40 |
| Python | `python/tests/test_hardening.py`, `test_aggregate_hardening.py` | 16 of 40 |
| Go | `go/tests/hardening_test.go`, `aggregate_hardening_test.go` | 16 of 40 |
| Dart | `dart/test/hardening_test.dart`, `aggregate_hardening_test.dart` | 16 of 40 |

All paths are under `data_integration_tests/`. No existing test was changed. The full Java suite was run and passes; in
the other languages only the new files were run, so their existing suites were not rerun. TypeScript, Python, Go and Dart
have one more test ("a text that is no date is refused").

Run one language with `make -C data_integration_tests <language>` (it starts and removes MongoDB), or, with MongoDB already
on port 27917, only the new tests:

```bash
cd data_integration_tests/java && mvn -B -q test -Dtest='HardeningTest,AggregateHardeningTest'
cd data_integration_tests/kotlin && ./gradlew test -q --tests '*HardeningTest'
cd data_integration_tests/typescript && npx vitest run test/hardening.test.ts test/aggregate-hardening.test.ts
cd data_integration_tests/python && .venv/bin/python -m unittest tests.test_hardening tests.test_aggregate_hardening
cd data_integration_tests/go && go test -count=1 -run 'Hardening' ./tests/
cd data_integration_tests/dart && fvm dart test --concurrency=1 test/hardening_test.dart test/aggregate_hardening_test.dart
```

"Refused before the database" means the generated code raises the error. Each test checks this by rejecting the
driver's own error types: `MongoException` in Java and Kotlin, `MongoError` in TypeScript, `PyMongoError` in Python,
`mongo.ServerError` in Go, `MongoDartError` in Dart. Until design point A gives one error type, the tests accept
whatever the language already throws for its own refusals: `IllegalArgumentException` in Java and Kotlin, `ValueError`
in Python, any non-driver `Error` in TypeScript, Go and Dart.

## Results

✗ = fails, · = passes. Tests with no ✗ anywhere are not listed (about 25 of them, see the files).

| Test | Java | Kotlin | TS | Python | Go | Dart | Fix |
|---|---|---|---|---|---|---|---|
| pages sorted on equal values cover every document once | ✗ | ✗ | ✗ | ✗ | ✗ | ✗ | 1 |
| pages without a sort cover every group once | ✗ | ✗ | ✗ | ✗ | ✗ | ✗ | 1 |
| pages sorted on equal values cover every group once | ✗ | ✗ | ✗ | ✗ | ✗ | ✗ | 1 |
| a limit of zero returns no row (find) | ✗ | ✗ | ✗ | ✗ | ✗ | ✗ | 2 |
| a limit of zero returns no row (aggregate) | ✗ | ✗ | ✗ | ✗ | ✗ | ✗ | 2 |
| a negative limit or skip is refused (find) | ✗ | ✗ | ✗ | ✗ | ✗ | ✗ | 2 |
| a negative limit or skip is refused (aggregate) | ✗ | ✗ | ✗ | ✗ | ✗ | ✗ | 2 |
| regex options without a regex are refused | ✗ | ✗ | ✗ | ✗ | ✗ | ✗ | 3 |
| an empty time zone is refused | ✗ | ✗ | ✗ | ✗ | ✗ | ✗ | 3 |
| a date without an offset is refused | ✗ | ✗ | ✗ | ✗ | ✗ | ✗ | 4 |
| a text that is no date is refused | | | ✗ | · | ✗ | · | 4 |
| a malformed id is refused | · | · | · | ✗ | ✗ | · | 4 |
| a value of the wrong type names the field | ✗ | ✗ | · | · | · | ✗ | 5 |
| sums an integer field stored with mixed number types | · | · | · | ✗ | · | ✗ | 6 |
| an upsert that inserts a document it cannot read back is refused | ✗ | ✗ | ✗ | ✗ | ✗ | ✗ | D1 |
| a batch with a duplicate id writes nothing | ✗ | ✗ | ✗ | ✗ | ✗ | ✗ | D2 |
| exists false also finds an explicit null | ✗ | ✗ | ✗ | ✗ | ✗ | ✗ | D3 |
| a date below the millisecond is refused, not truncated | ✗ | ✗ | ✗ | ✗ | ✗ | ✗ | D4 |

In Dart, "pages sorted on equal values cover every document once" fails earlier than the others, on page 1: `skip(0)` throws
(fix 7).

## Fixes that need no decision

Each fix follows the repository rules: the decision is computed on the IR and unit-tested there first, and the serializers
only render it. Runtime templates (`*_data_runtime_constants.dart`) change once per language.

### 1. A unique last sort key (the most severe)

Measured: `find` sorted on `status` with 50 equal values, pages of 5, returns 12 distinct rows. Grouped results return 21
to 44 of 50, with or without a sort. MongoDB guarantees no order between equal sort keys, nor for `$group` output, and
SQL has the same rule.

Rule:

- **Reads** (`findMany`, `findOne`, `updateOne` and `deleteOne` with a sort): when a sort is given, end it with the id
  (`_id` ascending) unless the id is already in it. When no sort is given but `skip` or `limit` is, sort by the id alone.
  When neither is given, leave the command unsorted. `findOne` relies on the missing sort to read 2 rows and detect a
  second match (`glMatchLimitSlot`), and that check must keep working.
- **Grouped aggregations**: the same rule, with every group key (its result field name, in declaration order) in place of
  the id. Single-row aggregations have no sort.

IR: the entity's tie-breaker (stored id name) and the aggregate's tie-breaker (group key result names) are getters on the
IR, tested in `test/` with an inline schema. Runtime: the sort the options class builds (`toStore`, and
`GLDbBinder.sortDocument` for aggregations) appends them. Pass the tie-breaker into the runtime helper; do not write it
in each language's template.

Files: `lib/src/model/gl_mongo_dialect.dart` (the `sort` slot and the aggregate `$sort`), the options class
serializers in `lib/src/serializers/<lang>/<lang>_data_serializer.dart`, and `sortDocument` in each
`<lang>_data_runtime_constants.dart`.

### 2. `limit` and `skip` values

- A negative `limit` or `skip` is refused before the command is built. Today `find` with `limit(-1)` silently returns
  one row (a MongoDB quirk), and aggregations fail on the server.
- `limit(0)` returns an empty list without calling the database. Today `find` returns everything (MongoDB reads 0 as "no
  limit") and aggregations fail with "the limit must be positive". SQL `LIMIT 0` returns nothing.

Do the check in the generated operation method, not the setter, so Go (whose setters return no error) works the same.

### 3. Arguments the server would reject

- `regexOptions` without `regex` is refused (today MongoDB answers "$options needs a $regex").
- An empty `timezone` is refused. An unknown zone name can still go to the server, since only MongoDB knows its list,
  but its error should be wrapped (see A).

### 4. Date and id text that is not valid

Every language must refuse, before the database, a `DateTime` text that is not RFC 3339 with an offset (`Z` or `±hh:mm`),
and an id text that is not 24 hex digits. Today:

| Language | No offset (`2026-04-01T10:00:00`) | Not a date (`yesterday`) | Bad id (`not-an-id`) |
|---|---|---|---|
| Java, Kotlin | `DateTimeParseException` from inside the adapter | same | refused (good) |
| TypeScript | **stored in the machine's time zone** (08:00Z here) | **stored as 1970-01-01** | refused (good) |
| Python | stored as UTC | refused (good) | `bson.InvalidId`, not `ValueError` |
| Go | **stored as the subdocument `{"$date": "..."}`** and read back as text | **same** | server error "unknown operator: $oid" |
| Dart | **stored in the machine's time zone** | refused (good) | refused (good) |

The bold cells are silent data corruption. In Go, `glMongoBson` (`go_data_runtime_constants.dart`, around line 1380)
falls through to "plain document" when `$oid`, `$date` or `$numberDecimal` fails to parse, so a malformed value is
written as a subdocument. It must return an error instead; any other key starting with `$` stays as it is.
Put the check in `GLStore` (the shared tagging helpers: `date`, `oid`, `decimal`), not in the adapters, so a hand-written
adapter gets valid values too.

### 5. A stored value of the wrong type names the field

Java, Kotlin and Dart fail with a bare cast error ("Integer cannot be cast to String", "type 'int' is not a subtype of type
'String?'"). TypeScript, Python and Go already give a message with the field. The message must have the same shape as
"User.status is missing or null in the stored document": the entity, the field and the stored value's type. In Java,
generate a call to a `GLStore` reader (for example `GLStore.string(json, "user_name", "User.name")`) in place of the
inline cast. Files: `lib/src/serializers/store_runtime_constants.dart` and the `fromStore` writers of the three languages.

### 6. A whole-number double reads as an integer

`SUM` over an `Int` field stored as int32, int64 and double (`1`, `2.0`, `3`) returns the double `6.0`. Java, Kotlin, Go
and TypeScript read it as `6`. Python ("ByCustomer.units: expected integer, got number") and Dart ("type 'double' is not a
subtype of type 'int'") fail. Rule, as Java already does with `intValueExact`: a double with no fractional part reads as
an integer, a fractional one is a decode error that names the field. This applies to every `Int`/`Long` read, not only
aggregations, because data written by other programs (mongosh writes doubles) has the same shape.

### 7. Dart: `skip(0)` throws

`mongo_dart` refuses `skip: 0` ("Skip parameter must be a positive integer"), so the first page of any paged read fails.
The Dart adapter must leave `skip` out when it is 0 (`dart_data_runtime_constants.dart`, the `modernFind` calls around line
449 and 512). Covered by "pages sorted on equal values cover every document once" once fix 1 is in.

## Fixes that need a decision

### D1. An upsert can insert a document no read can decode

`saveUser(filter: name = "zed", patch: name = "zed")` inserts `{user_name: "zed"}` with no `status`, `tags` or
`createdAt`. From then on **every** `findUsers` on the collection throws "User.status is missing". One bad call breaks the
collection for every reader.

Recommendation: refuse the upsert at runtime unless the new document would get every non-null field of the entity (the
id apart). A field counts as covered when the patch writes it or a path under it (`$set`, `$setOnInsert`, `$push`,
`$inc`, ...), or when the filter has a plain equality on it (directly or inside `and`). An operator such as `in` or `gt`
gives MongoDB no value to insert, so it does not count. The IR gives the list of required stored paths; the runtime checks
it in the upsert method. Error: "saveUser: an inserted document would miss status, tags, createdAt".

### D2. A batch insert that fails half-way keeps half the batch

`createProducts([pen, cup, cup])` fails on the second `cup`, but `pen` and the first `cup` stay. MongoDB can undo it only
in a transaction, which needs a replica set.

Recommendation: keep the ordered insert, document it, and raise an error that carries the ids already inserted. Then
change the test to "a failed batch reports the ids it wrote".

### D3. `exists: false` misses an explicit `null`

Programs other than GraphLink often store `field: null`; `exists(false)` matches only missing fields. Recommendation: replace
`exists` with `isNull` (design point C). `isNull: true` gives `{field: null}` in MongoDB (missing or null) and `IS NULL` in
SQL. The test then uses `isNull`.

### D4. A date below the millisecond is cut without a word

`.123456Z` is stored as `.123Z` in every language (a BSON date holds milliseconds). Recommendation: refuse it, because a
silent change of data is the worst outcome. The other option is to document the cut and change the test. SQL keeps
microseconds, so this is also a portability note.

## Design review

### Before the release (public API changes)

A. **One error type.** Today callers get `IllegalArgumentException`, `IllegalStateException`, `ClassCastException`,
`DateTimeParseException` and driver exceptions in Java; `ValueError`, `bson.InvalidId` and `PyMongoError` in Python; plain
`Error` in TypeScript; `GLDbException` and `MongoDartError` in Dart. Handling "duplicate key" means importing the driver,
which a SQL backend breaks. Proposal: one generated error per language with a `kind` (`INVALID_ARGUMENT`, `DECODE`,
`DUPLICATE_KEY`, `DATABASE`) and the driver error as its cause. The adapters map driver errors. Dart's `GLDbException` is
the starting point.

B. **A context parameter on the adapter.** `GLDbAdapter.execute(command)` cannot carry a session (transactions), a timeout
or a trace id. Adding it later breaks every hand-written adapter. Proposal: `execute(command, context)` now, with an empty
context.

C. **`isNull` in place of `exists`.** See D3. It also removes a MongoDB-only word from the API (vision principle 12).

D. **Where `null` sorts.** MongoDB sorts null first in ascending order; PostgreSQL sorts it last. Decide now (recommended:
MongoDB's rule, with `NULLS FIRST` / `NULLS LAST` in SQL), or the SQL backend will change results.

### After the release

- **Keyset pagination** (`after: cursor`). It needs fix 1 first.
- **Transactions** across operations, and an atomic batch insert. Both need B.
- **Collation**, for case-insensitive equality and sort (`Bob` sorts before `ann` today).
- **Indexes**: a directive, or a generated list of the indexes the declared operations need.
- **Size limit of `COLLECT`**: one row fails beyond 16 MB. Document it, or add a `limit:` argument.
- **Lenient reads**: today one bad document fails a whole list. An opt-in mode could skip and report bad documents in
  legacy collections.

### Rename or remove

- `regexOptions` as a free string. Only `i` is portable (SQL `ILIKE`). Proposal: `regex` plus `caseInsensitive: Boolean`.
- `exists` (see C).

## Checked and fine

These have passing tests in every language:

- **Filters:**
  - An empty embedded filter or an empty operator filter adds no condition, and writes refuse it.
  - An empty string is a value.
  - Values such as `"$gt"` and `"a.b"` are compared as plain text.
- **Reading stored data:**
  - An explicit `null` reads like a missing field.
  - Unknown stored fields are ignored.
  - A `Float` stored as int32 or int64 reads correctly.
  - A missing required field or an unknown enum value is reported with its name.
- **Dates:** a date with an offset, with milliseconds, or before 1970 round-trips.
- **Writes:**
  - An upsert inserts with the id of the filter.
  - `pop` returns null when nothing matches.
  - Renaming to the same value returns the document.
- **Aggregations:**
  - HAVING works with `and`, `or`, `not` and empty filters.
  - Sums of mixed number types work, including beyond the int range.
  - `SUM`, `AVG` and `MAX` over missing values return `0`, `null` and `null`.
  - Fixed offsets (`+05:30`) and daylight saving changes work in `timezone`.
- **`findOne`** without a sort already refuses a second match in every language. It is not an issue, contrary to the
  first draft of this review.

## Not covered yet

- Resolution engine, native queries and writes, element edits: round 2 adds parity tests and one native-write probe; no deeper hardening yet.
- Swift: no MongoDB suite. Its store tests run without a database.
- `CommandContractTest` (Java) fails when run outside `make java` because `MONGO_URI` is missing. The other classes fall
  back to port 27917, and it could do the same.
