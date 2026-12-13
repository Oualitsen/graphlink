# Data layer: round 4 fixes (hardening)

Findings: `plans/data-layer-release-review.md`, "Round 4". Tests: "a dotted argument reads a renamed input field"
(`native-writes`) and "a Long is stored as a 64-bit integer" (`edge-cases`), in all six languages and `tests.json`.
Fix the generator until they pass. Do not change the tests.

Most of this round is generation-time rules: each gets IR tests first (`test/data_layer/native_ir_test.dart`,
`native_write_ir_test.dart`), no integration test, because a refused schema generates nothing.

Rules as before: decisions in the IR, runtime templates in `*_data_runtime_constants.dart` and
`store_runtime_constants.dart`, the same behaviour in every language.

---

## R4-1. An argument can be run as JavaScript (security, most severe)

**Bug.** `glink` accepts a slot where MongoDB runs code:

```json
{ "find": "orders", "filter": { "$where": {"$gl": "code"} } }
{ "$expr": { "$function": { "body": {"$gl": "code"}, "args": [], "lang": "js" } } }
```

The caller's text runs on the server: `sleep(60000)` blocks a connection, `true` matches every document.

**Fix.** In `_markExpressions` (or a walk next to it), fail when a slot sits anywhere under:

- `$where`
- `$function.body`
- `$accumulator.init`, `.accumulate`, `.merge`, `.finalize`

Message: `Query.q: an argument cannot be code ($where); write the code in the command`. A `$where` or `$function`
written fully in the command stays allowed. `$function.args` and `$accumulator.initArgs` / `accumulateArgs` are values
and keep their slots.

**IR tests** (group "code places"): refused for `$where` in a find filter, `$where` in a `$match`, `$function.body`
under `$expr`, `$accumulator.accumulate` in a `$group`; accepted for `$function.args` with a slot, and for a `$where`
with no slot.

## R4-2. An argument can name a collection or a field (security)

**Bug.** The docs say "an argument is always a value, never a field path". These places take a name, and `glink`
accepts a slot in each:

| Place | What the caller picks |
|---|---|
| `distinct.key` | any field of the collection: `key: "passwordHash"` returns every hash |
| `$lookup.from`, `$graphLookup.from`, `$unionWith.coll` (and the string form `{"$unionWith": slot}`) | any collection of the database |
| `$lookup.localField` / `foreignField` / `as`, `$graphLookup.connectFromField` / `connectToField` / `as` / `depthField` | field names |
| `$unwind` (string form and `path`, `includeArrayIndex`) | a field path |
| `$count` | the output field name |
| `$unset` (stage, and the `$unset` stage of a pipeline update) | the fields removed |

**Fix.** Add a third kind to the R3-1 stage table: **names**. A slot in a name place fails:
`Query.q: an argument cannot name a field or a collection ($lookup.from); write it in the command`.

- `keyed(...)` takes `names: {...}` next to `expressions:` and `pipelines:`.
- `$unwind`, `$count` and `$unset` leave `_valueStages` and become name stages.
- `distinct.key` is checked at command level (next to the collection check).
- `$sort` values stay plain values (a direction), and so does `$limit`.

**IR tests** (group "name places"): one refused case per row of the table, plus accepted cases: `$sort` with an `Int`
slot, `$limit` with a slot, `$lookup` with a slot in `let` (an expression).

## R4-3. A dotted argument through a renamed input field is never written (silent data loss)

**Bug.** Round 3 added dotted slots (`{"$gl": "item.sku"}`). The IR checks the path with GraphQL names, but the
binder looks the path up in the **stored** form of the argument (`ItemIn.toStore` writes `s`, not `sku`). So:

```json
"u": { "$set": { "items.0.s": {"$gl": "item.sku"}, "items.0.qty": {"$gl": "item.qty"} } }
```

writes `qty` and silently drops `sku`. The update is not empty, so nothing throws. The new test shows it in all six:
`items[0].s` stays `a`, and `items[0].note.t` is never written.

Also accepted today, all silently null at runtime:
- a path to a field that does not exist (`item.nope`)
- a path through a scalar (`id.x`)
- a path through a list (`items.sku`)

**Fix (IR only, no runtime change).** In `nativeOperationOf`, for each dotted slot:

1. Walk the path from the argument through input types: every step but the last must be an input field that is
   not a list. A missing field fails: `the slot 'item.nope': ItemIn has no field 'nope'`. A scalar or list step fails:
   `the slot 'id.x': 'id' is not an input object`.
2. Rewrite the slot to stored names in the template (`item.s`, `item.note.t`), using `storedNameOf` on input fields
   (the same name `toStore` writes).
3. Keep `_nullableStep` (D6, D7) on the GraphQL path. It must run on the path before the rewrite, or learn the stored
   names.

**IR tests:** the rewrite (`item.sku` → `item.s`, `item.note.text` → `item.note.t`); refused missing field, scalar
step, list step. **Integration test:** "a dotted argument reads a renamed input field" (`setFirstItem` in
`schema/native_writes.graphql`).

## R4-4. A native write can make documents unreadable (decision D9)

