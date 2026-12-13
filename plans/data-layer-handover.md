# Data layer: handover for planning

State on 2026-12-05, `main` at #614. CI, Persisted Queries and Data Layer workflows passed on it.

**Task for the next session: plan, don't implement.** The user will say what to build afterwards.

## Read first

- `CLAUDE.md`: IR decides, serializers render through `*CodeGenUtils`; IR tests first; never run the full test suite.
- `plans/data-layer-mongo.md` (design and status), `plans/data-layer-resolved-fields.md`, `plans/data-layer-vision.md`.
- `data_integration_tests/README.md`. `make -C data_integration_tests java` runs the Java client against a MongoDB container.
- Schemas: `data_integration_tests/schema/{users,complex,resolved,store}.graphql`.

## What works

- `@glEntity` types, embedded types, `toStore` / `fromStore` in Dart, Java, Kotlin, Swift, Python, Go, TypeScript.
- Java client with MongoDB: find one / many, count, exists, insert one / many, update many, upsert, delete many,
  find-and-update, find-and-delete, filters, patches, sort and options, projections.
- `@glResolved` with hand-written resolvers (Java).
- Optional Mongo adapter (`"generateAdapters": false`).

## Shortcomings

### Writing embedded objects (replace decided 2026-12-05, see "Embedded objects: replace or merge" in `data-layer-mongo.md`)

How patches work today: a plain patch field sets, null means "leave alone", and optional non-embedded fields also get a
generated `<field>Update` with `unset` and other operators. An embedded field takes a nested `@glPatch` input and writes
dotted paths (`address.city`).

1. An embedded object cannot be replaced as a whole.
2. An optional embedded object cannot be unset: no `<field>Update` is generated for embedded fields.
3. A partial write into an optional embedded object can corrupt a document. MongoDB behaviour, checked on `mongo:7`
   with `$set: {"address.zip": ...}`:

   | Before | After |
   |---|---|
   | `address: {city}` | zip added (correct) |
   | no `address` | `address: {zip}`: the required `city` is missing, so `fromStore` fails |
   | `address: null` | error: `Cannot create field 'zip' in element {address: null}` |

4. An upsert that inserts can create a document without required fields (embedded or top level). The same probe created
   `{_id, address: {zip}}`. From reading the generated code, nothing checks this.
5. Lists of embedded objects cannot be patched at all (neither the whole list nor one element).

Ideas discussed, **none approved for implementation**:

| Idea | Notes |
|---|---|
| Generate `addressUpdate: GLAddressUpdate { unset }` for optional embedded fields | The user liked it. Same pattern as other fields; nothing new to declare |
| Add `replace` to `GLAddressUpdate` | Open: which input type is the value; widens what a narrow patch allows |
| Declare `replace: AddressInput @glReplace` (and possibly `unset @glUnset`) inside the embedded patch | Explicit; needs new directives |
| Let the declared type decide: a `@glPatch` input merges, a `@glMapsTo` input replaces | One patch cannot offer both |
| Allow merging into an optional object only if the patch declares all its required fields as non-null | Would prevent shortcoming 3 for absent objects at generation time; `null` still errors |

**Decided 2026-12-05:** the declared type of the patch field decides (a plain input shaped like the embedded type replaces, checked structurally, no `@glMapsTo`; a `@glPatch` input merges); no new directive (the user does not want more directives). Optional embedded fields get `xUpdate` with `unset`. Shortcomings 1, 2 and the list part of 5 are covered by that design; 3 and 4 have a proposal, not decided.

**Earlier question:** is replacing the whole object really needed, and how can the generated client prevent
partial writes from leaving required fields missing?

Points to weigh: a patch listing every field as non-null already overwrites every listed field, but cannot clear an
optional field or drop unmapped stored keys. A filter guard such as `address: {$type: "object"}` would silently skip
documents, and in an upsert could insert a new one.

### Real data

The user's clinical app database was inspected (read only). What the data layer has to cope with:

- Relations are mostly **copies of the referenced document**, some partial (id and names only). The copies are
  **intentional**: deleting the source must not lose required information. Writing them needs shortcomings 1 and 2 solved.
