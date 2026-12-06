# Data layer: vision

Status: vision. Current plan: `data-layer-mongo.md`. Written 2026-11-28, updated 2026-12-06 (principles 11 and 12).

## The picture

On the client, GraphLink is already the generated, typed client of the API: declare operations, get a typed function, never
think about the transport. The data layer is the same deal on the backend, against the database:

```
client  : schema + operations ──glink──▶ typed API client  ──HTTP/WS──▶ server
backend : schema + db operations ──glink──▶ typed DB client ──driver──▶ Mongo / Postgres
```

You declare entities, filter and patch inputs, and operations in `.graphql`; GraphLink validates them and generates typed
functions that build a store command and hand it to an adapter. The adapter is the transport, like the HTTP adapter on the
client; a driver is optional. The backend becomes the frontend of the database.

## Principles

1. **The schema is the source of code generation, not the source of truth.** The database owns its data. DDL and
   migrations stay with Flyway, Liquibase, Alembic or JPA. GraphLink never migrates.
2. **Entities are never served.** An `@glEntity` type is not part of the API, not exposed to clients, never in the emitted
   schema. API types, models and entities are separate types linked by explicit `@glMapsTo`. This is the lesson of AWS
   Amplify `@model`, Graphback and the MongoDB Atlas GraphQL API, which all made the API equal to the storage.
3. **No reflection in generated code.** Documents and rows are normalized to maps by a small runtime and decoded with the
   generated `fromJson`. Faster, and friendly to GraalVM native images.
4. **No ORM semantics.** No proxies, no dirty checking, no managed relationships, no fetch on access. A relation is a
   resolved field (`@glResolved`, `data-layer-resolved-fields.md`): fetched only when selected, by a batch resolver keyed
   by stored fields. The projection is the laziness.
5. **Relations are batched queries, not joins.** A nested selection compiles to one extra query per nesting level
   (`WHERE user_id = ANY($1)` / `{ userId: { $in: ids } }`) and generated stitching, the same pattern as server batch
   mappings. Same strategy for SQL and Mongo. Joins, `json_agg` and `$lookup` are later optimizations chosen by the IR.
6. **GraphQL syntax is the query language.** A selection set is a projection; filters and patches are declared inputs
   (`@glFilter`, `@glPatch`) checked against the entity. No new language (no "graphlinkQL") unless a prototype proves GraphQL syntax unreadable.
7. **Always an escape hatch.** Native queries with a declared result type cover what the generated layer can't express
   (aggregations, window functions, upserts). Generated covers most, native covers the rest, the DSL doesn't grow.
8. **Transactions live in business logic.** The session belongs to the adapter; the developer builds a client on a
   session-bound adapter and composes. Generated code never sees a session.
9. **One declared operation, one wire call where the store allows it.** The IR picks the strategy per operation
   (`bulkWrite`, `$facet`, single statement, JDBC batch, or N calls) and the serializer only renders it.
. **A shared core, native extensions per store.** Each store gets the API that fits it; no store is emulated on top of
    another. The core reads the same on every store: entities, `@glId` / `@glField`, the target entity, `toStore` /
    `fromStore`, strict decoding, projections, resolved fields, find / count / exists / insert / replace / delete, sort and
    options, filters (equality, comparisons, `and` / `or` / `not`), patches (set, unset, numeric operators). Extensions
    are store-native: MongoDB embedded documents, list operators, element edits, `$elemMatch`; SQL joins, relational
    filters, `RETURNING`. Using an extension on a store that lacks it is a generation error (a dialect capability),
    never a translation such as list edits rewritten into `jsonb_set`. A schema that uses only the core can target
    either store. The SQL API is designed around SQL when SQL comes, not derived from MongoDB.
12. **Schema-driven development.** The developer (or an AI) declares the schema, GraphLink does the heavy lifting, and
    only what cannot be generated is written by hand: resolvers, business logic, native queries. Small, cheap AI loops
    rather than large ones. What this asks of the design:
    - **Explicit declarations.** A role is visible where it is declared (`@glData(entity:)`), not recognized from a
      shape. Every rule a reader must know to understand a declaration costs humans time and AI tokens.
    - **Errors that state the fix.** Every IR error names the problem and the way out (`Room is an entity: mark the
      field @glResolved or declare a snapshot type`), so generate → error → fix stays a short loop.
    - **Predictable generated names** (`GLFindUsersOptions`, `orders_TotalUserUserId`), so calls can be written without
      reading the generated code.
    - **Few concepts.** Fewer directives, but not at the price of hidden rules: when the two conflict, prefer the
      explicit form.

