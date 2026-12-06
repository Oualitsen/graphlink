# Data layer: storage layout and stored copies

Status 2026-12-06: stage 2 `COLUMNS` built for MongoDB (see "Built: COLUMNS"); stage 1 (stored entity copies) not built. Decisions come from "Storage layout" in `data-layer-mongo.md`; this file
holds the review notes and the implementation steps. Related: "Embedded objects: replace or merge" and "Target entity"
in the same plan, `data-layer-handover.md`.

## Goal

Write and read **stored copies of an entity** (the user's real data keeps intentional copies of referenced documents),
and leave room for other layouts later (`COLUMNS`, SQL `JSON` / `JSONB` / `XML`).

## Build in two stages

The clinic data only needs stage 1. Stage 2 rewrites every path computation, so it waits for a real need (SQL).

| Stage | Scope | Touches |
|---|---|---|
| 1 | `@glField(storage: DOCUMENT)` on a field whose type is an entity: a stored copy | guard, IR checks, `toStore` / `fromStore` of the copy, patch and filter targets |
| 2 | `COLUMNS` (and later `JSON`, `JSONB`, `XML`): a per-entity layout, schema path to store path | `toStore` / `fromStore` in 7 languages, filters, patches, sort, projections, replace / unset commands |

## Stage 1: stored copies

### Declaration

```graphql
type Patient @glEntity(name: "patients") {
  id: ID! @glId
  room: Room @glField(storage: DOCUMENT)       # copy of a Room document
  doctor: Doctor @glResolved(by: ["doctorId"]) # fetched, not stored
  doctorId: ID!
}
```

- `directive @glField(name: String, storage: GLStorage)`, enum `GLStorage { DOCUMENT }` (more values with stage 2).
- An entity-typed field needs `@glResolved` or `storage`; both is an error; neither keeps today's error, with a message
  naming both ways out.
- `storage` is valid only on a field whose type is an entity or embedded type (or a list of them). On a scalar, enum or
  map field it is an error. `DOCUMENT` on an embedded type is allowed and means the default.
- Which values a store accepts is a dialect capability checked in the IR (MongoDB: `DOCUMENT`).

### `toStore` / `fromStore`

- A copy is written like the entity's own document: stored names (`@glField(name:)`), codecs, `_id` included (the
  `@glId` field of the copy is stored as `_id`, tag per its scalar, e.g. `objectId`).
- Today the IR (`documentShapes`, `storeTagOf`, `storedNameOf`) treats an entity-typed field as an error; it must
  treat a copy as an embedded document of the entity type. Serializers keep calling the same generated methods; the
  decision "this field is a document, of this type" is made in the IR.
- `fromStore` of a copy builds the entity class from the nested document. Resolved fields of the copied entity are not
  resolved (only root documents are): see "Open".
- Insert inputs (shaped like the entity, see "Target entity"): a field holding a copy takes an input shaped like the
  copied entity, required fields (`id` included) non-null.

### Patches and filters

- Merge into a copy: a nested `@glPatch(entity: "Room")` input writes dotted paths (`room.name`). Today a nested patch
  targets an embedded type; the rule becomes "an embedded type or the entity of a stored copy".
- Replace: a plain input shaped like `Room` (required `id` included) writes the whole copy, as for embedded objects.
- Unset: optional copy fields get `<field>Update { unset }` like other optional embedded fields (decided in "Embedded
  objects: replace or merge").
- Nested filters on copy fields (`room.name`): same rule, nested `@glFilter(entity: "Room")`.

### Mongo commands

No new command shapes for stage 1: `$set` of a whole object, `$set` of dotted paths, `$unset`. The command language
already carries them; the change is which fields the IR lets through. Contract cases for copies go in
`data_integration_tests/cases/binder_cases.json`.

## Corrections to the design (found in review, 2026-12-06)

1. **Replace has one rule.** The "replace or merge" table says fields not given are written as null; the `COLUMNS` text
   says replace unsets the optional ones not given. Decide once, for sub-documents and columns:
   - Sub-document: the whole object is `$set`; omitted optional members are absent from the stored object (same as
     `toStore` on insert, nulls omitted). Fix the table, which says "written as null".
   - Columns (stage 2): `$set` of the given columns plus `$unset` of the optional ones not given, in one command. The
     command language needs both operators in one update; check what the binder and adapter accept.
2. **Whole-object filters.** Filtering on an embedded field as a whole is an exact sub-document match in `DOCUMENT`
   layout (field order matters). Decide: reject whole-object filters (filter on members) or keep them with a note.
   `COLUMNS` could not support them without turning them into an AND of leaf matches.
3. **Nested patches and filters on copies**: the rule above (entity of a stored copy is a valid nested target).
4. **Resolved fields inside a copy are not resolved.** If `Room` has `@glResolved` fields, a copy cannot resolve them,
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

## Changes by file (stage 1, to confirm when starting)

| Area | File | Change |
|---|---|---|
| Directive | `model/internal_directive_declarations.dart`, `built_in_dirctive_definitions.dart` | `storage` argument, `GLStorage` enum |
| Entity checks | `parser_extensions/gl_grammar_entity_extension.dart` | entity-typed field: resolved or storage; storage placement |
| Store shapes | `parser_extensions/gl_grammar_store_extension.dart`, `gl_grammar_operation_extension.dart` (`_checkDocument`) | a copy is a document of the entity type |
| Patches / filters | `gl_grammar_patch_extension.dart`, filter extension | nested target may be the entity of a copy |
| Serializers | `*_serializer.dart` `toStore` / `fromStore` (7 languages), `java_data_serializer.dart` | none expected beyond what the IR decides; add tests per language |
| Tests | `test/data_layer/`, `data_integration_tests/fixtures/store_cases.json`, `cases/binder_cases.json` | IR tests first, then the 7-language store cases and the Java suite against MongoDB |

## Open

- Partial copies (id and names only, as in the real data): a second, smaller type declared by hand today. Whether
  a copy may be a projection of the entity is not decided.
- Whether a copy keeps in sync with its source: out of scope, the copies are intentional.
- Custom scalar stored as `objectId` for the `_id` inside a copy: not tried on real data.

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
- Not covered: replace and unset of a whole `COLUMNS` object (they come with the embedded replace / unset design: replace
  `$set`s the columns given and `$unset`s the optional ones not given, in one update).
