# Data layer: round 19 fixes (a scalar stored as a number is written in its declared type)

**Status (2026-12-14): ready for implementation. No decision needed.**

Findings: `plans/data-layer-release-review.md`, "Round 19". Run on `main` with round 18 (#681) merged, on a throwaway
MongoDB 7. The round looked at scalars stored as numbers through `typeMappings` (`"db": {"store": "long", "epoch":
"millis"}`), the shape of real stores that keep times as numbers.

| # | Finding | Severity |
|---|---|---|
| R19-1 | A scalar with `"db": {"store": "long"}` (also `"int"`, `"double"`) is written as its raw value, so the BSON type depends on the language: the same `1734180000000` / `1734180000` is stored as long/long (Go, Java, Kotlin), long/int32 (Python, Dart) or **double**/int32 (TypeScript) | Medium |
| L19-1 | The epoch date aggregations pass the stored field straight to `$toDate`, which MongoDB refuses for an int32: `Unsupported conversion from int to date` (`DATABASE`) on such a value, while `find` reads it | Low |

| # | Test gap |
|---|---|
| T1 | The IR test `the tag of each field` has no scalar with a numeric `db.store`; the aggregation suites seed `stamp` / `seconds` with the driver, never through `toStore` or a patch |

---

## R19-1. The declared store is ignored for numbers (Medium)

```graphql
scalar Millis
scalar Seconds
type Ev @glEntity(name: "evs") {
  id: ID! @glId
  name: String!
  stamp: Millis!
  secs: Seconds!
}
```

`typeMappings` as in `data_integration_tests/<lang>/aggregate_config.json`: `Millis` is `{"type": <int or Long>, "db":
{"store": "long", "epoch": "millis"}}`, `Seconds` the same with `"seconds"`.

The same update, `patch: {stamp: 1734180000000, secs: 1734180000}`, run through each language's generated client:

| Language | `stamp` stored as | `secs` stored as |
|---|---|---|
| Go, Java, Kotlin | long | long |
| Python, Dart | long | **int32** |
| TypeScript | **double** | **int32** |

The generated `toStore` writes `"stamp": self.stamp` (Python), `"stamp": obj.stamp` (TypeScript), `'stamp': stamp`
(Dart), where a `Long` field gets `GLStore.wide(...)`. The driver then picks the type: Python and Dart write a small int
as int32, Node writes an integer beyond 32 bits as a double. Go, Java and Kotlin are right only because their native
type is 64-bit.

Why it matters:
- The store form differs per language, against the rule that the stored form is identical everywhere.
- Another program reading the collection gets the wrong type: a Java service's `document.getLong("stamp")` throws on a
  double written by a TypeScript service.
- L19-1: a value near 1970 written as int32 makes the date aggregations fail.

**Where.** `lib/src/parser_extensions/gl_grammar_store_extension.dart:29`:

```dart
const _tagsByStore = {
  'objectId': GLStoreTag.objectId,
  'dateTime': GLStoreTag.dateTime,
  'date': GLStoreTag.date,
  'decimal': GLStoreTag.decimal,
};
```

`storeTagOf` (`:85`) returns `_tagsByStore[db.store]`, so `long`, `int` and `double` get no tag. `long` was seen in all
six; `int` and `double` read from the same table, not run.

**Fix.** In the IR only: `'long': GLStoreTag.wide`, `'int': GLStoreTag.whole`, `'double': GLStoreTag.real`. The
serializers already render these tags (`GLStore.wide` / `whole` / `real`) for `Long`, `Int` and `Float`, on `toStore`,
`fromStore`, patches and filters. Check that the patch path (`write_to(update, "stamp", lambda value: value)` in Python
today) gets the encoder from the same tag; if it reads another table, make it use `storeTagOf`.

`validateStoreCodec` (`:101`) returns early for `real` / `whole` / `wide`; keep the JSON-type check for these stores (a
`long` store needs an `Int` JSON type, `_jsonTypeByStore`) by checking it before that return.

## L19-1. Epoch aggregations on a number of another type (Low)

`lib/src/model/gl_mongo_dialect.dart:127`:

```dart
case GLDateForm.epochMillis:
  return {r'$toDate': path};
case GLDateForm.epochSeconds:
  return {r'$toDate': {r'$multiply': [path, 1000]}};
```

`$toDate` takes a long or a double, not an int32. After R19-1 GraphLink writes a long, but a store written by another
program can hold an epoch as int32 (or a double), and round 18 decided numbers are read by value. Seen: `stamp` int32
`86400000` and `-86400000`, `secs` int32 `86400`, refused with `DATABASE`. Realistic seconds (`1734180000`, int32) work
only because `$multiply` by 1000 overflows to a long.

**Fix.** Convert to a long first: `{"$toDate": {"$toLong": path}}` and `{"$toDate": {"$multiply": [{"$toLong": path},
1000]}}`. Update the IR tests that assert the pipeline text.

## T1. Tests

- IR, `test/data_layer/store_serialization_ir_test.dart`, "the tag of each field": add scalars with `db.store` `long`,
  `int`, `double` (red today: `null`).
- Data, in all six (`aggregate` suites, same test name): `a number scalar is stored in its declared type`. Write `stamp`
  and `seconds` through the generated client (a create or an update), then read the BSON type with the driver
  (`{$type: "$stamp"}` is `"long"`). Red today in Python, Dart, TypeScript.
- Data, in all six: `a day is cut from an epoch stored as int32`. Seed `stamp: Int32(86400000)`, `seconds:
  Int32(86400)` with the driver, run `byStamp` and `bySeconds`. Red today.

## Order of work

1. T1 (red).
2. `_tagsByStore`; the patch path check; `validateStoreCodec`.
3. `$toLong` in the epoch conversion.
4. `fvm dart test test/data_layer/`, then the aggregate suites of the six languages.
5. `CHANGELOG.md`: "Data layer: a scalar with `"db": {"store": "long"}` (or `int`, `double`) is stored in that type in
   every language (TypeScript wrote a double, Python and Dart an int32 for small values); date aggregations read an
   epoch stored as int32."