**Bug.** Each of these is accepted, and each leaves documents that no read can decode
(`Order.status: String!`, `amount: Float`):

```json
"u": { "$unset": { "status": "" } }
"u": { "$set": { "status": null } }
"u": { "$rename": { "status": "old" } }
"u": { "$set": { "status": 5 } }
"u": { "$set": { "amount": {"$gl": "s"} } }          // s: String!
"u": [ { "$unset": "status" } ]
```

The same holds for an upsert whose query sets `status` and whose update unsets it (the D7 check counts the query
equality and misses the `$unset`).

**D9 (to decide).** How far should `glink` type-check a native write? Recommended:

- Refuse `$unset`, `$rename` (the source key), and a literal `null` on a **required** stored field. This includes the
  `$unset` stage and `$set: null` in a pipeline update.
- Refuse a slot whose type does not fit the stored field: a scalar must be the same scalar (`ID` and `String` are the
  same family), an enum the same enum. An input written to an embedded field must have the embedded type's required
  fields, with the same types.
- Refuse a literal of the wrong JSON type (`5` into a `String`, `"x"` into an `Int`).
- Resolve keys with stored names, dotted ones included. Steps like `.0`, `.$`, `.$[]` and `.$[i]` go into the list
  element.
- A key that names no stored field stays allowed (legacy data, fields outside the schema).
- An expression in a pipeline update is not typed (only its literals and `null`).

**IR tests** (group "writes keep documents readable"): each line above refused, plus accepted cases: `$unset` of an
optional field, `$set` of an `ID` from a `String`, an unknown key, `$inc` on a `Float`.

## R4-5. TypeScript writes a Long as a double and rounds big ones without a word

**Bug.** `js-bson` writes a JS number outside the int32 range as a **double**. So `Counter.hits = 9000000000`
written by TypeScript is stored as a double, while the five other languages store an int64. The new test checks
`{ hits: { $type: "long" } }`. Also:

- `hits: 2 ** 53` is accepted, though above 2^53 a number has already lost digits.
- `hits: 1e20` is accepted, and then no TypeScript read can decode it (`Counter.hits: expected integer, got number`).
  Java and Kotlin cannot decode it either.

**Fix (TypeScript only).**

1. The IR already knows the GraphQL type of each stored field. A `Long` field (64-bit) gets `GLStore.long(value)` in
   `toStore`, in patches (`set`, `inc`, `min`, `max`, `mul`) and in filters, in place of `GLStore.whole`.
2. `GLStore.long` refuses a number that is not `Number.isSafeInteger` ("is beyond 2^53 and would lose digits"), and
   tags the value `{ $numberLong: "9000000000" }`.
3. The adapter turns the tag into `Long.fromString(...)`, as it does for `$numberDecimal` today.
4. Reading: a `Long` object from the driver (beyond 2^53) fails naming the field and saying why:
   `Counter.hits: 1152921504606846977 is beyond 2^53 and cannot be read exactly in TypeScript`.

Optional, same cost: `GLStore.whole` refuses a non-safe integer for `Int` too. This is not a 32-bit check, so the
earlier decision is unchanged.

## R4-6. An element edit on an optional list fails half-way (decision D10)

**Bug.** `glink` accepts element edits (`lines.$[e0]`) on an optional list (`lines: [Line!]`). When a matched document
has no list or a null list, MongoDB stops with `The path 'lines' must exist in the document in order to apply array
updates`. Checked in MongoDB: `updateMany` had already changed the first document, and the third was not changed. The
same happens with `updateAll` (`$[]`), and with an optional list inside the element (`lines.$[e0].tags.$[e1]`).

**D10 (to decide).** Options:

- **(a) Recommended.** When the edited list is optional, add `{lines: {$type: "array"}}` to the document filter at
  runtime, and `{"e0.tags": {$type: "array"}}` to the outer element's array filter for an inner list. A document
  without the list has no element to change. Document it: such a document is not matched by that write, its other
  changes included.
- (b) Refuse element edits on optional lists at generation time. Simpler, but it blocks real schemas, where embedded
  lists are often optional.
- (c) Document only.

**Test** after the decision: "an element edit on an optional list skips a document without it" (`element-edits`,
six languages; needs an optional embedded list with a filter and a patch in `schema/complex.graphql`).

## Nits

- **N1.** The native upsert check refuses `"$set": {"$gl": "order"}` (a whole input) with "Order.customerId is
  required", though the input's non-null fields are all written. It also ignores the equalities inside a top-level
  `$and` of the query, which MongoDB does insert. Count both: the non-null fields of the input (stored names), and
  the `$and` members' equalities.
- **N2.** The TypeScript read error for an int64 beyond 2^53 says `expected integer, got object`; see R4-5 step 4.

## Order of work

1. R4-1 and R4-2 (security, IR only, IR tests first).
2. R4-3 (IR rewrite, then the integration test).
3. R4-5 (TypeScript runtime).
4. R4-4 and R4-6 once D9 and D10 are decided.
5. Docs (`site/docs-src/data-layer.md`, "Native queries and writes" and "Changing elements of a list").
