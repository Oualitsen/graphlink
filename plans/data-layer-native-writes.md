# Data layer: native writes (MongoDB)

Decided with the user on 2026-12-11. Extends `data-layer-native-queries.md` (read it first, its rules hold unless
changed here) to `update`, `delete` and `findAndModify`. Java first, then the other five data clients. IR tests first.
Also read `data-layer-mongo.md` ("Mutations", "Patches", "findAndModify") and `data-layer-vision.md` (principles 11, 12).

## Goal

A mutation whose MongoDB write command is written by hand in the schema. It is the escape hatch for whatever declared
patches can't express yet, element edits in embedded lists included (`$[i]` + `arrayFilters`), until those get their
own declared form.

```graphql
input OrderItemInput { sku: String! @glField(name: "s")  qty: Int!  addedAt: DateTime! }

extend type Mutation @glData(entity: "Order") {
  markPaid(id: ID!, at: DateTime!): GLUpdateResult! @glData(native: """
    { "update": "orders", "updates": [ {
        "q": { "_id": {"$gl": "id"} },
        "u": { "$set": { "status": "PAID", "paidAt": {"$gl": "at"} } } } ] }
  """)

  setItemQty(id: ID!, sku: String!, qty: Int!): GLUpdateResult! @glData(native: """
    { "update": "orders", "updates": [ {
        "q": { "_id": {"$gl": "id"} },
        "u": { "$set": { "items.$[i].qty": {"$gl": "qty"} } },
        "arrayFilters": [ { "i.s": {"$gl": "sku"} } ] } ] }
  """)

  addItem(id: ID!, item: OrderItemInput!): GLUpdateResult! @glData(native: """
    { "update": "orders", "updates": [ { "q": { "_id": {"$gl": "id"} }, "u": { "$push": { "items": {"$gl": "item"} } } } ] }
  """)

  saveTotals(id: ID!, total: Float!): GLUpsertResult! @glData(native: """
    { "update": "orders", "updates": [ { "q": { "_id": {"$gl": "id"} },
        "u": [ { "$set": { "total": {"$gl": "total"}, "updatedAt": "$$NOW" } } ], "upsert": true } ] }
  """)

  purgeCancelled(before: DateTime!): GLDeleteResult! @glData(native: """
    { "delete": "orders", "deletes": [ { "q": { "status": "CANCELLED", "createdAt": {"$lt": {"$gl": "before"}} }, "limit": 0 } ] }
  """)

  claimNext(worker: String!): Job @glData(entity: "Job", native: """
    { "findAndModify": "jobs", "query": { "status": "PENDING" }, "sort": { "createdAt": 1 },
      "update": { "$set": { "status": "RUNNING", "worker": {"$gl": "worker"} } }, "new": true }
  """)
}
```

## Decisions

