# Data layer: same tests in every language, and the round 2 fixes (2026-12-13)

Two parts, in this order:

1. **Parity.** Every language runs the same tests, with the same names, split the same way, in the same order. A test
   exists in every language, even where the language's types already rule the case out. There, the test still runs and
   checks the guarantee in the way the language allows.
2. **Round 2 fixes.** Make the red `EdgeCases` tests green (`plans/data-layer-release-review.md`, section "Round 2").

The languages are the six with a MongoDB suite: Java, Kotlin, TypeScript, Python, Go and Dart. Swift has only the store
suite (`store-serialization`), and it already runs the same three tests as the others.

All paths are under `data_integration_tests/`.

---

# Part 1: same tests everywhere

## 1.1 One list of tests: `tests.json`

Add `data_integration_tests/tests.json`. It is the only place where a test is declared:

```json
{
  "generated-client": ["finds everything decoded", "filters by equality and id", "..."],
  "generated-writes": ["creates one", "..."]
}
```

- One key per suite. The key is the TypeScript file name without `.test.ts`.
- Each test is a sentence. Each language writes it in its own style:

| Language | File | Test name for "filters by equality and id" |
|---|---|---|
| Java | `GeneratedClientTest.java` | `filtersByEqualityAndId` |
| Kotlin | `GeneratedClientTest.kt` | `filtersByEqualityAndId` |
| TypeScript | `generated-client.test.ts` | `'filters by equality and id'` |
| Python | `test_generated_client.py` | `test_filters_by_equality_and_id` |
| Go | `generated_client_test.go` | `TestGeneratedClientFiltersByEqualityAndId` |
| Dart | `generated_client_test.dart` | `'filters by equality and id'` |

- Go prefixes every test with the suite name in CamelCase. This replaces today's `TestClient`, `TestWrites`, `TestNative`
  (now used by two suites), `TestEngine`, `TestResolved` and `TestEdge`.
- Punctuation in a sentence (commas, `'lines'`) is dropped from the code names. "ID" and "Int" are written as words:
  `anIdArgumentIsAnObjectId`.
- One test per sentence. A language may not merge two sentences into one test, nor split one sentence into two tests.
- Python `subTest` and Go `t.Run` inside one test are fine: they are parts of that test.
- Dart `group(...)` is fine, but the group name is not part of the test name.

## 1.2 A check that fails when a language drifts

Add `scripts/parity.py` (stdlib only) and a `make parity` target in `data_integration_tests/Makefile`:

- For each suite and language, read the test names from the file. Use the patterns from the table above: `@Test`
  methods, `test(`/`it(` titles, `def test_`, `func Test<Suite>`, Dart `test(`.
- Turn every name into lowercase words.
- Compare them, in order, to `tests.json`.
- Print the missing, extra and out-of-order tests per language, and exit 1 if there is any.

Run it in CI before the suites (`make parity` needs no database).

## 1.3 Suites that already match

No change, except Go renames (1.1): `columns`, `complex-schema`, `hardening`, `aggregate-hardening`,
`resolution-engine`, `store-serialization` and `edge-cases`.

For `hardening` and `edge-cases`, copy the names into `tests.json` from the TypeScript files.

## 1.4 Suites to align

For each suite: the list for `tests.json`, then what each language changes. "Split" means: move the assertions of the
merged test into the separate tests, unchanged. Take every assertion from the language named as the source. Where two
languages assert different things for one sentence, keep both (the union).

### `generated-client` (9). Source: Java `GeneratedClientTest`

1. finds everything decoded
2. filters by equality and id
3. filters with operators
4. filters lists and embedded documents
5. combines filters
6. pages
7. finds one
8. counts and checks
9. fetches only the selection

- Go, Dart: split "filters" into 2, 3 and 4. Split "counts, checks and projects" into 8 and 9.

### `generated-writes` (13). Source: Java `GeneratedWritesTest`, and TypeScript for 6

1. creates one
2. creates many
3. updates many
4. removes from lists and unsets
5. upserts
6. refuses unknown members instead of dropping their condition
7. deletes
8. updates and returns one
9. pops one in sort order
10. refuses to write without a filter
11. refuses to write with a filter that matches every document
12. writes when another condition narrows the filter
13. refuses a patch that cannot be applied

