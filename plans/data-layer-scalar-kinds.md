# Data layer: one answer to "what does this scalar hold" (number scalars)

**Status (2026-12-14): plan, two decisions (D1, D2) with recommendations. Fixes R20-1, R20-2, L20-1
(`plans/data-layer-round20.md`) and replaces that plan's "Fix" section.**

## Goal

A custom scalar that holds a number (`Millis`, `Seconds`, `Cents`, a counter) works like `Int`, `Long`, `Float` or
`BigDecimal` everywhere in the data layer:

- written with the tag of its number type in every language, in `toStore`, patches, native literals and upsert filters;
- range filters (`gt`, `gte`, `lt`, `lte`), sort, `min` / `max` (patch and aggregation);
- `inc` / `mul` in patches and in native writes;
- `sum`, `avg`, `stdDev*` in aggregations;
- a native literal of another type refused at generation.

## Where we are

"Is this a number / ordered / a date?" is answered in seven places, each with its own list:

| Place | Question | How it decides today | Millis (`db.store: long`) | Count (`jsonType: Int`, no `db`) |
|---|---|---|---|---|
| `gl_grammar_store_extension.dart` `storeTagOf` | the write tag | `db.store` (since #682), else type name | `wide` | none: written raw |
| `gl_grammar_patch_extension.dart:394` | `inc` / `mul` | `db.store` in `_numericStores`, else `_numericTypes` | yes | **no** |
| `gl_grammar_patch_extension.dart:397`, `gl_grammar_filter_extension.dart:248` | `min` / `max`, `gt` / `lt` | `db.ordered` (default false), else `_orderedTypes` | **no** unless `"ordered": true` | **no** |
| `gl_grammar_sort_extension.dart:95` | sortable | `db.ordered`, else `_sortableBuiltIns` | **no** unless `"ordered": true` | **no** |
| `gl_grammar_aggregate_extension.dart` `_kindOf`, `_dateFormOf`, `_isOrdered` | number, time | type name; `db.epoch` for time | time (epoch) | **other**: no `sum` |
| `gl_grammar_native_write_types_extension.dart` `_numbers`, `_tag`, `_misfit` | tag, check, `$inc` | type name only | **untagged, unchecked, no `$inc`** (R20) | same |
| `gl_grammar_store_extension.dart` `validateStoreCodec` | `jsonType` fits `store` | `_jsonTypeByStore` | ok | not checked |

The `Count` column was checked by generation (Python): `"n": self.n` in `to_store`, its filter has only `eq ne in nin
isNull`, its update type only `setOnInsert`. Its BSON type then depends on the driver, as in R19-1 (read, not run).

Each round found one of these places. This plan replaces the seven lists with one.

## D1. Do we add a config key? (decision)

You proposed a key saying "this scalar is a number". The information is already in the config: `"db": {"store":
"long"}` (or `int`, `double`, `decimal`) says the scalar is stored as a number. A second key could contradict it
(`"store": "string", "number": true`).

**Recommendation: no new key. The store is the declaration.**
- `"db": {"store": "int" | "long" | "double" | "decimal"}` makes a number scalar. `Millis`, `Seconds` and `Cents`, as
  configured in the suites today, get every number operation with no config change.
- A scalar with no `db` and `"jsonType": "Int"` or `"Double"` is a number too, stored as `long` / `double` (it is
  stored as its JSON value today, which a driver writes as int32, int64 or double). So `Count` above needs no `db`.
- `"ordered"` stays only for scalars that are not numbers or dates (a `string` store that sorts, such as `"A-0001"`
  codes). On a number or a date store it is implied. `"ordered": false` there fails at config load: a number is always
  ordered.

Alternative, if you want it explicit: `"db": {"store": "long", "kind": "number"}`, required for number operations, and
refused unless the store is a number store. It adds nothing the store does not say, and configs that work today would
need the key to keep `inc` on `Cents`. Not recommended.

## The rule

One IR function, in `gl_grammar_store_extension.dart`:

```dart
enum GLValueKind { int32, int64, double, decimal, dateTime, isoDate, objectId, text, bool, document, list }

/// What a value of [token] is in the store: built-ins by name, a custom scalar by its db.store, else its jsonType.
GLValueKind? valueKindOf(String token);
```

| Source | Kind |
|---|---|
| `Int` / `Long` / `Float` / `BigDecimal` | `int32` / `int64` / `double` / `decimal` |
| `DateTime` / `Date` | `dateTime` / `isoDate` |
| `String`, `ID` | `text` (an `ID` on `@glId` stays `objectId`, by field, as `storeTagOf` does) |
| `Boolean` | `bool` |
| scalar with `db.store` | `int`→`int32`, `long`→`int64`, `double`→`double`, `decimal`, `dateTime`, `date`→`dateTime` (as today's tag), `objectId`, `string`→`text`, `bool`, `document`, `list` |
| scalar without `db` | by `jsonType`: `Int`→`int64`, `Double`→`double`, `String`→`text`, `Bool`→`bool`, `Map`→`document`, `List`→`list`; no `jsonType`: null (as today) |
| enum, embedded type | null (their own rules) |

Then three getters on top of it, the only questions the checks ask:

- `isNumberKind(kind)`: `int32`, `int64`, `double`, `decimal`.
- `isOrderedToken(token)`: a number, `dateTime`, `isoDate`, or `db.ordered == true`. `String` and `ID` stay out (no range filters today), as in `_orderedTypes`.
- `timeFormOf(token)`: today's `_dateFormOf` (a `long` store with `epoch` is a time *and* an `int64`).

`storeTagOf` becomes a mapping from the kind (`int32`→`whole`, `int64`→`wide`, `double`→`real`, `decimal`,
`dateTime`, `objectId`) plus today's `@glId` rule.

## Changes, place by place

1. **Store tag** (`storeTagOf`): from the kind. New: a no-`db` scalar with `jsonType: Int` / `Double` gets `wide` /
   `real`. `validateStoreCodec` keeps checking `jsonType` against `store`.
2. **Patch** (`_scalarUpdateOperators`): `inc` / `mul` when `isNumberKind`; `min` / `max` when `isOrderedToken`. Remove
   `_numericTypes` and `_numericStores`.
3. **Filter** (`isOrderedType`): `isOrderedToken`. Remove `_orderedTypes`. New: `Millis` gets `gt` ... `lte` without
   `"ordered": true`.
4. **Sort** (`_isSortable`): enum, `@glId`, `String`, `ID`, `Boolean` (as today), or `isOrderedToken`. Remove `_sortableBuiltIns`.
5. **Aggregation** (`_kindOf`): from the kind (`int32` / `int64` → integer, `double` → float, `decimal`), time first
   when `timeFormOf` is set, as today (an epoch scalar keeps its date cuts, and `sum` / `avg` stay refused on it).
   **D2** below for the result type of `sum`.
6. **Native writes** (`_NativeWriteTypes`):
   - `_tag`: `int32` → `$numberInt`, `int64` → `$numberLong`, `double` → `$numberDouble` (R20-1). Covers update
     operators, pipeline `$set` / `$addFields`, upsert equalities.
   - `_misfit`: by kind. Numbers as today for `Int` / `Long` / `Float` (an `int32` keeps the 32-bit limit); `decimal`
     needs `{"$numberDecimal": ...}` (a bare number refused: round 20 D1, to confirm); `objectId` needs `{"$oid": ...}`
     unless the type is `ID`; `text` / `bool` / `document` / `list` the JSON type; `dateTime` / `isoDate` as `_isDate`
     today (R20-2).
   - `$inc` / `$mul`: `isNumberKind` (L20-1). Remove `_numbers`.
   - `_fits` / `_noteSlot` (which argument fits which field): number families by kind instead of name, so an `Int`
     argument written to a `Millis` field is tagged `wide`, like an `Int` into a `Long` today. The strict rule for inputs
     stays (an input member keeps its own number kind).
7. **Not changed:** count result types (`Int` / `Long`), resolved-field keys (`_matchableKeys`: a number scalar as a
   generated join key needs equal values in every language's maps, a separate question), OpenAPI.

After this, `rg "'(Int|Long|Float|BigDecimal)'" lib/src/parser_extensions/gl_grammar_{patch,filter,sort,aggregate,native_write_types}_extension.dart`
finds only the built-in rows of `valueKindOf` and the aggregation result types. Add that as a test (below) so a new
list cannot come back.

## D2. The result type of `sum` on a number scalar (decision)

`sum(price)` where `price: Cents` (`decimal`). Recommendation: accept the scalar itself (`Cents`) **or** the built-in
of its kind (`BigDecimal`, `Long` for `int32` / `int64`, `Float` for `double`). `avg` and `stdDev*` keep `Float` (or
`BigDecimal` for a decimal), since an average of cents is not cents. `min` / `max` keep the source type, as today.

## Tests

IR first, inline schemas, each failing on `main` today:

- `test/data_layer/scalar_kind_ir_test.dart` (new): `valueKindOf` for every row of the table, including a no-`db`
  `jsonType: Int` scalar and `"ordered": false` on a `long` store refused at config load.
- Patch: `Millis` and `Count` get `inc`, `mul`, `min`, `max`; a `string` store without `ordered` gets none.
- Filter and sort: `Millis` and `Count` get `gt` ... `lte` and a sort value without `"ordered": true`.
- Aggregation: `sum` / `avg` on `Cents` and `Count` accepted with D2's types; on `Millis` (epoch) still refused.
- Native writes: the round-20 cases (`plans/data-layer-round20.md`, "Tests"), plus an `Int` argument written to a
  `Millis` field bound as `wide`.
- No name lists: the `rg` above as a test over the five files, allowing only `valueKindOf`'s built-in rows and the
  aggregation result types.

Existing IR tests that expect `Millis` without range filters, or a refusal of `$inc` on a scalar, change with the rule;
list each in the PR.

Suite, in all six languages, same names in `tests.json`, `scripts/parity.py` OK:

- `native-writes`: round 20's "a number literal on a scalar stored as a number is stored in its declared type".
- `aggregate`: "a number scalar is incremented and sorted": `retimeSales` with a `stamp: {inc: 1000}` patch, then
  `$type` long and the value; a `byStamp` sort descending on `Millis`.
- `edge-cases`: "a scalar with an Int JSON type is stored as a 64-bit integer": add `Count` (`jsonType: Int`, no `db`)
  to an entity in `complex.graphql`, write `5` through `toStore`, count `$type: "long"` = 1. Fails today in Python and
  Dart (int32), passes elsewhere.

Docs: `site/docs-src/data-layer.md`, the custom scalar section (number scalars, `ordered` only for the rest), the patch
operators line, the native-write literal paragraph (round 20). CHANGELOG under Unreleased: the new filter, sort and patch
members are additive, but a no-`db` `jsonType: Int` scalar is now stored as a 64-bit integer (old documents still read,
round 18).

Run `fvm dart test test/data_layer/` (log to a file, grep failures), regenerate every suite client
(`make -C <lang> generate-aggregate` and the others), then the six suites, red before and green after.
