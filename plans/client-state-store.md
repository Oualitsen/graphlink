# Client state store: offline-first reads, normalized entities, watched queries

Status: draft, phase 1 detailed, open questions at the end. Written 2026-11-28. Dart first.

## Goal

An app that gets its data from a server keeps it when it goes offline, for days, across restarts, and the data stays
consistent and reactive:

- **Offline**: everything the app has fetched is on the device; reopening the app without network shows it.
- **Consistent**: one value per entity field. Renaming a user online and then going offline never shows the old name on
  another screen.
- **Reactive**: a screen watches a query and receives a new value whenever the data it shows changes (refetch, mutation,
  subscription event). No "after this mutation, refresh screens A, B and C" code.

```dart
StreamBuilder<GetProfileResponse>(
  stream: client.queries.watchGetProfile(id: 42),
  builder: (ctx, snap) => Text(snap.data?.user.firstName ?? '…'),
);

await client.mutations.renameUser(id: 42, firstName: "Bob");   // the widget above re-renders
// app killed, phone offline for 3 days, app reopened: the widget shows "Bob"
```

An in-memory only store is not the goal: without persistence the feature is not worth building.

`@glCache` stays the declaration and keeps its meaning: TTL and tags declare **freshness** (when a read may come from the
store, when it must refetch), `staleIfOffline` serves expired data when the network is down. The new part is the **data
state**: one persisted record per entity, and streams on top of it.

### What exists today, and what is missing

With `@glCache(staleIfOffline: true)` and a persistent `GraphLinkCacheStore` adapter, an app already shows cached data
offline. Missing:

1. Consistency: each root field keeps its own JSON copy; a user renamed online stays "Ana" in every other cached query.
2. Reactivity: queries are one-shot `Future`s.
3. A bounded store: nothing limits memory or disk.

## Scope by phase

| Phase | Content | Value |
|---|---|---|
| **1** | Persistent normalized store, watched queries, memory LRU over disk, reachability GC, offline reads with `staleIfOffline` | offline for days, consistent, reactive |
| 2 | Optimistic responses (a memory layer of records, dropped on response or error) | instant UI online |
| 3 | Durable mutation outbox, replay on reconnect, temporary ids | offline edits |
| 4 | Conflicts with generated server support (entity versions, idempotency keys, stale-write rejection) | full offline-first |
| 5 | Other clients: TypeScript (`Observable` or callback), Kotlin (`Flow`), Java flavors, Swift (`AsyncStream`), Python, Go | |
| later | Pagination merge (`@glPaginate`), fragment watches, nested key fields | |

Phase 3 and 4 change how mutations are generated and need the server; GraphLink generates both ends, which no
client-only library can do. They get their own plan. **Everything below is phase 1, Dart client.**

## Prior art

- Apollo Client `InMemoryCache`: normalized records keyed `__typename:id`, `ROOT_QUERY` keyed by field + arguments,
  `watchQuery` re-reads watched queries after each write and notifies on change. No TTL. Grows until `gc()`/`evict()`.
  Pagination by hand-written `keyArgs`/`merge`. Persistence by `apollo3-cache-persist`: the whole cache as one blob.
- Ferry (Dart): normalized store, every request is a `Stream`, Hive-backed store.
- Offline writes (phases 3-4): Amplify DataStore (GraphQL, version fields for conflicts), Replicache, PowerSync,
  Firestore offline. MongoDB Atlas Device Sync was deprecated in 2024.

GraphLink has more information at generation time: the schema (entities, interfaces, unions), every selection set, a
generated projected class per selection, the declared TTL, tags and `staleIfOffline`.

## Phase 1 model

### Entities: `@glStoreKey` (settled)

A type is an **entity** only when it declares a store key with `@glStoreKey`. Explicit only: a type with `id: ID!` and no
`@glStoreKey` is a **value** and stays nested inside its parent. The key belongs to the type, never to a projection, so
every projection of a type writes the same record.