- Java, Kotlin, Python, Go, Dart: add 6 (see 1.5).
- Go, Dart: split "deletes and returns one" into 7 and 8. Split "refuses filters that match every document" into 10 and
  11.
  - 10 gets the filters that are empty: `{}`, a null member, `and: []`, `and: [{}]`, `or: [bob, {}]`.
  - 11 gets the filters that match everything: `nin: []`, and those nested in `and`, `or` and `not`.

### `native-queries` (9). Source: Java `NativeQueriesTest`

1. finds with arguments and drops an empty slot
2. decodes a projected object type
3. aggregates from a file
4. distinct returns enums
5. counts
6. an id argument is an ObjectId
7. a single result throws when there are many
8. enum arguments and null filters
9. an empty pipeline stage is dropped

- Go, Dart: split "projects and aggregates" into 2 and 3, "distinct and count" into 4 and 5, "single results" into 6
  and 7, and "enum arguments and empty stages" into 8 and 9.
- Python: rename "raises" to "throws".

### `native-writes` (15). Source: Java `NativeWritesTest`

1. updates one
2. updates every match with multi
3. edits an element of a list
4. pushes an input under its stored names
5. pushes every input of a list
6. runs a pipeline and upserts
7. leaves what a null argument names
8. refuses an update left empty
9. deletes one or every match
10. refuses a filter left empty
11. deletes everything when the field allows an empty filter
12. returns the document after the change and resolves it
13. returns the document before the change
14. sorts by the keys in the order they are written
15. removes and returns the document

- Kotlin, TypeScript, Python, Go, Dart: split their 9 or 10 tests into these 15.
- The TypeScript and Dart push test also checks "leaving out null fields". Keep that check in 4 and add it to Java.
- Java, Kotlin and Go do not assert the stored status in 7 today. Assert `PAID` in every language.

### `resolved-fields` (9). Source: Java `ResolvedFieldsTest`

1 to 8 as today. Dart writes "calls" where the others write "resolves": use "calls" in 2 and 3. Then:

9. needs every resolver

- Kotlin, TypeScript, Go, Dart: add 9 (see 1.5). Python has it already, red until R2-5.

### `element-edits` (13). Source: Java `ElementEditsTest`

1. changes one matching element
2. changes every matching element
3. changes nothing when no element matches
4. changes every element
5. changes the parent and its elements in one write
6. increments an element
7. the element filter takes operators and logic
8. findAndModify takes an element edit
9. edits nest and use stored names
10. an empty element filter is refused
11. an empty element patch is refused
12. one operator per list
13. setOnInsert cannot change an element

- Java: rename "no matching element changes nothing" to 3.
- The other five:
  - split "changes the parent and increments an element in one write" into 5 and 6;
  - split the one "refused" test into 10 to 13;
  - rename the rest (TypeScript "change ..." becomes "changes ...", "work with findAndModify" becomes 8).
- 12 has two cases in every language: `push` + `update`, and a whole list + `update`. For TypeScript and Python, see
  1.5.

### `aggregate` (12). Source: TypeScript `aggregate.test.ts`

1. computes every function per customer, with a null group for missing and null keys
2. filters before and after the grouping, sorts, skips and limits
3. groups by a path into an embedded object, and by several keys
4. counts and collects what has a value, whether missing or null
5. keeps missing and null values in one group
6. totals of every document are one row
7. a single row is zeros, empty lists and nulls
8. grouped results are empty lists
9. truncates to every unit, in UTC
10. cuts the parts of a date
11. cuts a Date, and a long that holds milliseconds or seconds, written back as stored
12. cuts in the time zone of the options

- Java, Kotlin, Go:
  - move the `byNote` assertion into its own test 5 (today it is inside another test, Java line 165);
  - split "nothing matches" into 7 and 8.
- Python: split "nothing matches" into 7 and 8.

### `command-contract` (1). Source: Java `CommandContractTest`

1. expected commands behave on a real database

