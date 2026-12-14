# Data layer: round 10 fixes (`isNull` overwrites `eq` and `ne`)

**Status (2026-12-14): ready for implementation. No decision needed.**

Findings: `plans/data-layer-release-review.md`, "Round 10". Round 9 (#673) is merged. Filters are built at run time by
each language's generated `toStore()`, not from a shared template. This round compared what those filters send.
Measured on the generated clients and checked in a throwaway MongoDB 7. Nothing here is a driver or MongoDB fault.

| # | Finding | Severity |
|---|---|---|
| R10-1 | `isNull` is written into the same `$eq` / `$ne` key as `eq` / `ne`, so combining them silently drops `eq` or `ne` (all six). A read returns too much, and an update or a delete changes documents it should not | High |

| # | Test gap |
|---|---|
| T1 | No test combines `isNull` with `eq` or `ne` |

---

## R10-1. `isNull` overwrites `eq` and `ne` (High)

**Bug.** Every filter type with `isNull` (string, number, boolean, ID, enum, date...) also has `eq` and `ne`. The
generated `toStore()` writes `isNull: true` as `operators["$eq"] = null` and `isNull: false` as `operators["$ne"] = null`,
after `eq` and `ne`, so it replaces them. Same code in Java, Kotlin, TypeScript, Python, Go and Dart. Python, measured:

| Filter | Sent | Meant |
|---|---|---|
| `name: {ne: "bob", isNull: false}` ("has a name, not bob") | `{"user_name": {"$ne": null}}` | not bob, not null |
| `name: {eq: "bob", isNull: true}` | `{"user_name": {"$eq": null}}` | nothing can match |
| `age: {ne: 3, isNull: false}` | `{"age": {"$ne": null}}` | not 3, not null |

The first row is a natural query. In a read it returns bob too. In `banUsers(filter, patch)` or a delete it changes or
removes bob's document as well. No error anywhere.

**Where.** The key comes from the dialect: `GLMongoDialect.isNullOperator` (`$eq`) and `isNotNullOperator` (`$ne`) in
`lib/src/model/gl_mongo_dialect.dart:231`. All six serializers render it the same way:
`java_data_serializer.dart:201`, `kotlin_data_serializer.dart:155`, `typescript_data_serializer.dart:218`,
`python_data_serializer.dart:222`, `dart_data_serializer.dart:233`, `go_data_serializer.dart:196`.

**Fix.** Write `isNull` with a key no other filter operator uses: `$not`.

| | Today | After |
|---|---|---|
| `isNull: true` | `{"$eq": null}` | `{"$not": {"$ne": null}}` |
| `isNull: false` | `{"$ne": null}` | `{"$not": {"$eq": null}}` |

Checked on MongoDB 7 with `x`, `y`, `null`, a missing field, `["x"]` and `["y", null]`:
- Alone, each new form matches exactly what the old one did (`null`, missing and `["y", null]` for `true`; `x`, `y` and
  `["x"]` for `false`). The documented meaning does not change.
- Combined: `{"$ne": "x", "$not": {"$eq": null}}` gives `y` only (today `x`, `y`, `["x"]`), and
  `{"$eq": "x", "$not": {"$ne": null}}` gives nothing.
- `$not` is written by no filter today: the generated filters use only `$eq`, `$ne`, `$in`, `$nin`, `$gt`, `$gte`,
  `$lt`, `$lte`, `$regex`, `$options`, `$size` and `$all`.

Steps:
1. **Dialect** (`gl_store_dialect.dart`, `gl_mongo_dialect.dart`): replace the two key getters with one key and one value
   per case: `isNullKey` (`$not`) and `isNullCondition(bool isNull)` (`{"$ne": null}` when true, `{"$eq": null}` when
   false). Update the IR test (`test/data_layer/command_ir_test.dart:116`).
2. **Six serializers**: write `operators[isNullKey] = <the condition as a map literal>` through each language's
   `*CodeGenUtils` / map rendering, in the same `if` / ternary as today.

**Generated code, before and after (Python):**

```python
# before
if self.is_null is not None:
    operators["$eq" if self.is_null else "$ne"] = None
# after
if self.is_null is not None:
    operators["$not"] = {"$ne": None} if self.is_null else {"$eq": None}
```

---

## T1. `isNull` together with `eq` and `ne`

`hardening` (all six), with users named `bob`, `ann`, one with `user_name: null` and one without the field:
- "isNull combines with ne": `name: {ne: "bob", isNull: false}` finds `ann` only.
- "isNull combines with eq": `name: {eq: "bob", isNull: true}` finds nobody.
- "an update with isNull and ne leaves the excluded document": `banUsers(filter: {name: {ne: "bob", isNull: false}},
  patch: {status: BANNED})` changes `ann` only; `bob` keeps his status.

`tests.json`: the three names under `hardening`; `make parity` stays green. The existing `isNull` tests ("isNull also
finds an explicit null", the `complex-schema` `maybeStatus` case) must stay green unchanged: they check that the meaning
is kept.

## Order of work

1. T1 in the six languages (red).
2. Dialect change and its IR test.
3. The six serializers.
4. Run `fvm dart test test/data_layer/` and the six `hardening` and `complex-schema` suites.
5. `CHANGELOG.md`: "Data layer: `isNull` no longer replaces `eq` or `ne` on the same field. `{ne: x, isNull: false}`
   sent only `{"$ne": null}` and matched `x` too, in reads, updates and deletes (all six languages). `isNull` is now
   written as `{"$not": ...}`, with the same meaning."
