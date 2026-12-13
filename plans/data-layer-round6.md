# Data layer: round 6 fixes (hardening)

**Status (2026-12-13): every decision is taken (D12, D13, D14, Q1, the number tags, the R6-5 scope). Ready for
implementation.**

Findings: `plans/data-layer-release-review.md`, "Round 6". Round 5 (#659), the Long tag (#660, #661), the unification
U1 to U3 (#663, #664) and #662, #665, #666 are merged. This round probes what came after round 5: the Long rewrite of
native literals (U2), the error kinds (U3), the command contract (U1), and native writes on embedded paths.

Rules as before: decisions in the IR, runtime templates in `*_data_runtime_constants.dart` and
`store_runtime_constants.dart`, IR tests first (`test/data_layer/native_write_ir_test.dart`), then one integration test
in all six languages with its name in `tests.json` (`make parity` stays green). A generation-time rule needs no
integration test: a refused schema generates nothing.

Scratch schema used below (`Order` is the entity):

```graphql
type Item  { sku: String! qty: Int! }
type Stats { hits: Long! label: String! n: Int }
type Order @glEntity(name: "orders") {
  id: ID! @glId  name: String!  nick: String  amount: Float  hits: Long
  items: [Item!]!  stats: Stats  ostats: [Stats!]  at: DateTime
}
```

| # | Finding | Severity |
|---|---|---|
| R6-1 | A native write on a dotted path creates a partial embedded object, or a list with nulls, or an object in place of a list | High |
| R6-2 | TypeScript stores a whole-number `Float` as int32 | Medium |
| R6-3 | An `Int` argument written to a `Long` field, and a `Long` literal in an upsert filter, are stored as int32 | Medium |
| R6-4 | Some refusals still throw something other than `GLDbException` (Kotlin, Java, Python) | Medium |
| R6-5 | `$date`, `$oid` and `$numberDecimal` contents in a native command are not checked; TypeScript stores a bad date as 1970-01-01 | Low |
| T1 to T3 | Missed tests | (tests) |

---

## R6-1. A native write on a dotted path makes an unreadable document (High)

**Bug.** Each of these is accepted at generation. Run in `mongosh` on documents written by the generated inserts
(an insert leaves a null embedded field out):

| Native update | Document before | Document after | Why it cannot be read |
|---|---|---|---|
| `{"$set": {"stats.hits": 5}}` | `{_id: 1}` | `{stats: {hits: 5}}` | `Stats.label` is required |
| `{"$inc": {"stats.hits": 1}}` | `{_id: 1}` | `{stats: {hits: 1}}` | same |
| `[{"$set": {"stats.hits": 5}}]` (pipeline) | `{_id: 1}` | `{stats: {hits: 5}}` | same |
| `{"$rename": {"nick": "stats.label"}}` | `{nick: "n"}` | `{stats: {label: "n"}}` | `Stats.hits` is required |
| `{"$set": {"ostats.0.hits": 5}}` | `{ostats: []}` | `{ostats: [{hits: 5}]}` | `Stats.label` is required |
| `{"$set": {"items.3": {"sku": "d", "qty": 4}}}` | `{items: [{...}]}` | `{items: [{...}, null, null, {...}]}` | `[Item!]!` holds null |
| `{"$set": {"items.2.sku": "x"}}` | `{_id: 2}` | `{items: {"2": {sku: "x"}}}` | `items` is an object, not a list |
| `{"$set": {"stats.hits": 5}}` | `{stats: null}` | refused by MongoDB: "Cannot create field 'hits' in element {stats: null}" | (a raw database error) |

The typed patches already handle this: a patch of a nullable embedded field needs its required members
(`NursePatch { name: String! }` in `complex.graphql`). The native check (`_resolve` in
`gl_grammar_native_write_types_extension.dart`) only looks at the last step of a path.

**Fix (generation time).** Walk every step of a written path (`$set`, `$setOnInsert`, `$inc`, `$mul`, `$min`, `$max`,
`$push`, `$addToSet`, `$currentDate`, the `$rename` destination, and `$set`/`$addFields` in a pipeline):

1. **A numeric index step** (`items.3`, `items.2.sku`, `ostats.0.hits`) is refused in a write:
   `'items.3' writes by index, which pads the list with null or makes an object of a missing list: use $[e] with arrayFilters, or $`.
   `$`, `$[]` and `$[e]` only reach existing elements, so they stay allowed.
2. **A step through a nullable embedded object** (`stats.hits` when `stats: Stats`) is refused when the embedded type
   has a required stored field that the same update does not write under the same parent:
   `'stats.hits' would create Order.stats without Stats.label when stats is missing: write the whole object {"stats": {...}}`.
   Writes under one parent count together: `{"$set": {"stats.hits": 5, "stats.label": "x"}}` is accepted.
   A required embedded field (`stats: Stats!`) is always present, so it is not refused.
3. The same rule for a step through a list element (`ostats.$[e].hits`): accepted, the element exists.

Decision **D12**, for rule 2: **decided (a), refuse** (2026-12-13).
- (a) **Recommended: refuse**, as above. It is the rule the typed patches follow, and it costs nothing at runtime.
- (b) Accept, and add `{"stats": {"$type": "object"}}` to the filter, as the element-edit guard does for lists (D10).
  A missing `stats` then matches nothing, silently, and an upsert would still insert a partial object.

**IR tests first.** Each row of the table is refused (or accepted, for the combined write); a required embedded field,
`$[e]`, `$[]` and `$` are accepted.

---

## R6-2. TypeScript stores a whole-number Float as int32 (Medium). Decided: one tag per number type, everywhere

**Bug.** Measured: `createCustomer({ ..., ratio: 2 })` stores `ratio` with `$type` `int` in TypeScript. Python stores
`double` (measured). Java, Kotlin, Go and Dart hold a `Double` / `float64` / `double`, so their drivers write `double`.
`GLStore.real` in TypeScript returns the number as is, and the Node driver writes every whole number that fits 32 bits
as int32. The effects are the ones round 5 had for `Long`: a schema validator with `bsonType: "double"` refuses the
insert in TypeScript only, and a `$type: "double"` query misses the document.

The native side has the same problem in every language: a literal `"amount": 2` on a `Float` field, or an `Int`
argument written to a `Float` field (`_fits` accepts `Int` into `Float`), reaches the driver as an integer. This is from
reading the code, not measured.

**Fix. Decided (2026-12-13): every Float is tagged `$numberDouble`, in every language**, whatever the language could do
without it. One store document, the same in all seven runtimes (Swift included), as `$numberLong` is for `Long`.
- `GLStore.real` returns `{"$numberDouble": "<text>"}` for every finite value, whole or not, in Java, Kotlin,
  TypeScript, Python, Go, Dart and Swift. Non-finite values stay refused, as today.
- Every adapter turns the tag into the driver's double (`Double`, `new Double(x)`, `float`, `float64`, `double`).
- Every reader (`readReal`) accepts the tag, a plain double, and a plain integer (data written by other programs).
- The text: each language writes its shortest round-trip form, so `2` may be `"2"` or `"2.0"`, and `1e21` may be
  `"1e+21"` or `"1.0E21"`. Readers parse it. `fixtures/store_cases.json` compares a `$numberDouble` by value, not by
  text (update the seven store tests for that).
- Native: `tagLongLiterals` (rename it `tagNumberLiterals`) writes every number literal on a `Float` field as
  `{"$numberDouble": "<n>"}`. Remove `$numberDouble` from `_unsupportedTags` and accept it on a `Float` field in `_misfit`
  (and refuse it on any other field).
- An `Int` argument written to a `Float` field: see R6-3.

**Tests.**
- `edge-cases`, six languages, `tests.json`: "a whole-number Float is stored as a double": `createCustomer` with
  `ratio: 2`, then count `{ratio: {$type: "double"}}` = 1. Fails in TypeScript today.
- `fixtures/store_cases.json`: the `Float` cases now expect the tag (all seven languages).
- IR: a native literal `2` and `2.5` on a `Float` field are tagged; on `Int` they are not.

**Int, decided (2026-12-13): every `Int` is tagged `{"$numberInt": "<n>"}` in every language, and a value outside
-2^31 .. 2^31-1 is refused with `INVALID_ARGUMENT`** (data layer only; the GraphQL clients keep the earlier "no 32-bit
check" rule). No surprise left: `Int` is int32, `Long` is int64, `Float` is double, whatever the language or driver.
- `GLStore.whole` returns the tag and checks the range in Java, Kotlin, TypeScript, Python, Go, Dart and Swift.
- Every adapter turns the tag into the driver's int32 (Java and Kotlin `Integer`, TypeScript `Int32`, Python `int`, Go `int32`, Dart `int`); every reader accepts the tag, a plain int32, and an int64 or whole double that fits (other programs' data).
- Native: `tagNumberLiterals` tags every literal on an `Int` field as `$numberInt`; a literal outside 32 bits on an
  `Int` field is refused at generation. Remove `$numberInt` from `_unsupportedTags`; accept it on `Int` fields only.
- Filters: a `$numberInt` value in a filter is fine (MongoDB compares numbers by value).
- Tests: `fixtures/store_cases.json` Int cases expect the tag (seven languages); `edge-cases`, six languages,
  `tests.json`: "an Int is stored as a 32-bit integer" (`$type: "int"`) and "an Int beyond 32 bits is refused"
  (`INVALID_ARGUMENT`: call `GLStore.whole` with 3000000000 in every language; it takes any value, so Java and
  Kotlin pass a `Long`). IR: a native literal 3000000000 on an `Int` field is refused.

---

## R6-3. An Int argument into a Long field, and a Long literal in an upsert filter, are stored as int32 (Medium)

**Bug 1.** `w(id: ID!, n: Int!)` with `{"$inc": {"hits": {"$gl": "n"}}}` is accepted (`_fits(Int, Long)` is true). The
generated TypeScript binds `variables["n"] = GLStore.whole(n)`: the slot is stored by the **argument's** type, so `hits`
gets an int32. The same goes for `$set`, `$setOnInsert`, `$push` into `[Long]`, and an input whose `Int` field is
written to a `Long` field (`{"$set": {"$gl": "input"}}`). Every language binds an `Int` as a 32-bit integer.

**Bug 2.** `{"q": {"_id": ..., "hits": 5}, "upsert": true, ...}` keeps `"hits": 5` untagged (generated
`GL_w` constant checked). U2 left filters alone because an equality matches int32 and int64 alike, but an upsert
**copies the equalities of the filter into the inserted document**. The inserted `hits` is int32 in TypeScript,
Python and Dart.

**Fix.**
- Bug 1, decision **D13**: **decided (a)** (2026-12-13). If one slot lands in two fields with different number types
    (`{"$set": {"hits": n, "age": n}}`, Long and Int), refuse at generation: `use one argument per field type`.
  - (a) **Recommended:** the IR records, for each slot written to a stored field, the field's store tag, and the
    client binds the slot with that tag (`GLStore.wide(n)` instead of `GLStore.whole(n)`; `real` for a `Float` field).
    A slot used both in the filter and in the update keeps the update's tag.
  - (b) Refuse an `Int` slot on a `Long` or `Float` field: `declare n as Long`. Simpler, stricter.
- Bug 2: when the statement has `"upsert": true`, tag the bare equalities and `$eq` values of `q` (and `query` of
  `findAndModify`) the same way as the update, with the same `_tag`.

**Tests.**
- IR: the bound tag of `n` is `wide`; the upsert filter literal is `{"$numberLong": "5"}`.
- `edge-cases`, six languages, `tests.json`: "a Long written from an Int argument is stored as a 64-bit integer"
  and "an upserted Long from the filter is stored as a 64-bit integer". Both need one native operation each in
  `schema/complex.graphql` (`Counter`).

---

## R6-4. Some refusals still throw something other than GLDbException (Medium)

U3 says every refusal raises `GLDbException` / `GLDbError` with a kind. Three gaps:

1. **Kotlin uses the standard `require(...)`**, which throws a plain `IllegalArgumentException`, in seven places of
   `kotlin_data_runtime_constants.dart`:
   - `GLDbBinder.requireFilter` and `requireUpdate` (line ~62, ~71): every native write with an empty bound filter or
     update. The generated `GraphLinkDataMutations.kt` calls them before the adapter, so the adapter's mapping never sees
     them.
   - `GLUpdate.add`, `claim`, `edit`, the element patch and the patch (lines ~244, ~251, ~256, ~307, ~333):
     `setOnInsert` on an element, a path changed twice, an element filter that matches everything, an empty patch.
   Java, TypeScript, Python, Go and Dart throw `GLDbException` for the same checks.
2. **Java and Kotlin throw `IllegalStateException`** for "more than one result" / "more than one match"
   (`java_data_serializer.dart` ~752, ~840, `kotlin_data_serializer.dart` ~635). TypeScript, Dart and Python throw
   `GLDbException`; Go returns it from `GLDbDecodeOne`.
3. **Python lets `OverflowError` out** for a `Long` beyond 64 bits. Measured: `create_counter(CounterInput(id=8, hits=2**63))`
   raises `builtins.OverflowError: MongoDB can only handle up to 8-byte ints`. `GLStore.wide(2**63)` returns
   `{"$numberLong": "9223372036854775808"}` without a range check. Python is the only language whose integers can go
   beyond 64 bits (TypeScript refuses beyond 2^53 already).

**Fix.**
1. Kotlin: replace each `require(x) { msg }` with `if (!x) throw GLDbException(msg)`.
2. Java and Kotlin: throw `GLDbException`. Decision **D14**, the kind of "more than one result", the same in all six: **decided (a) `DECODE`** (2026-12-13).
   (a) **recommended `DECODE`**: the stored data does not fit the declared single result; (b) `INVALID_ARGUMENT`, what
   TypeScript, Dart and Python use today (the default kind).
3. Python: `GLStore.wide` refuses a value outside -2^63 .. 2^63-1 with `INVALID_ARGUMENT`.

**Tests** (`errors`, six languages, `tests.json`): "every refusal is a GLDbException": an empty native filter
(`setCounterHits` with a filter argument that binds to nothing, or an existing native write with an empty filter
argument), an empty element patch, and a single-result query that matches two documents. Each checks the class and the
kind.

**Q1, decided (2026-12-13):** "a Long beyond 64 bits is refused" is one test in all six languages (`errors`, `tests.json`).
Each calls `GLStore.wide` directly with 2^63: Java and Kotlin pass a `BigInteger`, Go a `*big.Int`, TypeScript a
`bigint`, Python an `int`, Dart the text `"9223372036854775808"`. Each must refuse it with `INVALID_ARGUMENT`, never
crash with a cast or overflow error.

---

## R6-5. Tag contents in a native command are not checked (Low)

**Bug.** `$numberLong` text is checked at generation (`_is64BitText`). The other tags are not. Accepted:

```json
{"$set": {"at": {"$date": "yesterday"}}}
{"find": "orders", "filter": {"at": {"$gt": {"$date": "yesterday"}}}}
{"find": "orders", "filter": {"_id": {"$oid": "xyz"}}}
{"find": "orders", "filter": {"amount": {"$numberDecimal": "abc"}}}
```

In TypeScript the adapter turns `$date` into `new Date("yesterday")`, an invalid date, and the driver serializes it as
**1970-01-01** (measured with the driver's `BSON.serialize`). The write succeeds with a wrong date. Other languages
fail at runtime with their parser's error.

**Fix. Decided (2026-12-13).** Scope: only literals written by hand in the `native` template, checked by `glink` at
generation (no runtime cost). Only the format is checked: an `$oid` that matches no document is fine. Values passed
through `{"$gl": ...}` slots are already checked at runtime by `GLStore` (`INVALID_ARGUMENT`) and are not touched.

Check every tag in a template, wherever it appears (filter, update, pipeline): `$date` is
RFC 3339 with an offset, or a `{"$numberLong": ...}` count of milliseconds; `$oid` is 24 hex digits; `$numberDecimal`
is a decimal number; `$numberInt` is a whole number in 32 bits and `$numberDouble` a finite number (the tags of R6-2).
Same message style as `$numberLong`. Also, in the TypeScript adapter, refuse an invalid
`Date` (`isNaN(date.getTime())`) with `INVALID_ARGUMENT`, as a last guard.

**IR tests.** Each line above is refused; valid forms are accepted.

---

## Missed tests

- **T1. The command contract has no native command.** `cases/binder_cases.json` has 31 cases, all built commands.
  The native path is a separate branch in every adapter (`nativeCommand`, `nativeUpdate`, `findAndModify`) and is only
  reached by feature tests. Add cases with `{"native": ...}`: an update with `upsert`, a pipeline update, a delete with
  `limit` 0 and 1, a `findAndModify` with `new: true` and with `remove`, an aggregate, and a native upsert on an
  existing `_id` with `"error": "DUPLICATE_KEY"` (Dart has its own code for a `findAndModify` error).
- **T2. Each error kind is tested through one path only.** The `errors` tests use `createCounter`, `banUsers`,
  `findUsers` and an unreachable server. R6-4 shows the gaps this leaves. Add the cases listed under R6-4, plus a
  failing native write (`DATABASE`, e.g. `$inc` on a field a raw insert stored as a string).
- **T3. No test writes a whole-number Float.** Every test uses `ratio: 0.5` or `1.5`; R6-2 needs `ratio: 2`.

---

## Order of work

1. R6-1 (High), (D12 decided). Generation-time, IR tests only.
2. R6-4 (small, mechanical; D14 and Q1 decided), with the T2 tests.
3. R6-2 and R6-3 together (one tagging change: one tag per number type, D13 decided).
4. R6-5, then T1.
5. Docs: `site/docs-src/data-layer.md` (dotted paths in native writes, number tags, error kinds), `CHANGELOG.md`.