Today only Java runs `cases/binder_cases.json`, through a hand-written `OracleAdapter`. Add it to the five others, and
make all six run each command through the language's generated `GLMongoAdapter.execute` (Java keeps `OracleAdapter`
as a second run of the same cases). This checks that every adapter gives the documented result for the same command.

Compare numbers by value (the table says `2`; drivers return `Long` or `Double`), and treat `"*"` for `upsertedId` and
`insertedId` as "any value", as Java does. Fall back to port 27917 when `MONGO_URI` is not set, like the other suites
(this also fixes the Java run outside `make java`).

## 1.5 Tests that the types already rule out

These tests exist in every language. Where a language's types make the bad input impossible to build, the test builds
it through the language's escape hatch. The generated code must then refuse it at run time. If no escape hatch exists,
the test proves the guarantee on the generated type.

| Test | Java | Kotlin | TypeScript | Python | Go | Dart |
|---|---|---|---|---|---|---|
| generated-writes 6: unknown members | (a) | (a) | as today | (b) | (a) | (a) |
| resolved-fields 9: needs every resolver | as today, `NullPointerException` | (c) | (d) | `ValueError` (R2-5) | error from the constructor (R2-6) | (e) |
| element-edits 12: whole list + `update` | as today | as today | (f) | (f) | as today | as today |

- **(a)** No escape hatch: a filter class has only the declared members. The test reads the generated `UserFilter`
  and `UserPatch` by reflection (Java `getDeclaredFields`, Kotlin `memberProperties`, Go `reflect.TypeOf`, Dart
  `dart:mirrors` on the VM). It checks that their members are exactly the declared ones, plus the generated
  `<name>Filter` / `<name>Update` and `and`/`or`/`not` members, and that `ageFilter`, `gtt`, `nmae` and `agee` are not
  among them.
- **(b)** `UserFilter.model_validate({"name": "bob", "ageFilter": {"lt": 18}})` and the other three TypeScript inputs
  must raise. Pydantic does this today (`extra="forbid"`), so the test is green at once. Nothing reaches the database:
  check the count.
- **(c)** Call the constructor through Java reflection with `null`
  (`GraphLinkDataClient::class.java.constructors.first().newInstance(adapter, null, resolvers)`). Kotlin's own
  parameter check throws a `NullPointerException`, wrapped in an `InvocationTargetException`.
- **(d)** `new GraphLinkDataClient(adapter, null as unknown as UserResolvers, resolvers)` must throw. Red today: add
  the check in the generated constructor, as in R2-5.
- **(e)** `(GraphLinkDataClient.new as dynamic)(adapter, null, resolvers)` throws a `TypeError` (sound null safety).
  Green at once.
- **(f)** The type has one `lines` member, either a list or an update, so both at once go through the escape hatch:
  - TypeScript: `{ lines: [...], linesUpdate: {...} } as unknown as OrderPatch` is refused with
    `unknown member 'linesUpdate'`;
  - Python: `OrderPatch.model_validate` with both raises.

  Either way the stored lines stay `[1, 5, 3]`.

## 1.6 Done when

- `make parity` passes.
- Every suite passes in all six languages, except the tests named red in Part 2 and in 1.5 (d).

---

# Part 2: round 2 fixes

The tests exist (`EdgeCases` in each language, plus `needs every resolver`). Each fix below turns them green. Rules as
always: decisions in the IR with an IR test first; runtime templates (`*_data_runtime_constants.dart`,
`store_runtime_constants.dart`) change in all six languages together.

## R2-1. Native pipelines: an argument is a value, never a field path

**Bug.** In an expression place, MongoDB reads a string that starts with `$` as a field path and `$$` as a variable.
`assignWorker(id, "$status")` stores the job's status; `"$$ROOT"` stores the whole document.

**IR.** Add a getter that returns, for each native operation, the slots that sit in an expression place
(`nativeExpressionSlotsOf(field)`, or a flag on each slot of the parsed template).

- **Value places** (no change):
  - `find.filter`, `count.query`, `distinct.query`, `findAndModify.query`;
  - `updates[].q`, `deletes[].q`, `arrayFilters`, `sort`;
  - the operand of a classic update document (`"u": { "$set": { ... } }`);
  - an aggregate `$match` stage.