```graphql
type User { id: ID! @glStoreKey  firstName: String }       # key: User:42

type Edition {                                             # composite key: Edition:["978",2020]
  isbn: String! @glStoreKey(order: 1)
  year: Int!    @glStoreKey(order: 2)
  pages: Int
}

type Edition @glStoreKey(keys: ["isbn", "year"]) {         # same key, desugared at parse time to the field form,
  isbn: String!                                            # list position = order
  year: Int!
}
```

Rules (parse / validation errors, IR tests first):

- One key field: `order` is optional and ignored.
- More than one key field: every key field must have `order`, else error. `order` values are any distinct integers,
  sorted ascending (`1, 5` is fine); duplicates are an error. Field declaration order and file merge order never change
  the key.
- Type form `@glStoreKey(keys: [...])`: every name must be a field of the type. Using both the type form and the field
  form on the same type is an error.
- Each key field: non-null, scalar, enum or `ID`, no arguments, not `@glSkipOnClient`.
- Works across `extend type` (order makes the merge order irrelevant).

Key encoding uses the wire `__typename` (never `codeName`), so every language computes the same key:

```
User:42                     # one key field: the raw value
Edition:["978",2020]        # composite: JSON array of values in `order`
```

`__typename` is already added to the selection for interface and union fields. Renaming a key field changes the key
(records persisted by older app versions are orphaned and collected); that is a real schema change.

### Records (one per entity, never per projection)

```
User:42 → { "__typename": "User", "id": "42", "firstName": "Ana", "lastName": "B", "address": { "city": "Paris" } }
```

There is **one record per entity**, holding the union of every field ever fetched for it. There is no `User_idFirstName`,
`User_idFirstNameLastName`, ... A projection is not stored, it is **rebuilt at read time** from the record. Updating a
user means merging the new fields into `User:42`, nothing else.

Writing a response merges field by field: fields present in the response overwrite, absent fields are kept. Value objects
(`address`) are replaced as a whole (see Q8).

#### Example: two projections, one record

```graphql
query GetHeader  { user(id: 42) @glCache { id firstName } }              # → class GetHeader_User
query GetProfile { user(id: 42) @glCache { id firstName lastName } }     # → class GetProfile_User
```

1. `GetHeader` runs, response `{ id: 42, firstName: "Ana" }`:
   ```
   User:42                    → { id: 42, firstName: "Ana" }
   GetHeader__user{"id":42}   → { $ref: "User:42" }
   ```
2. `GetProfile` runs, response `{ id: 42, firstName: "Ana", lastName: "B" }`, merged into the same record:
   ```
   User:42                    → { id: 42, firstName: "Ana", lastName: "B" }
   GetHeader__user{"id":42}   → { $ref: "User:42" }
   GetProfile__user{"id":42}  → { $ref: "User:42" }
   ```
3. Reading `GetHeader` again: follow the ref to `User:42`, keep only its selection (`{ id, firstName }`), call
   `GetHeader_User.fromJson(...)`. `lastName` is in the record but `GetHeader` never sees it.
4. A mutation returns `{ id: 42, firstName: "Bob" }`: merged into `User:42`, which becomes
   `{ id: 42, firstName: "Bob", lastName: "B" }`. Both watchers rebuild from that one record and both emit "Bob". Nothing
   else is updated.
5. A third projection selects a field never fetched: `GetCard { user(id: 42) { id firstName avatar } }`. `User:42` has no
   `avatar`, so the read is a miss and the root field goes to the network; its response adds `avatar` to `User:42`.

The record is the **union of the projections fetched so far**; each projection is **cut out of it** at read time. It is
never the complete `User` unless some query selects every field, and it does not need to be: every reader is a
projection.

### Root entries (today's keys, refs instead of copies)

Root entries keep today's key (`<Query>_<alias>_<field>` + sorted variables) with their TTL, tags, `staleIfOffline` and
epochs. They store the response tree with every entity replaced by a reference:

```
GetProfile__user{"id":42} → { "value": {"$ref": "User:42"}, "expiresAt": ..., "tags": ["users"] }
GetFeed__posts{}          → { "value": [{"$ref": "Post:1"}, {"$ref": "Post:2"}], "expiresAt": ... }
```

### One persistent store

