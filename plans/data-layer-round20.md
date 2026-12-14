# Data layer: round 20 fixes (native writes check and tag a field by how it is stored)

**Status (2026-12-14): findings only. The fix is `plans/data-layer-scalar-kinds.md` (one rule for every place that asks what a scalar holds); implement that plan, it carries the tests below. D1 stays open.**

Findings: `plans/data-layer-release-review.md`, "Round 20". Run on `main` with round 19 (#682) merged, on a throwaway
MongoDB 7 (removed afterwards). The round followed round 19's fix (a scalar stored as a number gets the tag of that
number) into every write path: declared patches and their operators, native arguments, and native literals.

| # | Finding | Severity |
|---|---|---|
| R20-1 | A number literal in a native write on a field whose type is a scalar stored as a number (`"db": {"store": "long"}`) gets no tag: `"secs": 86400` is stored as int32 in every language and `"stamp": 1734180000000` as a **double** in TypeScript, long elsewhere. A `Long` field gets `{"$numberLong": ...}` | Medium |
| R20-2 | A native write accepts any literal on a field whose type is a scalar with a `db.store` (`long`, `int`, `double`, `decimal`, `objectId`, ...) or the built-in `BigDecimal`: `"abc"`, `true`, `1.5` or a `$date` is written and **no read can decode the document** afterwards | Medium |
| L20-1 | A native `$inc` / `$mul` on such a field (a `Millis` stored as `long`, a `BigDecimal`) is refused ("which is not a number"), while the declared patch of the same field offers `inc` and `mul` | Low |

| # | Test gap |
|---|---|
| T1 | `native_write_ir_test.dart` has no scalar with a `db.store` in its model; the native-writes suites map only `DateTime`, `ID`, `Long` |

All three have one cause: the native-write checker decides what a field holds by its GraphQL type name, while the rest of
the data layer asks `storeTagOf`. Round 19 fixed the same split in `toStore`.

Checked and fine: a declared patch on `Millis` (`set`, `inc`, `max`, ...) is tagged `GLStore.wide`; a native `$gl`
argument typed `Millis` is written as long in Python, TypeScript, Go and Dart (the binder builds a field from the argument
and asks `storeTagOf`).

---

## R20-1. Native literals on a scalar stored as a number are not tagged (Medium)

```graphql
scalar Millis
scalar Seconds
type Ev @glEntity(name: "evs") { id: ID! @glId name: String! stamp: Millis! secs: Seconds! }

extend type Mutation @glData(entity: "Ev") {
  resetEvs(name: String!): GLUpdateResult! @glData(native: """
    { "update": "evs", "updates": [ { "q": { "name": {"$gl": "name"} },
      "u": { "$set": { "stamp": 1734180000000, "secs": 86400 } }, "multi": true } ] }
  """)
}
```

`Millis` and `Seconds` mapped as in `data_integration_tests/<lang>/aggregate_config.json` (`"db": {"store": "long",
"epoch": ...}`). Every language embeds the literals bare:

```python
_GL_RESET_EVS = {... "u": {"$set": {"stamp": 1734180000000, "secs": 86400}}, ...}
```
```java
GLDoc.of("$set", GLDoc.of("stamp", 1734180000000L, "secs", 86400))   // 86400 is an Integer
```

Stored types, read with `$type` after the call:

| Language | `stamp` | `secs` |
|---|---|---|
| Python, Go, Dart (run) | long | **int32** |
| TypeScript (run) | **double** | **int32** |
| Java, Kotlin (read: `1734180000000L`, `86400`) | long | **int32** |

A `Long` field with the same literal is written `{"$numberLong": "86400"}` and stored as long everywhere. The docs
(`data-layer.md`, dates) say a scalar stored as `long` "is written as a 64-bit integer in every language"; the native
write paragraph says "a field of another type is left as written". The two now disagree, and the type depends on the
language.

**Where.** `lib/src/parser_extensions/gl_grammar_native_write_types_extension.dart`, `_tag` (`:212`):