| Topic | Decision |
|---|---|
| Commands | `update`, `delete`, `findAndModify`. No `insert`: the built insert already writes through `toStore` |
| Placement | Write commands on `Mutation` only, read commands on `Query` only; the other way round is an error. Changes check 6 of native queries |
| One statement | `updates` / `deletes` hold exactly one statement, so the adapter maps it onto `updateOne` / `updateMany` and `deleteOne` / `deleteMany`. More than one is an error |
| Flags are literals | `multi`, `upsert`, `limit`, `remove`, `new` are written out, never slots: they decide the driver call and the return type at generation time |
| Defaults | MongoDB's own. `multi` absent means one document; `new` absent means the document before the change. GraphLink never adds or changes a key |
| Return type | update → `GLUpdateResult`; update with `"upsert": true` → `GLUpsertResult` (a mismatch either way is an error); delete → `GLDeleteResult`; findAndModify → a nullable entity or stored type. Same result types and adapter result maps as built mutations |
| findAndModify | `update` or `"remove": true`, exactly one. Its `fields` gets the projection check of a native `find` (check 12). Resolvers run on the returned document, as for the built findAndModify |
| Update forms | An update document (`$set`, `$inc`, `$push`, `$pull`, `$addToSet`, `$unset`, …) or a pipeline (`u` as a list, decided 2026-12-11). Nothing that replaces the whole document: a replacement document (keys without `$`) and the pipeline stages `$replaceRoot` / `$replaceWith` are errors |
| `$out` / `$merge` | Still rejected in `aggregate`, out of this plan (they write to a collection the collection check can't see) |
| Empty filter | Decided 2026-12-11: same guard as built writes. A bound `q` / `query` left empty (null slots remove keys) throws at runtime before the adapter is called, unless the field has `@glAllowEmptyFilter`. A filter written as `{}` without it is a generation error. `@glAllowEmptyFilter` becomes allowed on native writes (changes check 11) and stays an error on native reads |
| Empty update | An update document or pipeline left empty after binding throws, as an empty built patch does |
| Object arguments | See "Input arguments" |

### Keys allowed (rule 4 of native queries)

| Command | Keys |
|---|---|
| `update` | `updates`; in the statement: `q`, `u`, `multi`, `upsert`, `arrayFilters` |
| `delete` | `deletes`; in the statement: `q`, `limit` (`0` or `1`) |
| `findAndModify` | `query`, `sort`, `update`, `remove`, `new`, `upsert`, `fields`, `arrayFilters` |

`ordered`, `writeConcern`, `collation`, `hint`, `let`, `bypassDocumentValidation` are errors until someone needs one, each
with a test.

## Input arguments

Decided 2026-12-11 (option A). Native writes accept an `input` argument (and a list of one, for `$push` with `$each`) to
write an object, typically an embedded element. The input describes its own stored form; it is not linked to any type.

- **Keys**: the input's field names, or `@glField(name:)` on an input field. `@glField` is allowed on the fields of an
  input reached from a native write argument (nested inputs included) and stays an error on every other input
  (`validateEntities`, `gl_grammar_entity_extension.dart`).
- **Values**: each field encoded by its own GraphQL type, as native scalar arguments are (`DateTime` → `$date`,
  `BigDecimal` → `$numberDecimal`, enum → stored value, scalar codecs). A nested input is a nested map, a list a list.
  An `ID` field inside an input is a string: there is no `@glId` to take a codec from; use an `ObjectId` scalar for an
  ObjectId.
- **Nulls**: a null input field is left out of the written object (the replace rule: absent, not null).
- **No shape check** against the stored type the value lands in. The author is responsible, as for `aggregate` output;
  a wrong shape fails when strict decoding reads it back.
- **Only `toStore`** is generated on the input. No JSON.
- **One role per input**: an input used as a native write argument can't also be a `@glFilter`, `@glPatch`, insert or
  replace input. The same object would be written with two different sets of names (the entity's renames there, its own
  here). Error naming both uses; the fix is a second input.
- `@glMapsTo` plays no part (decided 2026-12-11: it keeps its single role).
- A `COLUMNS` embedded type can't be written as one object: write its columns in the text with scalar slots. Documented,
  not checked.
- Native reads keep scalars, enums and lists of them.

## Generation checks (added to the native-query checks)

Each message names the field and says how to fix it.

1. A write command on `Query`, or a read command on `Mutation`.
2. `updates` / `deletes` missing, not a list, or not exactly one statement.
3. `q` / `u` missing in an update statement, `q` / `limit` missing in a delete statement; `limit` not `0` or `1`.
4. A flag (`multi`, `upsert`, `limit`, `remove`, `new`) given as a slot or with a non-boolean (non-number for `limit`)
   value.
5. findAndModify with both or neither of `update` and `remove: true`.
6. A replacement: `u` / `update` with a key that doesn't start with `$`, or a pipeline with `$replaceRoot` /
   `$replaceWith`.
7. The return type doesn't fit (table above).
8. A literal empty filter without `@glAllowEmptyFilter`.
9. Input arguments: `@glField` on an input outside native write arguments; an input with a second role.

## Runtime

- Binder: unchanged rules (a slot bound to null removes its key, an emptied map or list is removed). Then, before the
  adapter: empty filter guard, empty update guard.
- Generated method: encodes scalar arguments as today and input arguments with their `toStore`, binds,
  executes `adapter.execute(GLDoc.of("native", <bound command>))`, and decodes the result map like the built mutation of
  the same kind.
- `GLMongoAdapter.execute`, `native` branch, dispatching on the command name:
  - `update`: `updateOne` / `updateMany` by `multi`, with `UpdateOptions` (`upsert`, `arrayFilters`); the update as a
    document or as a list of stages. Returns `{matched, modified}` and `upsertedId` for an upsert.
  - `delete`: `deleteOne` (`limit: 1`) / `deleteMany` (`limit: 0`). Returns `{deleted}`.
  - `findAndModify`: `findOneAndUpdate` (`sort`, `projection` from `fields`, `upsert`, `returnDocument` from `new`,
    `arrayFilters`) or `findOneAndDelete` (`sort`, `projection`). Returns `{document}`.
- User-written adapters must handle the new commands; say so in the `GLDbAdapter` doc.

## Steps

1. **IR tests**, `test/data_layer/native_write_ir_test.dart` (inline `const` schemas): every example above parses into
   the right `GLNativeOperation` (command, statement, flags, result kind); each generation check fails with its message;
   `@glAllowEmptyFilter` accepted on a native write and rejected on a native read; input arguments (keys with and without
   `@glField`, nested input, list of input, codecs, `@glField` rejected elsewhere, second role rejected).
2. **IR**: extend `gl_grammar_native_extension.dart` (command enum, statement and flags on `GLNativeOperation`, the
   checks), the `@glField` rule for native write inputs, and the input encoding plan (stored name and store tag per
   field, decided on the IR).
3. **Java runtime and serializer**: adapter branch, empty guards, input `toStore`, the method per kind. Binder cases in
   `data_integration_tests/cases/binder_cases.json` for an emptied `u` and an emptied pipeline stage.
4. **Integration**, `schema/native_writes.graphql` + `NativeWritesTest.java` against Mongo: `$set` one and many; an
   element update with `arrayFilters`; `$push` of an input with a renamed field and a `DateTime`; `$push` with `$each`
   of a list of inputs; a pipeline update; upsert with `upsertedId`; deleteOne and deleteMany; findAndModify update with
   `new` true and false, and remove; resolvers on a findAndModify result; the empty filter guard (a null argument) and
   `@glAllowEmptyFilter`; the empty update guard.
5. **Other data clients**: Kotlin, TypeScript, Python, Go, Dart, following Java, each with its integration test.
6. **Docs and CHANGELOG**: the native page gets writes; update `data-layer-native-queries.md` (checks 6 and 11, the
   "Writes come later" line) with a pointer here.

## Out of this plan

- `insert`, `$out` / `$merge`, several statements per command (`bulkWrite`), write concern, transactions.
- Declared element edits in embedded lists (next plan); native writes cover them until then.

## Built (2026-12-11)

Steps 1 to 5, in the six data clients: IR tests `test/data_layer/native_write_ir_test.dart`, integration schema
`data_integration_tests/schema/native_writes.graphql` and a native writes test per language, all passing against MongoDB.

Differences from the plan:

- No new cases in `binder_cases.json`: nothing runs its `plan` / `vars` through a binder (the IR test only checks that
  each plan is a generated command). The emptied update and pipeline stage are checked by the integration tests, which
  also check that the adapter is not called.
- The empty update guard also refuses operators without any field (`{"$set": {}}`).
- A write's slot can't be the whole update document or a whole pipeline stage, which would replace the document.
- Enums that only native arguments or native inputs use now get their stored form.

Step 6 and fix (same day):

- Docs: `site/docs-src/data-layer.md` (the whole data layer, native reads and writes included) and the CHANGELOG.
- Go sent the keys of a multi-key object (such as `sort`) in alphabetical order, for native reads too. The objects of a
  native command are now ordered (`glDbOrdered`), tested in every language by `jobsByState` / `reserveNext`.