Records and root entries live in **one store, persisted** through `GraphLinkCacheStore` (`User:42` is just another key).
No second in-memory store with an overlay: one value per field, on disk.

```
            ┌─────────────── memory ───────────────┐
watchers ──▶│ pinned records │ LRU of other records │──▶ GraphLinkCacheStore (disk: Hive, SQLite, files, ...)
            └──────────────────────────────────────┘
```

- **Disk is the truth on the device.** Every write goes to disk (write-through).
- **Memory is a bounded cache of the disk**: records read by active watchers are pinned; others sit in an LRU with a cap
  and are dropped from memory only (they stay on disk).
- **Startup is lazy**: nothing is loaded up front; a watcher or a read loads the records it needs.
- The in-memory default adapter keeps working (tests, apps that do not want persistence) but is not the target.

### Read

1. Look up the root entry.
   - fresh (TTL): rebuild from records.
   - expired and online: network.
   - expired and offline with `staleIfOffline`: rebuild from records anyway.
2. Rebuild: follow each `$ref`, keep only the fields the selection asks for, hand the tree to the **existing generated
   `fromJson`** of the projected class. No new per-type code.
3. A missing root entry, a dangling `$ref` or a selected field missing from a record is a **miss**: the root field goes to
   the network (no `fromJson` failure). Offline, a miss is the same error as today's offline miss.

#### How a miss is detected at runtime

The store saves **JSON maps, never class instances**. Which projected class wrote a record (`User_firstLast`) is not
stored and not needed. Two pieces of runtime data decide whether a read can be served:

- **What the query needs**: the generator writes each selection's fields into the generated code as a constant.
- **What the store has**: the record's JSON keys, exactly the fields some response returned.

```dart
// 1. query A ({ id first last } → User_firstLast) gets { "id": "42", "first": "Ana", "last": "B" }
//    store: User:42 → { "id": "42", "first": "Ana", "last": "B" }

// 2. query B ({ id first last age } → User), generated constant:
static const fields = ['id', 'first', 'last', 'age'];

// 3. before decoding:
final record = store['User:42'];
fields.every(record.containsKey);   // no 'age' key → false → miss → network
```

Rules:

- **Absent ≠ null.** The store keeps explicit `null`s from responses. `{ age: null }` is a value (served);
  no `age` key means never fetched (miss). Dropping nulls would turn every nullable field into a permanent miss.
- **Check before `fromJson`, never rely on it throwing.** A nullable field absent from the JSON decodes to `null`
  without an exception, silently wrong. Strictness also differs per language.
- **`fromJson` throwing anyway** (corrupt data, record from an older app version, Q14) is treated as a miss and the
  record is dropped: a safety net, not the mechanism.
- **No partial serving offline.** A query missing only a nullable field is not served with that field as `null`; it is
  a miss.
- Nested selections are checked the same way at each level (embedded values by their keys, entity refs by following
  the ref). Generated per query or a generic walker over a generated table: Q6.

### Write

**Every network response writes its entities**: queries (cached or not), mutations, subscription events. Root entries are
written only for `@glCache` fields, as today. One response = one batch of keys (records + root entries); see Q12 for
atomicity.

### Watch

- `watch<Query>(...)` returns a `Stream` that emits the projected response type.
- First emission from the store (also offline), then the network when the root entry is expired or missing and the
  network is up.
- After each write, the watcher rebuilds and emits only when the rebuilt JSON differs from the last one. The generator
  knows each selection, so a write to a field the query does not select never triggers a rebuild (dependency set per
  watcher: records + fields).
- Tag invalidation (`@glCacheInvalidate`) marks root entries stale; their watchers refetch and emit (online) or keep the
  current value (offline). This is how a created entity appears in a list in phase 1: no `update` callback, no `merge`.
- On reconnect, watchers whose root entries are expired refetch.
- Cancelling the stream subscription releases the watcher.

### Garbage collection

**Memory**
- Each watcher retains the records in its dependency set (`refCount++`), re-computed on each rebuild, released on cancel.
- Records with `refCount == 0` go to the memory LRU (`maxMemoryRecords`, default to decide, Q11). Evicted from memory
  only.