- **Expression places** (the slot is wrapped):
  - every stage of a pipeline update (`"u": [ ... ]`, `findAndModify.update` as an array);
  - every aggregate stage except `$match`, `$sort`, `$limit` and `$skip`;
  - anything under `$expr`, wherever it is.

IR test first: one inline schema with a slot in each place, asserting which ones are expression slots.

**Template.** The serializer writes an expression slot as `{"$gl": "worker", "$glLiteral": true}` (pick the final key
name in the dialect file `gl_mongo_dialect.dart`, next to the other slot names).

**Binder.** `GLDbBinder.bind` writes `{"$literal": value}` for such a slot. It wraps after the null handling, so a null
argument still drops its key and an update left empty is still refused (native-writes 7 and 8 must stay green). Lists
and objects are wrapped whole.

**Docs.** `site/docs-src/data-layer.md`, native operations: a `$gl` argument is always a value; to compute something
from a field, write the field path in the template itself.

**Tests.** edge-cases "a string argument of a pipeline update is a literal" (all six).

## R2-2. A date must exist in the calendar

**Bug.** `GLStore.date` checks the shape with a regular expression only.

| Input | TypeScript | Dart | Java, Kotlin |
|---|---|---|---|
| `2026-02-30T10:00:00Z` | stored as 2026-03-02 | stored as 2026-03-02 | `DateTimeParseException` |
| `2026-13-01T10:00:00Z` | stored as 1970-01-01 | stored as 2027-01-01 | `DateTimeParseException` |

**Fix.** One check, written the same way in all six runtimes: after the regular expression matches, read the numbers
from the text and refuse unless:

- month is 1 to 12;
- day is 1 to the days of that month (leap years);
- hour is 0 to 23, and minute and second are 0 to 59;
- the offset's hour is 0 to 23 and its minute 0 to 59.

Refuse with the language's refusal type and the existing message ("Expected a date as RFC 3339 ..."). The check runs on
the text, before any parsing, so every language decides the same way. Java and Kotlin must never let a
`DateTimeParseException` out: the check runs before the parse.

Every place that calls `GLStore.date` gets this (inserts, filters, patches, native arguments).

**Tests.** edge-cases "impossible calendar dates are refused", "a bad date in a patch is refused before the database",
and the date case of "bad values in a filter are refused".

## R2-3. Birthdays and decimals are checked

**Bug.** `GLStore.day` (a scalar with `"store": "date"` and no time) appends `T00:00:00Z` without a check, and
`GLStore.decimal` tags any text.

- TypeScript stores the birthday `1990-13-01` as 1970-01-01.
- Python raises `decimal.InvalidOperation` for `abc`.
- Java only refuses by luck: the adapter's `Decimal128.parse` throws a `NumberFormatException`.

**Fix.**

- `GLStore.day`: text must match `^\d{4}-\d{2}-\d{2}$` and pass the calendar check of R2-2. Message:
  `Expected a date as YYYY-MM-DD, got "<value>"`.
- `GLStore.decimal`: text must match `^[+-]?(\d+(\.\d*)?|\.\d+)([eE][+-]?\d+)?$`. Message:
  `Expected a decimal number, got "<value>"`.
- Both raise the language's refusal type before the adapter is called.

**Tests.** edge-cases "bad birthdays are refused", "bad values in a filter are refused", "bad values in a patch are
refused before the database".

## R2-4. Every read error names the field

**Bug.** These read errors do not say which field:

| Stored | Today | Languages |
|---|---|---|
| a date stored as text | `Expected {"$date": string} … got 2026-…` | Java, Kotlin, TypeScript, Python, Dart |
| `3000000000` in an `Int` | `ArithmeticException: Overflow` | Java, Kotlin |
| an embedded document stored as text | TypeScript reads `{city: null, zip: null}`; Python `AttributeError` | TypeScript, Python |

**Fix.**

- Run `readDate`, `readDecimal`, `readOid` and the `Int` conversion inside the existing `GLStore.field(path, ...)`
  wrapper, so the error starts with the path (`User.createdAt: ...`). Java and Kotlin: the wrapper catches any
  `RuntimeException`, not only a cast error.
