# Data layer: round 5 fixes (hardening)

Findings: `plans/data-layer-release-review.md`, "Round 5". Test: "a small Long is stored as a 64-bit integer"
(`edge-cases`), in all six languages and `tests.json`. It fails in Python and Dart. Fix the generator until it passes.
Do not change the test.

R5-1, R5-2 and R5-5 are generation-time rules: IR tests first (`test/data_layer/native_write_ir_test.dart`), no
integration test, because a refused schema generates nothing.

Rules as before: decisions in the IR, runtime templates in `*_data_runtime_constants.dart` and
`store_runtime_constants.dart`, the same behaviour in every language.

Scratch schemas used below (`Order` is the entity):

```graphql
type Item { sku: String! qty: Int! }
input ItemIn { sku: String qty: Int! }
type Order @glEntity(name: "orders") { id: ID! @glId name: String! status: Status! tags: [String!]! items: [Item!]! at: DateTime }
```

---

## R5-1. A native write can store null one level down (unreadable documents)

**Bug.** The round 4 check (`_fits` in `gl_grammar_native_write_types_extension.dart`) ignores nullability. Each of these
is accepted:

```json
"u": { "$push": { "items": {"$gl": "i"} } }        // i: ItemIn!   ItemIn.sku is nullable, Item.sku is required
"u": { "$set": { "tags": {"$gl": "t"} } }          // t: [String]!  tags is [String!]!
"u": { "$set": {"$gl": "o"} }                      // o has a nested input with a nullable field mapped to a required one
```

Read in the generated TypeScript:

- `ItemIn.toStore` leaves out a null `sku`, so the pushed element is `{qty: 1}`, and `Item.sku` is required.
- `GLDbBinder.bind` writes a list argument as it is, so `["a", null]` is stored, and `tags` holds `String!`.

**Fix.** `_fits` checks nullability **below the top level**:

- A list element: `[String]` does not fit `[String!]`.
- An input field written into an embedded type: `sku: String` does not fit `Item.sku: String!`.

The top-level value keeps ignoring nullability, because the binder drops a null slot and nothing is written.

**IR tests** (group "writes keep documents readable"): the three lines above refused; accepted: `[String!]!` into
`[String!]!`, `ItemOk { sku: String! }` pushed into `items`, a nullable `String` slot into `name: String!` (top level).

## R5-2. A pipeline update can still remove required fields

**Bug.** Accepted:

```json
"u": [ { "$project": { "name": 0 } } ]     // removes the required name
"u": [ { "$project": { "name": 1 } } ]     // keeps only _id and name
"u": { "$unset": { "items.0": "" } }        // MongoDB sets the element to null: [null, ...] in [Item!]!
```

`$replaceWith` and `$replaceRoot` are already refused ("would replace the whole document").

**Fix.**

1. Refuse `$project` in a pipeline update with the same message as `$replaceWith`. `$set`, `$addFields` and `$unset`
   do the same work.
2. `$unset` (operator and stage) of a path that ends in an element step (`.0`, `.$`, `.$[]`, `.$[i]`) is refused when
   the element type is non-null. Message: `'items.0' would leave null in [Item!]: use $pull`. In `_remove`,
   `target.required` is `!element && ...` today, so an element target is never checked.

**IR tests:** the three lines refused; `$unset` of `items.0` accepted when `items: [Item]`.

## R5-3. Python and Dart store a small Long as a 32-bit integer

**Bug.** pymongo and mongo_dart write an `int` that fits 32 bits as int32. So `Counter.hits = 5` is stored as int32
by Python and Dart, and as int64 by Java, Kotlin, Go and TypeScript. Round 4's test used `9000000000`, which does not
fit 32 bits, so it passed everywhere. Effects:

- a `$jsonSchema` validator with `bsonType: "long"` refuses the write;
- `{ $type: "long" }` misses those documents;
- one field holds two BSON types.

The new test writes `hits: 5` through `createCounter` (insert) and `hits: 7` through `saveCounter` (patch, upsert),
then counts `{ hits: { $type: "long" } }`.

**Fix (Python and Dart), like TypeScript in round 4:**

1. `GLStore.wide` tags the value: `{"$numberLong": "5"}`.
2. The adapter turns the tag into `bson.Int64(int(content))` (Python, next to `$numberDecimal`,
   `python_data_runtime_constants.dart` ~669) and `Int64(int.parse(content))` from `fixnum` (Dart, ~717). Both
   adapters already read the value back as a plain int.
3. Add `$numberLong` to the tag sets that list `$oid`, `$date`, `$numberDecimal` (Python ~127, Dart ~103), and check
   the same in filters and patches (`set`, `inc`, `min`, `max`, `mul`).

## R5-4. An upsert with an element edit can never insert (decision D11)

**Bug.** `saveBaskets(filter, patch)` (an upsert) accepts `lines: { updateAll: ... }` or `{ update: ... }`. When no
document matches, MongoDB tries to insert and stops: `The path 'lines' must exist in the document in order to apply
array updates` (checked in `mongosh`, for `$[]` and for `$[e0]`). With the D10 guard, a document without the optional
list does not match either, so `save` fails where `update` skips it. The caller gets a raw MongoDB error.

**D11 (to decide).** Options:

- **(a) Recommended.** The client refuses an element edit in an upsert before sending it:
  `saveBaskets: an element edit cannot be inserted; use an update for 'lines'`. Same rule as `requireInsertable`: an
  upsert must be able to insert. Runtime, because the same patch type serves updates and upserts.
- (b) Send it, and turn MongoDB's error into that message. Keeps the case where a document exists, but the same call
  works or fails depending on the data.
- (c) Document only.

**Test** after the decision: "an upsert refuses an element edit" (`element-edits`, six languages, schema
`complex.graphql` needs an upsert on `Basket`).

## R5-5. Update operators the check does not know

**Bug.** Accepted, each leaves a value no read can decode:

```json
"u": { "$currentDate": { "name": true } }    // a date in a String
"u": { "$rename": { "age": "nick" } }        // an Int moved into a String
"u": { "$set": { "status": "NOPE" } }        // not a value of Status
"u": { "$set": { "at": "yesterday" } }       // a string in a DateTime
```

The native read side refuses an unknown stage. The write check ignores an unknown operator.

**Fix.** Make the write check a table of operators, each with its rule. An operator not in the table is refused
(`$bit` and others can be added when needed):

| Operator | Rule |
|---|---|
| `$set`, `$setOnInsert`, `$min`, `$max` | as today |
| `$inc`, `$mul` | as today |
| `$push`, `$addToSet` | as today |
| `$unset` | as today, plus R5-2 |
| `$rename` | the source as today; the destination, when it names a stored field, has the source's type |
| `$pull`, `$pullAll`, `$pop` | a list field; `$pullAll` values typed as elements |
| `$currentDate` | a `DateTime` or `Date` field |

And two literal rules in `_misfit`: an enum literal is one of the enum's values, and a `DateTime` or `Date` literal is
`{"$date": ...}` (a string is refused).

**IR tests:** the four lines refused; accepted: `$currentDate` on `at`, `$pull` on `tags`, `$set` of `status: "OPEN"`.

---

## Order of work

1. R5-3 (the failing test).
2. R5-1, R5-2, R5-5 (one file, IR tests first).
3. R5-4 after D11.
4. Docs: `site/docs-src/data-layer.md`, "Native queries and writes" (what the write check refuses) and "Changing
   elements of a list" (upserts, after D11).