### To review under principle 12

The rules where a shape, not a declaration, gives the meaning:

| Rule | Where |
|---|---|
| A plain input in a patch replaces, a `@glPatch` input merges | "Embedded objects: replace or merge" (`data-layer-mongo.md`) |
| A plain input shaped like the entity is an insert document | "Mutations" |
| An input with one filter and one patch of the element type is an element edit (proposed, not decided) | list of embedded objects |
| The return type picks the operation kind (`GL*Result`, entity, `ID`, `Int`, `Boolean`) | "Queries", "Mutations" |

Keep the ones a reader gets right without knowing the rule (the return type); document the others in one table; avoid
adding more.

## Phases (each one has a gate)

| Phase | Content | Gate to the next |
|---|---|---|
| 1 | Mongo v1 (`data-layer-mongo.md`): entities, filters, sort and options, projections, inserts, updates, upserts, deletes, findAndModify, sessions, async flavors. No framework, official drivers only. Java first, then Kotlin, TypeScript, Python, Go, then Swift and Dart | Java dogfooded in a real service before the other languages |
| 2 | Streaming (draft in `data-layer-mongo.md`), native queries with typed results | Real use asks for it |
| 3 | Resolved fields (`data-layer-resolved-fields.md`), designed now so the layout holds; inferred resolvers; `$lookup` as an IR-chosen optimization | |
| 4 | Postgres: the shared core (principle 11) plus SQL-native extensions designed around SQL; joins/`json_agg` for relational filters and sorts | |
| later | Reactive flavors (R2DBC, reactive Mongo), Elastic as a projection entity, Cassandra maybe never | |

## Store notes

| Store | Mapping | Where it hurts |
|---|---|---|
| Mongo | easiest; documents are GraphQL trees | `ObjectId` vs `ID`, BSON types (`Decimal128`, `Date`), polymorphic documents, old documents missing fields |
| Relational | easy with ids-only relations | relational filters and sorts need joins early, nested lists, pagination inside a relation (`LATERAL` / window) |
| Elastic | `_source` is JSON | index mappings (`text`/`keyword`), reindex on type change; usually a second entity derived from the primary one |
| Cassandra | flat rows, UDTs, collections | query-driven modeling: one logical entity is several tables |

One API type may map to several entities (a Mongo document and an Elastic document), through repeatable `@glMapsTo`.

## Risks (honest)

1. **Scope.** A query layer over 4 backend languages × 2+ stores × blocking/reactive, each with real-database integration
   suites, is Prisma-sized. It competes with the v7 focus (backends on more frameworks). Mitigation: the phase gates above.
2. **Cross-language is the weakest edge here.** An API is consumed in many languages; a data layer serves one backend.
   Each language already has strong local tools (Prisma/Drizzle, sqlc, jOOQ, Spring Data, SQLAlchemy/Django, Exposed). The
   pitch is **one schema for API + model + entity + mappers**, not "every language".
3. **Batched relations break on relational filters and sorts** ("users with an order over 100"). Joins are needed earlier
   than phase 5 suggests for anyone serious about SQL.
4. **Native queries are only as safe as their check.** sqlc parses SQL against the real schema; without such a check a
   typed native query fails at runtime.
5. **Market signal is weak.** Amplify `@model`, Graphback and Atlas GraphQL faded. The separation of API and storage is the
   difference, but it is unproven.
6. **Performance and GraalVM are side benefits**, not the reason to build it: the DB round-trip dominates, and Spring AOT
   already removes part of the reflection.

## Non-goals

- DDL, migrations, schema diffing (an exported expected DDL for CI diffing may come later).
- Lazy loading, dirty checking, identity maps, cascades.
- Transactions or workflows declared in the schema.
- Serving entities through the API.

## Related

- `maps-to-v7.md`: type→type, repeatable, server-only mappers; entities reuse it as is.
- `domain-actions.md` and the v7 `@glModel` discussion: models sit between API types and entities.
- `mongodb-client.md` (shelved): direct Java Mongo client. Its projection builder, sentinel parameters and filter questions
  were input for `data-layer-mongo.md`; its "the schema is the single source of truth" premise is replaced by principle 1.
- Existing `@glRepository` (Spring Data `JpaRepository` interface generation): untouched by the data layer, which has no
  Spring dependency.
