# Data layer: storage layout and stored copies

Status 2026-12-06: stage 2 `COLUMNS` built for MongoDB (see "Built: COLUMNS"); stage 1 (stored entity copies) dropped: copies are separate snapshot types (see "Decided: copies are snapshot types"). Decisions come from "Storage layout" in `data-layer-mongo.md`; this file
holds the review notes and the implementation steps. Related: "Embedded objects: replace or merge" and "Target entity"
in the same plan, `data-layer-handover.md`.

## Goal

Storage layouts of embedded objects (`COLUMNS` now, SQL `JSON` / `JSONB` / `XML` later). Stored copies of referenced
documents (the user's real data keeps them on purpose) are declared as their own embedded types, not as the entity.

## Stages

| Stage | Scope | Touches |
|---|---|---|
| 1 | ~~`@glField(storage: DOCUMENT)` on an entity-typed field~~: dropped, copies are snapshot types | |
| 2 | `COLUMNS` (and later `JSON`, `JSONB`, `XML`): a per-entity layout, schema path to store path | `toStore` / `fromStore` in 7 languages, filters, patches, sort, projections, replace / unset commands |

## Decided: copies are snapshot types (2026-12-06)

A stored copy of another document is declared as its own embedded type. An entity-typed field stays an error unless it
is `@glResolved`; `storage:` does not lift it. Stage 1 (embedding the entity itself) is dropped.

```graphql
type RoomSnapshot {
  id: ObjectId! @glField(name: "_id")   # custom scalar stored as objectId
  number: String!
  ward: String!
}

type Patient @glEntity(name: "patients") {
  id: ID! @glId
  room: RoomSnapshot                    # stored copy
  doctor: Doctor @glResolved(by: ["doctorId"])
  doctorId: ID!
}
```

Why:

- **A copy is a snapshot.** Adding a required field to `Room` would make every copy stored before the change fail
  `fromStore`, in another collection, undetectable at generation time. A snapshot type changes only when its declaration
  does.
- Partial copies (id and names only, as in the real data) are just smaller snapshot types.
- Resolved fields of the entity are not an issue (a copy of the entity could not resolve them).
- The copy holds only what is declared, not every field of the entity (sensitive fields stay out).
- Cost: one more type; filters, patches and inputs are the snapshot's own; building a snapshot from the entity is
  manual until in-memory mappers (`@glMapsTo`) come.

To do: the error message at `gl_grammar_entity_extension.dart` (entity-typed field) also suggests declaring a snapshot
type. Not tried on real data: the `_id` inside a snapshot through a custom scalar stored as `objectId`.

## Corrections to the design (found in review, 2026-12-06)

1. **Replace has one rule** (decided: omitted optional members are absent; built). The "replace or merge" table says fields not given are written as null; the `COLUMNS` text
   says replace unsets the optional ones not given. Decide once, for sub-documents and columns:
   - Sub-document: the whole object is `$set`; omitted optional members are absent from the stored object (same as
     `toStore` on insert, nulls omitted). Fix the table, which says "written as null".
   - Columns (stage 2): `$set` of the given columns plus `$unset` of the optional ones not given, in one command. The
     command language needs both operators in one update; check what the binder and adapter accept.
2. **Whole-object filters.** Filtering on an embedded field as a whole is an exact sub-document match in `DOCUMENT`
   layout (field order matters). Decide: reject whole-object filters (filter on members) or keep them with a note.
   `COLUMNS` could not support them without turning them into an AND of leaf matches.
3. ~~Nested patches and filters on copies~~: moot, copies are snapshot types.
4. ~~Resolved fields inside a copy~~ (moot, copies are snapshot types). If `Room` has `@glResolved` fields, a copy cannot resolve them,
   and a non-null resolved field makes `fromStore` fail on the copy. Options: error at generation when a stored copy's
   entity has a non-null resolved field; or document that copies carry stored fields only. Proposed: the error.
5. **`storage:` placement**: object-typed fields only (above). `JSON` on MongoDB is out until needed.
6. **Unset and optional `COLUMNS` objects** (stage 2): an optional object reads as null when all its columns are
   missing, so it needs a required member to tell null from all-missing; unset removes every column.

## Stage 2: `COLUMNS` and other layouts

Not before a store needs it. Design kept from the main plan:

- The IR computes, per entity, the **store path of every leaf** (schema path to store path). `toStore` / `fromStore`,
  filters, patches, sort and projections render from that layout instead of each building dotted paths.
- Default prefix `<stored field name>_`, `@glField(prefix:)` to override; nested `COLUMNS` chain prefixes; `COLUMNS` on a
  list is an error.
- **Column collisions** (missing from the first draft): `address_` + `city` may equal a real field `address_city` or
  the column of another flattened field. The existing "two fields with the same stored name" check runs on leaf store
  paths. A nested `@glField(name:)` composes as prefix + inner stored name.
- Selecting `address` projects all its columns; merge writes leaf columns and keeps the partial-object risk of a
  sub-document (an absent object plus `address_zip` leaves a required `address_city` missing).

## Open

- Whether a snapshot keeps in sync with its source: out of scope, the copies are intentional.
- Custom scalar stored as `objectId` for the `_id` inside a snapshot: not tried on real data.

## Built: COLUMNS (2026-12-06)

`@glField(storage: COLUMNS, prefix: "...")` on a non-list field of an embedded type. Default prefix `<stored name>_`;
`GLStorage { DOCUMENT COLUMNS }` is declared internally. `JSON`, `JSONB`, `XML` are not built (no store needs them).

- **IR** (`gl_grammar_storage_extension.dart`): `storageOf`, `columnsPrefixOf`, `storedKeysOf` (every key of a document,
  prefixes chained, collisions and self-nesting rejected), `nestedStoredPrefixOf` (prefix of the members of an object, used
  by nested filters and patches: `ward_` for columns, `address.` for a sub-document), `storedKeyOf`.
  Validated: only on a field of an embedded type, never on a list or an entity, `prefix` needs `COLUMNS`, an optional
  `COLUMNS` field needs a required member in its type (its columns could not tell null from all-missing), the prefix is a
  valid stored name.
- **`toStore`**: an entry of a `COLUMNS` field is written under the key `.columns.<prefix>` (no stored name has a dot) and
  the map is wrapped in `GLStore.flat(...)`, which puts the members of the nested map into the parent. A null object writes
  nothing. Only types that have such a field are wrapped.
- **`fromStore`**: `GLStore.columns(map, prefix)` (required field: the members found, so the nested type reports what is
  missing) or `GLStore.columnsOrNull(map, prefix)` (optional: null when no member holds a value). The required-field check
  of the parent skips the field.
- **Runtime**: `flat`, `columns`, `columnsOrNull` in the store runtime of the 7 languages (`store_runtime_constants.dart`,
  Go: `GLStoreSetColumns`, `GLStoreColumns`, `GLStoreColumnsOrNull`).
- **Commands**: nested filters and patches, sort values, projections and insert documents (`GLDocumentShape.hasColumns`,
  flattened with `GLStore.flat`) use the column names.
- **Tests**: `test/data_layer/storage_ir_test.dart`; `Appointment` in `schema/store.graphql` with seven cases in
  `fixtures/store_cases.json` for the 7 languages; `Booking` in `schema/complex.graphql` and `ColumnsTest.java` against
  MongoDB.
- Replace and unset of a `COLUMNS` object: see "Built: embedded replace and unset".

## Built: embedded replace and unset (2026-12-06)

- **Replace**: a patch field of an embedded type that takes a plain input shaped like the type (checked structurally with
  `checkDocument`, no `@glMapsTo`) replaces the object (`GLPatchMemberKind.replace`). A `@glPatch` input still merges. A
  sub-document is `$set` whole, so optional members not given are absent, not null. A `COLUMNS` object `$set`s the
  columns given and `$unset`s the others, in one update (`GLUpdate.replace`).
- **Unset**: an optional embedded field gets `<field>Update: GL<Type>Update { unset }` (`GLPatchMemberKind.unset`); a
  required one gets none. For `COLUMNS` it removes every column (`GLPatchMember.columnKeys`).
- **Partial-write guard**: a merge into an optional object must set every required member of the type as non-null,
  recursively through nested merges (`firstUnsetRequiredMember`). A required object merges freely.
- **Upsert guard**: an upsert must have a source for every required, non-`@glId` field: a non-null patch field, a replace,
  a complete merge, an `Update` member (setOnInsert) or an equality in the filter.
- Plain inputs used only by patches are removed from client and server output with the data layer.
- **Lists of embedded objects**: a patch field `[Input!]` (inputs shaped like the type) replaces the whole list, `[]` empties
  it, and an optional list gets `<field>Update { unset }`. A merge into the list is an error.
- **Elements of a list of embedded objects**: `<field>Update: GL<Input>List[Required]Update` with `push`, `pushAll`, `pop`,
  `pullAll` (exact whole-document match, so field order matters) and `pull` (takes the only `@glFilter` of the type;
  absent when there is none or several). `unset` only for an optional list. No `setOnInsert`, so it does not count for an upsert.
  `update` (`GL<Type>Edit { filter patch }`) and `updateAll` change elements in place: `data-layer-element-edits.md`.
- Not built: `addToSet` on lists of embedded objects, whole-object filters (decision
  open), `null` stored in place of an object (a merge errors in MongoDB).