```dart
final token = type.firstType.token;
if (value is int && token == 'Long') return {r'$numberLong': value.toString()};
if (value is int && token == 'Int') return {r'$numberInt': value.toString()};
if (value is num && token == 'Float') return {r'$numberDouble': value.toString()};
```

The same `_tag` serves the update operators, pipeline `$set` / `$addFields` and the equalities of an upsert filter, so
all three miss `Millis`.

## R20-2. Native literals on a scalar with a `db.store` are not checked (Medium)

Same `Ev`, plus `price: BigDecimal!` (`"db": {"store": "decimal"}`) and `ref: Ref!` (`"db": {"store": "objectId"}`).
Generated with `glink`, then run (Python) on a document that read fine before:

| Native update | `glink` | Read after the call |
|---|---|---|
| `{"$set": {"stamp": "abc"}}` | accepted | `Ev.stamp: Expected an integer, got 'abc'` |
| `{"$set": {"stamp": {"$date": "2024-01-01T00:00:00Z"}}}` | accepted | `Ev.stamp: Expected an integer, got {'$date': ...}` |
| `{"$set": {"stamp": 1.5}}` | accepted | `Ev.stamp: Expected an integer, got 1.5` |
| `{"$set": {"price": "abc"}}`, `{"$set": {"price": true}}` | accepted | `Item.price: Expected {"$numberDecimal": string} ..., got 'abc'` / `True` |
| `{"$set": {"ref": "abc"}}`, `{"$set": {"ref": 5}}` | accepted | `Item.ref: Expected {"$oid": string} ..., got 'abc'` / `5` |
| `{"$set": {"ref": {"$oid": "65a0...01"}}}` (control) | accepted | reads |
| `{"$set": {"name": 5}}` (control, a `String`) | refused: `a string is expected, got a whole number` | — |

The docs promise the refusal: "`glink` refuses ... a literal of the wrong JSON type". Every following read of the
collection fails, so one wrong literal takes a whole query down.

**Where.** `_misfit` (`:380`) checks `String`/`ID`, `Int`, `Long`, `Float`, `Boolean`, enums, dates (`_isDate` already
reads `scalarCodecs[token]?.db?.store`) and embedded types, then returns `null` for anything else.

## L20-1. `$inc` / `$mul` refused on a scalar stored as a number or a decimal (Low)

```
{"$inc": {"stamp": 1000}}                              → 'stamp' is Ev.stamp, which is not a number: $inc needs a number field
{"$inc": {"price": {"$numberDecimal": "1"}}}           → 'price' is Item.price, which is not a number: ...
```

The declared patch accepts both (`gl_grammar_patch_extension.dart:394` reads `_numericStores` for a `db.store`, and
`_numericTypes` has `BigDecimal`). `_operator` uses `_numbers = {'Int', 'Long', 'Float'}`.

---

## Fix: ask the IR what a field stores

One rule, no per-type patch: inside `_NativeWriteTypes`, the kind of a target comes from `grammar.storeTagOf(field)` (and
the scalar's `db.store` for the stores that have no tag), never from `type.firstType.token` compared to `'Int'` /
`'Long'` / `'Float'`.

1. **A store kind per target.** Add to `GLGrammarStoreExtension` one getter the checker uses, for example
   `GLStoreKind storeKindOf(GLType type)` (`whole`, `wide`, `real`, `decimal`, `objectId`, `date`, `text`, `bool`,
   `document`, `list`, or null for an embedded type, an enum, or a scalar stored as its JSON value). It is built from the
   same tables as `storeTagOf` and `_jsonTypeByStore`, so there is one place that maps a scalar to what is stored. It
   takes a `GLType` because the checker works on element types too (`target.type`, `type.inlineType`).
2. **`_tag`.** Switch on the kind: `whole` → `$numberInt`, `wide` → `$numberLong`, `real` → `$numberDouble`. `Int`,
   `Long` and `Float` keep their tags; `Millis` now gets `$numberLong`. This also covers pipeline updates and upsert
   filters, which call `_tag`.
3. **`_misfit`.** Switch on the kind instead of the token:
   - `whole` / `wide` / `real`: today's rules for `Int` / `Long` / `Float` (an `Int`-typed `whole` keeps the 32-bit
     check, so does a scalar with `"store": "int"`).
   - `decimal`: `{"$numberDecimal": ...}` (see D1).
   - `objectId`: `{"$oid": ...}`. A scalar stored as an `objectId` is not an `ID`, so a plain string is refused: it would
     be stored as text, which `fromStore` refuses (row `ref: "abc"` above).
   - `date`: today's `_isDate` rule, unchanged.
   - `text` / `bool` / `document` / `list` (a scalar with `"store": "string"` ...): the JSON type of `_jsonTypeByStore`.
   - null: today's enum and embedded checks.