- Records written by `Future` calls or subscriptions with no watcher go straight to the LRU, so a busy subscription cannot
  grow memory past the cap.
- No weak references (eviction timing would depend on the runtime GC: untestable, different per platform).

**Disk**
- **Reachability**: a record reachable from no root entry (directly or through other records) is deleted. Run on startup
  and after root entries are invalidated or removed, never while a watcher pins the record.
- **Size cap** (optional, Q11): above it, the least recently read root entries are removed first, then unreachable records
  are collected.
- Records written without any root entry (uncached queries, mutations, subscriptions) are only kept while reachable:
  they update existing records, they do not accumulate.
- **`client.store.clear()`** for logout: wipes records, root entries and watchers' state. One user's data must never be
  visible to the next.

**TTL is not a GC rule.** TTL is freshness. An expired root entry is kept so it can serve `staleIfOffline`; it is removed
by the size cap or `clear()`, not by expiry.

### Security

Data at rest is the user's data on a device. Encryption is an adapter concern (an encrypted Hive box, SQLCipher); the docs
say so. `clear()` on logout is mandatory guidance.

### Store adapter

Today: `set/get/invalidate/invalidateAll` on strings. Phase 1 probably needs more (Q12, Q13): batch writes, key listing or
iteration for GC, delete. Changing the interface is a breaking change for users with their own adapter.

## IR (test first)

- `storeKey(type)`: the ordered key fields from `@glStoreKey` (field or type form), or none. Interfaces: Q4.
- Per selection set: entity nodes with their path (drives normalize/denormalize, Q6).
- Per selection on an entity type: whether every key field is selected (Q1).
- Per query: whether it reaches at least one entity (decides whether `watch` is generated, Q2).
- Per watcher: the field set per entity type it depends on (change detection).
- Validation and warnings from the questions below.

## Non-goals (phase 1)

- Offline writes: outbox, replay, temporary ids, conflicts (phases 3-4, own plan).
- A query layer over a local database. The store stays key-value.
- Application/UI state (selected tab, form state). Only server data.

## Open questions

1. **Entity selected without its key fields. Settled: key fields are always added, by spec, on the IR.**
   `me { firstName }` on `User` is sent as `me { firstName id }`, like `__typename` for unions and interfaces.
   - Added in the IR (selection-set getter, IR-tested), never in a serializer.
   - Not duplicated when already selected.
   - Aliased key (`me { userId: id }`): the plain `id` is still added; the store reads keys under their real names.
   - Fragments: added where the keyed type is selected, so a fragment spread alone is covered.
   - The projected class includes the added key fields (`GetHeader_Me.id`): they are on the wire.
   - Only for clients with the store enabled. Enabling the store changes query texts and persisted-query (APQ) hashes,
     once.
2. **Where `watch` is generated. Settled:** when the store is enabled, every query whose result reaches an entity gets a
   `watch<Query>()` returning a `Stream`, **next to** the unchanged `Future` method (not instead of it). The `Future`
   still reads and writes the store. Reasons: one-shot calls (handlers, tests, jobs) stay simple; an uncancelled stream
   pins records in memory, a completed `Future` holds nothing; no call site breaks when the store is enabled; blocking
   clients have no natural stream type.
   ```dart
   await client.queries.getProfile(id: 42);   // Future
   client.queries.watchGetProfile(id: 42);    // Stream
   ```
3. **Mutation response missing a changed field.** `renameUser` changes `firstName` but selects `{ id }`: the record keeps
   the old name, on disk too, until a refetch. Nothing in the schema says which fields a mutation changes. Options:
   document it; warn when a mutation on an entity selects only `id`; rely on `@glCacheInvalidate`.