- Each copy has to be declared as a separate embedded type, and filled by hand. An `_id` inside an embedded type needs a
  custom scalar stored as `objectId`. Not tried on that data.
- There are also plain hex-string id references, candidates for inferred resolvers.
- Times are epoch-millisecond numbers, not BSON dates.
- Some fields exist under two spellings; a field maps to one stored name only.
- No trial against this data has been run.

Never put values from that database in the repo, logs or answers.

### Missing features

- Storage layout, decided 2026-12-06: `@glField(storage: DOCUMENT | COLUMNS | JSON | ...)`; an entity-typed field needs `@glResolved` or `storage` (the guard stays); `COLUMNS` works on MongoDB too, so `toStore` / `fromStore` and every query path come from a per-entity layout computed in the IR. See "Storage layout" in `data-layer-mongo.md`. Not built. Steps: `data-layer-storage-layout.md`.
- Element edits in lists of embedded objects: deferred by the user on 2026-12-06 as too complicated for now. Discussed, not decided: merge into matching elements with `@glPatch(entity:, where: "<Filter>")` on a list field (`$[e0]` + `arrayFilters`, the built completeness rule for optional objects inside elements, error in upserts); edit one element (positional `$`, `matched: 0` when missing) vs. a key filter; element upsert by a key declared as `@glField(key: [...])`, replace when found, pipeline update alone in its patch; whether `arrayFilters` accept `$or` / `$nor` (to probe on mongo:7).
- Vision updated 2026-12-06: principle 11 (shared core, native extensions per store; SQL designed around SQL, never emulated) and principle 12 (schema-driven development: explicit declarations, errors that state the fix, predictable names), with a table of shape-based rules to review.
- Copies, decided 2026-12-06: a stored copy of another document is its own embedded type (a snapshot), never the entity itself; entity-typed fields must be `@glResolved`. Stage 1 of `data-layer-storage-layout.md` dropped.
- Target entity, decided 2026-12-06: every data operation names its entity with `@glData(entity:)` on the root block or the field (field wins, as `@glServiceName`); insert inputs are plain inputs shaped like the entity; `@glMapsTo` has no data-layer role. See "Target entity" in `data-layer-mongo.md`. IR built; see the plan.
- Aggregations: planned 2026-12-13 in `data-layer-aggregations.md` (supersedes the proposal below).
- Aggregations: discussed 2026-12-05, not decided. Proposal: an `@glAggregate(entity:)` result type with group-by and count/sum/avg/min/max field directives, the existing filter as `$match`, sort and limit; `HAVING`, date grouping, `$unwind` and `$lookup` left to native queries. Concern: more directives.
- Batches (several data fields in one operation) are skipped with a warning; other left-out cases should become errors.
- Inferred (directive-generated) resolvers: not designed.
- Client, writes and resolvers for the six non-Java languages (they generate store classes only; `@glResolved` is
  rejected there).
- Async Java flavors, transactions, streaming, SQL (filters, patches and the adapter are MongoDB specific).
- Upsert returning the document; returning the document before an update.

### Known limits

- The empty-filter guard only catches filters that match everything by their shape (not, for example, a regex `.*`).
- Auto-generated operations call every resolver of an entity; resolvers that read through `context.client` can recurse.
- A resolver failing after find-and-update / find-and-delete fails the call although the write happened.
- `fromStore(toStore(x))` fails for an entity with a non-null resolved field.
- Values of resolved fields cannot be saved.
- Record-style Java output has been compiled, not run against a database.

### Open decisions

- Range operators on lists of scalars.
- Saving resolved values.
- One config for both API and data output.

### Before a release

- Thorough review of the data layer, user docs, and an end-to-end build of client, server and data output from one
  shared schema.

## How the user works

- Explain trade-offs with before / after code and a recommendation; keep it short (decision fatigue).
- Explicit declarations over implicit defaults.
- Commit or PR only when asked. `~/bin/pr.sh <branch>` merges immediately. No Claude attribution in commits or PRs.