- TypeScript and Python: before decoding an embedded document or a list of them, check that the value is a document
  (or a list) and fail naming the path. The TypeScript case is silent data loss today.

**Tests.** edge-cases "a date stored as text names the field", "an embedded document stored as a value names the
field", "an int beyond 32 bits reads exactly or names the field".

## R2-5. A missing resolver is refused when the client is built

Python, and TypeScript (Part 1.5 (d)): the generated client constructor checks each resolver argument and raises
(`ValueError` in Python, `Error` in TypeScript) with the resolver's name: `GraphLinkDataClient: userResolvers is
missing`. Java already does it.

**Tests.** resolved-fields "needs every resolver".

## R2-6. Go: a nil resolver is refused when the client is built

Nothing is released yet, so the Go constructor changes signature. A client whose schema has resolved fields returns an
error:

```go
client, err := users.NewGraphLinkDataClient(adapter, userResolvers, orderResolvers)
// err: "GraphLinkDataClient: userResolvers is missing"
```

- Only constructors that take resolvers change. A client without resolved fields cannot fail, so its constructor keeps
  returning only the client (no error that is always nil).
- The check compares each resolver interface to `nil`, including a typed nil pointer (`reflect.ValueOf(r).IsNil()`
  for pointer kinds), which a plain `r == nil` misses.
- Update every Go call site: test helpers (`resolvedClient`, `engineClient`, ...), `examples/`, and the docs.

The Go test passes `nil` and a typed nil pointer, and checks the error names the resolver.

## D5. A decimal stored as a double is read (decided)

Another program stored `price: 1.5` where the schema says `BigDecimal`. All six read it, like Go does today:

- `readDecimal` accepts a double and turns it into its shortest text that reads back as the same double (`1.5`, `0.1`,
  never `1.5000000000000000` or `0.1000000000000000055…`). Java: `Double.toString` then strip a trailing `.0`; Kotlin
  the same; TypeScript `String(n)`; Python `repr(float)`; Dart `n.toString()`; Go already does it.
- A whole double reads without a fraction (`2.0` reads `"2"`), the same rule as round 1 for integers.
- An `Int32` or `Int64` stored there reads too (`7` reads `"7"`).
- Anything else (text, a document) fails naming the field (R2-4).

Write it in the docs section "Rules the client enforces". The test "a decimal stored as a double reads or names the
field" stays as it is; tighten it to require `1.5` once all six read it.

## Optional objects with required fields

Decided: option A, see Part 3.

---

# Order of work

1. `tests.json` and `make parity` (Part 1.1, 1.2): red at first, it lists the work.
2. The renames and splits in 1.3 and 1.4, language by language, until `make parity` passes. Run each suite after its
   changes: a split must not change any assertion.
3. The new tests of 1.4 and 1.5 (command contract in five languages, unknown members, needs every resolver, whole list
   + `update`).
4. R2-1 (most severe), then R2-2 and R2-3 (one runtime change per language), then R2-4, then R2-5.
5. R2-6 (Go constructors with resolvers return an error) and D5 (read a double as a decimal).
6. Part 3: optional objects (IR tests, `Billing` fixture, `optional-objects` suite, docs).
7. Docs: native arguments are values (R2-1); "Rules the client enforces" gets dates in the calendar, birthdays,
   decimals, and the D5 choice.

Done when `make parity` passes and every suite is green in all six languages.

---

# Part 3: optional objects with required fields (decided: option A)

## The rule

The database must only hold what the client types allow. So no call may write part of an optional object whose type
has required fields:

```graphql
type Car { plate: String!  color: String }
type User @glEntity { car: Car }          # optional
```

`car: { color: "green" }` alone would create a car without a plate on a user who has none, and every later read of that
user would fail. Three ways to change `car` remain, all decided by the types:

| Way | Declared as | What it writes |
|---|---|---|
| Replace | a member of an input shaped like `Car` (`CarInput`, `plate: String!`) | the whole car |
| Merge | a `@glPatch(entity: "Car")` input that declares every required member non-null (`plate: String!`) | the members it names; a missing car is created whole |
| Remove | `carUpdate: { unset: true }` (generated) | no car |

A merge that leaves out a required member is refused by `glink` when it generates the code. Nothing is checked at run
time and nothing is skipped. "Change only the cars that exist" is not offered: it would need a filter added by the
generated code (rejected) or pipeline updates (option B, rejected).

## Already in place

- `gl_grammar_patch_extension.dart` `_requireComplete`: refuses a merge into an optional object that does not set every
  required member as non-null, recursively. IR tests: `test/data_layer/patch_ir_test.dart`, group "a merge into an
  optional object".
- `gl_grammar_operation_extension.dart` `_requireInsertable` / `_covers`: an upsert counts a merge member as a source of
  a required object only when it is non-null and complete.
- `@glColumns`: the same code path validates a merge into a columns object.

The review's "Found by reading" item said a plain update could write half an object. That was wrong: the rule above
prevents it. Correct `plans/data-layer-release-review.md` (done in the same change as this plan).

## To do

### 3.1 IR tests (first)

Add to `test/data_layer/patch_ir_test.dart` and `operation_ir_test.dart` only what is missing:

1. A merge into an optional `@glColumns` object that lacks a required member is refused.
2. An upsert whose patch merges into a **required** object with a nullable or incomplete patch member is refused
   (`an upsert can insert, and User.profile is required`).
3. A merge into an optional object inside a list element edit (`update` of an embedded list) follows the same rule, or
   is documented as not applying because elements always exist. Write whichever the code does, after checking it.

### 3.2 Test fixture, in `schema/users.graphql` (same for all six)

```graphql
type Billing { iban: String!  bic: String }
# User gets:  billing: Billing
input BillingInput { iban: String!  bic: String }
input BillingPatch @glPatch(entity: "Billing") { iban: String!  bic: String }
# UserInput gets:  billing: BillingInput
# UserPatch gets:  billing: BillingPatch          (merge; billingUpdate { unset } is generated)
input UserBillingReplace @glPatch(entity: "User") { billing: BillingInput }
```

Operation in `users.graphql`:

```graphql
replaceBilling(filter: UserFilter!, patch: UserBillingReplace!): GLUpdateResult! @glData(entity: "User")
```

`User` gains an optional field. Check, in every language, the tests that compare whole decoded users or whole stored
documents, and add `billing` absent/null where they do.

### 3.3 Integration tests: new suite `optional-objects` in `tests.json`, all six languages

1. a merge creates a missing object whole: user without billing, patch `billing: { iban: "FR76" }`; stored
   `billing: { iban: "FR76" }`, and the user reads back.
2. a merge keeps what it does not name: billing `{ iban: "A", bic: "X" }`, patch `{ iban: "B" }`; stored
   `{ iban: "B", bic: "X" }`.
3. a replace writes the whole object: same start, `replaceBilling` with `{ iban: "B" }`; stored `{ iban: "B" }`, no
   `bic`.
4. unset removes the object: `billingUpdate: { unset: true }`; no `billing` key stored, reads back as null.
5. an upsert inserts the object whole: `saveUser` with `billing: { iban: "C" }` on a filter that matches nothing; the
   inserted document reads back with that billing.
6. a stored object without its required member names the field: another program stored `billing: { bic: "X" }`; the read
   fails with a message that contains `billing` and `iban` (round 1 fix 5 and R2-4).

Test 6 may be red in some languages until R2-4: list it under R2-4's tests.

The refusal of `billing: { bic: String }` alone cannot be an integration test (the code would not generate). It stays
an IR test.

### 3.4 Docs

`site/docs-src/data-layer.md`, the patch section and "Rules the client enforces":

- the table above (replace, merge, remove), with the `Car` example;
- why a merge into an optional object must name every required member;
- that "change only where it exists" is not offered, and the two ways to get it: make the member optional in the
  schema, or read the documents and replace.

## Done when

- The IR tests of 3.1 pass.
- `optional-objects` passes in all six languages (test 6 after R2-4), and `make parity` lists it.
- The docs explain the three ways.