4. **`$inc` / `$mul`.** Allowed when the kind is `whole`, `wide`, `real` or `decimal`, the same set as the declared patch
   (`_numericStores`). Rename `_numbers` away or derive it from the kinds, so no list of type names is left in the file.
5. **Leave unchanged:** `_fits` and `_noteSlot` (which arguments fit which field). An argument is already written with the
   tag of its own type, and widening what fits is not needed for these findings.

**D1 (decision).** A bare number on a `decimal` field (`{"$set": {"price": 12.5}}`) is stored as a double today and reads
back (round 18). Recommendation: **refuse it** and ask for `{"$numberDecimal": "12.5"}` in the message, like a date asks for
`{"$date": ...}`. Tagging it for the user would mean choosing the digits from a parsed double. Accepting it as is keeps a
double in a decimal field, against the same-store-form rule.

Docs (`site/docs-src/data-layer.md`, native writes, about line 322): replace "on an `Int` field ... on a `Float` field"
with "on a field stored as a 32-bit integer, a 64-bit integer or a double (an `Int`, `Long`, `Float`, or a scalar whose
`db.store` is `int`, `long` or `double`)", drop "and a field of another type are left as written" for fields, and add
that a decimal field needs `$numberDecimal` and an `objectId` scalar `$oid`. CHANGELOG under Unreleased fixes.

## Tests

**IR, first** (`test/data_layer/native_write_ir_test.dart`). Add to `model` `stamp: Millis`, `price: BigDecimal`,
`ref: Ref`, and to `parse`'s `typeMappings` `Millis` (`"db": {"store": "long"}`), `BigDecimal` (`decimal`), `Ref`
(`objectId`). In the group "a number literal is tagged as the type of its field":
- `{"$set": {"stamp": 86400}}` is written `{"$numberLong": "86400"}`; same in a pipeline `$set` and an upsert equality.
- `"abc"`, `true`, `1.5`, `{"$date": ...}` on `stamp`; `"abc"`, `12.5` on `price`; `"abc"`, `5` on `ref` are refused,
  with the field in the message. `{"$numberLong": "5"}` on `stamp`, `{"$numberDecimal": "1.5"}` on `price`,
  `{"$oid": ...}` on `ref` are accepted.
- `$inc` / `$mul` on `stamp` and `price` are accepted; on `ref` refused.

Each must fail on `main` today (the tag test, the refusals and the `$inc` acceptance all do, per the probes above).

**Suite, in all six** (`data_integration_tests`, `native-writes`, same names in `tests.json`, run `scripts/parity.py`).
Add `Millis` (`"db": {"store": "long", "epoch": "millis"}`) to every `nativew_config.json` and a `deadline: Millis` to
`Job`, plus one operation:

```graphql
resetDeadlines: GLUpdateResult! @glData(entity: "Job", native: """
  { "update": "jobs", "updates": [ { "q": { "rank": { "$gte": 0 } },
    "u": { "$set": { "deadline": 86400000 } }, "multi": true } ] }
""")
```

Test "a number literal on a scalar stored as a number is stored in its declared type": seed a job, run
`resetDeadlines`, count `{"deadline": {"$type": "long"}}` = 1. It fails today in every language (`86400000` fits 32 bits,
so all six write an int32). The refusals (R20-2, L20-1) are generation-time, covered by the IR tests.

Run: `fvm dart test test/data_layer/` (log to a file, grep failures), then `make -C data_integration_tests` for the
native-writes suites of the six languages, red before the fix and green after.