4. **Interfaces and unions. Under review** (agreed in discussion, user wants to revisit).
   - Only concrete objects are stored. No record is ever keyed by an interface or union: the server always returns a
     concrete type, and the response's `__typename` picks the record prefix.
     ```graphql
     interface Animal { id: ID! @glStoreKey  name: String  age: Int }
     type Cat implements Animal { id: ID!  name: String  age: Int  furr: String }
     query GetAnimal { getAnimal(id: 12) { name age } }   # wire: { name age __typename id }
     ```
     ```
     Cat:12                         → { "__typename": "Cat", "id": "12", "name": "Tom", "age": 3 }
     GetAnimal__getAnimal{"id":12}  → { "$ref": "Cat:12" }
     ```
     A later `getCat(id: 12) { name age furr }` misses on `furr` and adds it to the same `Cat:12`.
   - `__typename` decides the type, the key decides the identity: both are needed for a record. A keyless `Animal` is
     stored inline in its root entry even though `__typename` is known.
   - `__typename` is added in the IR for every keyed type (not only interfaces and unions) and saved in the record, so
     the rebuilt JSON goes straight to the existing `fromJson` dispatch.
   - Key fields on unions, and on interfaces keyed only on their implementations, are added per keyed member:
     `search { __typename ... on User { name id } ... on Post { id } }`.
   - A key on an interface applies to every implementation, including through interfaces implementing interfaces.
     An implementation redeclaring a different key is an error; a type implementing two keyed interfaces with different
     keys is an error. A key on an implementation only (`Cat` keyed, `Animal` not) is allowed.
   - Mixed members (`Cat` keyed, `Dog` not): decided per object at runtime; cats become records, dogs stay inline.
   - Unknown `__typename` (type added on the server, old app): no known key, stored inline, decoded by today's
     `fromJson` behavior for unknown types. Never a crash.
   - `Cat:42` and `Dog:42` are different records (concrete namespace, not `Animal:42`).
5. **Nullable key fields.** Settled: key fields must be non-null (validation error).
6. **Generated vs generic normalize.** Generate normalize/denormalize per operation, or one generic runtime walker driven
   by a small generated table of entity paths? The second is less code per operation.
7. **Watched queries without `@glCache`.** No root entry, so nothing to read offline on restart. Keep the tree in memory
   for the watcher's lifetime only, require `@glCache` for `watch`, or give every watched query an implicit root entry?
8. **Value objects on merge.** Replace `address` as a whole, or merge its fields? Replace is simpler and matches "value";
   merge keeps fields another query fetched.
9. **Errors and loading on the stream.** Plain values with errors on the stream, or a sealed `Loading | Data | Error`
   type? An offline flag ("this value is stale, served offline") so the UI can show it? Interaction with
   `captureErrors` / full responses.
10. **Partial data with errors.** A response with `data` and `errors`: write the entities that came back, or nothing?
11. **Limits.** Default `maxMemoryRecords`? A disk cap in entries or approximate bytes (JSON length), or no disk cap by
    default? Where configured: client config (generation time) or a runtime constructor argument?
12. **Atomic writes.** One response writes several keys. A crash mid-write can leave a root entry pointing at a record
    not yet written (handled as a miss) or a record updated but its root entry not. Is "dangling ref = miss" enough, or
    does the adapter need a batch/transaction method?
13. **Adapter interface change.** GC needs to enumerate or track keys. Extend `GraphLinkCacheStore` (breaking for custom
    adapters), add a second interface, or keep a key index inside the store itself?
14. **App updates and schema changes.** A record persisted by an older app version may lack a field that is now non-null
    or have a changed type. Treat decode failures as misses and drop the record, or wipe the store when a generated
    schema hash changes (the generator knows it)?
15. **Concurrency.** Today's epochs guard root entries against a slow response overwriting a newer invalidation. Do records
    need the same guard (an older response overwriting a newer field value)?
16. **Subscriptions.** Every event writes its entities, and so writes to disk: acceptable for high-volume subscriptions,
    or an opt-out per subscription?
17. **Swap-in vs opt-in.** Root entries change format (refs instead of JSON copies). Is the normalized store the only
    cache once shipped (persisted v6 entries wiped on upgrade), or a client config (`cacheMode: normalized`) beside
    today's entries?
18. **Java reactive flavors (phase 5).** One `watch` per flavor (Reactor `Flux`, RxJava `Observable`, Mutiny `Multi`),
    and what does the blocking Java client return?
