# Data layer: element edits in lists of embedded objects

Decided with the user on 2026-12-11. Changing the elements of a list of embedded objects that match a filter, with the
filter and patch types that already exist. Java first, then the other data clients. IR tests first.

Read `data-layer-mongo.md` ("Patches"), `data-layer-storage-layout.md` ("Lists of embedded objects", "Elements of a list
of embedded objects") and `data-layer-vision.md` (principles 11, 12). Native writes (`data-layer-native-writes.md`)
already cover this by hand; this plan is the declared form.

## What exists

- `@glFilter(entity: "Line")` works on embedded types.
- A list of embedded objects declared in a patch gets `<field>Update: GL<Input>List[Required]Update` with `push`,
  `pushAll`, `pop`, `pullAll`, `unset` (optional list) and `pull`, which takes the only `@glFilter` of the element type
  (`_embeddedListUpdateType`, `gl_grammar_patch_extension.dart`).

Missing: changing the elements that match, in place.

## The form

One more operator on the same list update type, next to `pull`. The three parts of the MongoDB update are three types the
user already knows:

| MongoDB | GraphLink |
|---|---|
| filter of the parent document | the mutation's `@glFilter` input (unchanged) |
| `arrayFilters` | the element type's `@glFilter` input, a normal filter |
| `$set: { "lines.$[e0].qty": … }` | the element type's `@glPatch` input, a normal patch |

```graphql
type Line { sku: String! qty: Int! price: BigDecimal! }        # embedded
type Order @glEntity(name: "orders") { id: ID! @glId  state: OrderState!  lines: [Line!]! }

input LineInput   { sku: String!  qty: Int!  price: BigDecimal! }
input LineFilter  @glFilter(entity: "Line")  { sku: String  qty: Int  price: BigDecimal }
input LinePatch   @glPatch(entity: "Line")   { qty: Int  price: BigDecimal }
input OrderFilter @glFilter(entity: "Order") { id: ID  state: OrderState  lines: LineFilter }
input OrderPatch  @glPatch(entity: "Order")  { state: OrderState  lines: [LineInput!] }

extend type Mutation @glData(entity: "Order") {
  updateOrders(filter: OrderFilter!, patch: OrderPatch!): GLUpdateResult!     # nothing new here
}
```

```java
db.updateOrders(
    new OrderFilter().id("o1"),
    new OrderPatch()
        .state(OrderState.PAID)
        .linesUpdate(new GLLineInputListUpdate().update(new GLLineEdit()
            .filter(new LineFilter().sku("A1"))
            .patch(new LinePatch().qty(3).priceUpdate(new GLBigDecimalUpdate().inc(new BigDecimal("1.50")))))));
```

```js
updateMany(
  { _id: ObjectId("o1") },
  { $set: { state: "PAID", "lines.$[e0].qty": 3 }, $inc: { "lines.$[e0].price": Decimal128("1.50") } },
  { arrayFilters: [ { "e0.sku": "A1" } ] })
```

- The list is the field the operator sits under, so two lists of the same element type (`lines`, `returns`) never mix.
- The parent and its elements change in one write.
- No new mutation, no new directive, no new role.

## Generated members

On `GL<Input>List[Required]Update`, when the element type has **exactly one** `@glFilter` and **exactly one**
`@glPatch` (the rule `pull` already follows; absent otherwise):

| Member | Operand | MongoDB |
|---|---|---|
| `update` | `GL<Type>Edit { filter: <Filter>!  patch: <Patch>! }` | paths `lines.$[eN].…`, `arrayFilters: [{ "eN.…": … }]` |
| `updateAll` | `<Patch>` | paths `lines.$[].…`, no array filter |

- `GL<Type>Edit` is named after the element type (`GLLineEdit`), generated once per element type, only when used. A
  declared type with that name is an error, like the other generated names (`_rejectDeclared`).
- Operators are fields of an input, so `update` takes one value; that is why the edit holder exists. A two-argument
  shortcut (`update(filter, patch)`) would be a language-level convenience: not in this plan.

## Rules

- **Every matching element** is changed (`$[eN]`), not only the first (`$`, never used).
- **Empty element filter throws** at bind time: `updateAll` is how every element is changed, so nobody changes all of
  them by forgetting a filter.
- **Empty element patch throws**, as an empty patch does.
- **One operator per list update.** `update` with `push`, `pull` or another operator on the same list throws at bind
  time (MongoDB rejects two changes to the same path). The list's replace shortcut with its `Update` member already
  throws (shortcut and `Update` on the same field).
- **The parent filter is not changed.** To match only parents that have such an element, the user adds `lines:
  LineFilter` to the parent filter, which already works. `matched` counts parents, as for any update.
- **The element patch follows every patch rule** relative to the element: `Update` members, nested merges, replace,
  unset, the partial-write guard. Inside an element, its own lists of embedded objects get their own list update, so
  edits nest: `lines.$[e0].parts.$[e1].qty` with one array filter per level.
- `setOnInsert` in an element patch throws at bind time. An element edit is no source for the upsert guard (as other
  list operators).
- findAndModify (entity return) takes the same patch, so element edits work there too.

## Rendering (store dialect, runtime)

- **Identifiers**: `e0`, `e1`, … numbered per command at bind time, in the order the patch is walked. The user never
  sees them. They start with a lowercase letter, as MongoDB requires.
- **Element patch**: rendered by the normal patch rendering with a path prefix `<list stored key>.$[eN].` (`$[]` for
  `updateAll`); nested element edits append to the prefix. Stored names, `@glField` and `COLUMNS` keys work as in any
  patch. Its operators merge into the parent's update document (`$set`, `$inc`, …).
- **Element filter**: rendered by the normal filter rendering, then every field key is prefixed with `eN.`, at every
  depth of logical operators (`$and`, `$or`, `$nor`); operator keys stay as they are. Appended to `arrayFilters`.
- The command gets an `arrayFilters` slot. The adapter passes it to `UpdateOptions` / `FindOneAndUpdateOptions` (Go's
  adapter already reads `arrayFilters` for native writes).
- The IR names the operators and the identifier slot neutrally; `$[eN]`, `$[]` and `arrayFilters` belong to the Mongo
  dialect.

SQL later: with a child table, an element edit is `UPDATE lines SET … WHERE order_id IN (<parent filter>) AND <element
filter>`; with a `JSONB` column, a JSON path update. The declared form needs no change for either.

## Steps

1. **IR tests**, `test/data_layer/element_edit_ir_test.dart` (inline `const` schemas, no generated strings):
   - `update` and `updateAll` present with one filter and one patch of the element type; absent with none or two of
     either;
   - the `GL<Type>Edit` holder (fields, shared by two lists of the same type), its name conflict error;
   - two lists of the same element type keep their own list update member;
   - a nested list inside the element gets its own `update`;
   - the Mongo dialect: element filter prefixing (plain keys, operators, `$or`, nested embedded, `@glField`, `COLUMNS`),
     element patch paths (`$[eN]`, `$[]`, nested `$[e0]…$[e1]`).
2. **IR**: the operators in `GLPatchOperator`, the holder in `_embeddedListUpdateType`, the dialect rendering.
3. **Java runtime and serializer**: identifiers, prefixed rendering, `arrayFilters` in the command and the adapter,
   the bind-time guards. Binder cases in `data_integration_tests/cases/binder_cases.json` (one element edit, `updateAll`,
   nested, element edit next to a parent `$set`).
4. **Integration**, `schema/complex.graphql` (add `LinePatch`) + `ElementEditsTest.java` against Mongo: one matching
   element; several matching elements; no matching element (matched 1, modified 0); `updateAll`; parent `$set` and
   element edit in one write; `$inc` on an element; a renamed (`@glField`) element field; nested edit; element filter with
   an operator (`qty > 2`); empty element filter throws; `update` with `push` on the same list throws; findAndModify with
   an element edit.
5. **Other data clients**: Kotlin, TypeScript, Python, Go, Dart, following Java, each with its integration test and the
   binder cases.
6. **Docs and CHANGELOG**: the patches page gets element edits. In `data-layer-mongo.md`, "Not decided: patching one
   element of a list of embedded documents" points here; `data-layer-storage-layout.md` gets the new members.

## Out of this plan

- `addToSet` on lists of embedded objects (still open, whole-document equality).
- Element edits on lists of scalars (`tags.$[t]`).
- Upserting an element (push when no element matches).

## Built (2026-12-11)

All six data clients, as planned. Two differences:

- Prefixing the element filter and building the `$[eN]` paths happen in each runtime's `GLUpdate`, like `$and` and
  `$each`, not in `GLStoreDialect`. The IR tests cover the generated types and the `arrayFilters` slot; the paths and
  prefixes are covered by the integration tests and the binder cases.
- `addressesUpdate` on `CustomerReplace` and similar members exist wherever the element type has one filter and one
  patch. The `@glField` and nesting tests use `Booking.stays[].guests[]`, added to `complex.graphql`.
