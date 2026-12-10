# Data layer: resolved fields

> Changed 2026-12-10 by `data-layer-resolution-engine.md`: resolution follows the selection, hand-written resolvers fill one level and return rows, one method per field. Its table "What this changes in other plans" lists the rules here that no longer hold.

Status: design settled 2026-12-04. IR and Java output with hand-written resolvers built 2026-12-05 (see "Built in
Java"); the other languages still fail on a schema that uses `@glResolved`. Open points at the end. Replaces the lazy-getter draft
(`data-layer-lazy.md`, see "Considered and set aside").

## Goal

Plan relations (SQL first, but any store or service) now, so the object layout doesn't change when they arrive. A field
can live in another table, another collection or another service; the caller never sees where.

## Idea

GraphQL already does this: a field that isn't on the parent is resolved only when it is selected, by a schema or batch
mapping, before the result is returned. The data layer does the same. **The projection decides**: no lazy getters, no
fetch on access. A developer who doesn't want the orders doesn't select them.

## Declaration

```graphql
type User @glEntity {
  id: ID! @glId
  password: String   @glResolved                     # by defaults to the @glId field
  orders: [Order!]   @glResolved(by: ["id"])
}

type Order @glEntity {
  id: ID! @glId
  customerId: ID!
  total: Float!
  customer: Customer @glResolved(by: ["customerId"])
}

extend type Query @glData { user(filter: UserFilter): User }

query findUser($f: UserFilter) { user(filter: $f) { orders { id total } } }
```

- `@glResolved` is allowed on entity fields only for now. The API side keeps `@glSkipOnServer`; using `@glResolved`
  there too (with `@glSkipOnServer` as a deprecated alias) is an idea for later.
- A resolved field is not stored: `toStore`, filters, patches, sort and inserts ignore it (filters, patches and sort on
  it are errors). It is a field of the entity class like any other; `fromStore` takes its value as a ready object (see
  Decoding).
- It may be any type: scalar, enum, entity, list.

## Execution

For `findUser` above:

1. The store projection is `{ _id: 1 }`: `id` is fetched because `orders` needs it, even though it isn't selected.
2. `orders(ctx, [all user ids])` is called once for the whole result.
3. The results are merged into each document, which the projected type's `fromStore` decodes (see Decoding) into `User_IdOrders { id, orders: [Order_IdTotal { id total }] }`. `id` is on it: `by`
   fields are always fetched and always exposed, selected or not.

- Operations return generated projected types, like the client. A field that isn't selected doesn't exist on the class,
  so there is no "not loaded" state.
- Nested resolved fields (`orders { customer { name } }`) run one batch call per level, with every parent of that
  level (the GraphQL execution rule). Below a hand-written resolver, that resolver fills the subtree itself (see Resolver
  contract).
- The whole thing runs inside the operation, so async flavors need nothing special: the operation is awaited, the
  resolvers are awaited inside it.

## Resolver contract

Every resolver returns the projected type of the operation it serves: no entity in between, no `toStore` / `fromStore`
round trip. Hand-written resolvers are the rare case, so their cost (one method per operation and field, a signature
that changes when the selection changes) is accepted.

| Resolver | Written by | Returns |
|---|---|---|
| **hand-written** (default) | the developer, implementing a generated interface per operation | the projected type |
| **generated** (inferred from directives, later) | GraphLink, inlined in the operation (one more query, exact projection) | the projected type, decoded by its `fromStore` |

- **Reuse what exists.** Resolver interfaces reuse the server's resolver generation, adapted to the data layer.
  Result types reuse the client's projected-type naming: one type per shape (`{id name}` and `{name id}` give
  `User_IdName`), and a selection covering every field gives the entity class itself (`User`). Named fragments expand
  into the selection as on the client; two operations spreading the same fragment share one type, so a hand-written
  resolver keeps one signature for both.

The hand-written contract (method naming follows the server's resolver generation):

```dart
abstract interface class UserResolvers {
  Future<Map<String, String?>> password(GLDbContext ctx, List<String> userIds);
  Future<Map<String, List<Order_IdTotal>>> orders(GLDbContext ctx, List<String> userIds);
}
```

- **Keys, not objects.** The parent is projected, so it may be missing anything. The resolver receives the values of
  the `by` fields, which GraphLink always fetches.
- **`batch` decides the contract** (`@glResolved(by: [...], batch: Boolean)`), like `@glSkipOnServer(batch:)` on the API side:
  - `batch: true` (the default): one call per field per level with every key (above).
  - `batch: false`: one call per distinct key, `Future<List<Order_IdTotal>> orders(ctx, String userId)`. The
    developer's choice (N+1 by design). Async flavors run the calls concurrently (`Future.wait`), blocking flavors one
    after another. A null result follows the same rules as a missing key.
  - Inferred resolvers are generated batched when `batch` is not given; an explicit `batch: false` is respected.
- **A hand-written resolver owns its subtree.** For `orders { id total customer { name } }` it returns complete
  `Order_CustomerIdTotal` objects, `customer` included: GraphLink doesn't resolve below a hand-written resolver (it
  can't, the constructor needs `customer` before the next level would run). Generated resolvers hold store maps, so
  below them GraphLink keeps resolving level by level.
- **`ctx`** carries the client that ran the operation (same session) and the sub-selection of the field:

```dart
final class GLSelection {
  final Map<String, String?> _paths;    // schema path → store path
  const GLSelection(this._paths);

  Iterable<String> get paths => _paths.keys;                          // id, total, address.city, customerId, customer.name
  Iterable<String> get storePaths => _paths.values.whereType<String>(); // _id, total, addr.city, customer_id
  String? storeName(String path) => _paths[path];
  bool contains(String path) => _paths.containsKey(path);
}

// generated constant
const _findUserOrders = GLSelection({
  'id': '_id', 'total': 'total', 'address.city': 'addr.city', 'customerId': 'customer_id',
  'customer.name': null,   // not stored here; resolved field of Order, filled by this resolver
});
```

- `GLSelection` is a small runtime wrapper (so resolver signatures survive later additions) over one map from schema
  path to store path: both names, and the link between them, for resolvers that read the same store, a legacy driver,
  REST or GraphQL. Nested resolved paths have a null store name and are left out of `storePaths`. Embedded fields are dotted (`address.city`); nested resolved fields are included (`customer.name`): a hand-written resolver must fill them itself; the `by`
  fields of nested resolved fields are added (`customerId`).
- Each operation's selections are generated once as constants. Only resolvers use them: generated operations take the
  store projection from the IR.

## Decoding

- Each projected type has its own generated `fromStore(map)`, strict on its own stored fields (same rules as the
  entity's: missing non-null, wrong type, untagged value, null element all fail). The entity's `fromStore` is not used
  for projected results. One signature everywhere: no extra parameters, no holder class, no special getters; every
  field stays required in the constructor.
- `by` fields are fields of the projected type (exposed even when not selected).
- **Resolved values are put into the stored map as ready objects.** The generated client fetches the documents, reads
  the keys (same codec expression as `fromStore`), calls each resolver once, puts the results under the field's schema
  name, then calls `fromStore`. For a resolved field `fromStore` doesn't decode: it takes the value as is, after a type
  check.

```dart
final docs = await adapter.find(command);
final ids = {for (final d in docs) _decodeId(d['_id'])}.toList();
final orders = await resolvers.orders(ctx, ids);          // Map<String, List<Order_IdTotal>>

return [
  for (final d in docs)
    User_IdOrders.fromStore({...d, 'orders': orders[_decodeId(d['_id'])] ?? const <Order_IdTotal>[]}),
];
```

  - The missing-key rules live in the generated client: null for a nullable field, `[]` for a list, `GLResolveException`
    for a non-null field.
  - A legacy document field with the resolved field's name is overwritten by the resolver's value.
  - No `toStore` is needed on types for resolved fields.

## Rules (validated in the IR)

| Case | Result |
|---|---|
| `by` names a stored field of the same entity | ok |
| `by` names a resolved field, an unknown field, or is empty | error |
| no `by` and no `@glId` field | error |
| `by` names a field twice, a list or an embedded object | error |
| `@glResolved` on the `@glId` field, with `@glField`, or outside an entity | error |
| a resolved interface or union | error for now |
| another field stored under the resolved field's name | error (the resolved value would overwrite it) |
| several `by` fields | a generated key class (`UserOrdersKey { tenantId, userId }`) instead of a scalar |
| same key on several parents | sent once; the value is shared |
| null key | resolver not asked; null, or empty for a list; error if the field is non-null |
| key missing from the returned map | null for a nullable field, empty for a list, `GLResolveException` for a non-null field |
| resolver throws | the operation fails |
| `_all_fields` | includes resolved fields, like any other field (only `@glSkipOnClient` fields are left out, as today). The selection then covers the whole entity, so the result type is the entity class itself (shape naming). Cycles (`User.orders` → `Order.user` …) stop at `@glExpand(depth:)`. Cost: a whole-entity fetch calls every resolver of the entity |
| inserts and patches | resolved fields are read-only and not accepted |

## Built in Java

- One interface per entity (`UserResolvers`), only for the entities whose resolved fields some operation returns.
  `GraphLinkDataClient` takes them all in its constructor and requires each.
- One method per shape of a field: `orders` returns the whole target, `orders_TotalUserUserId` a selection of it (the
  suffix is the projected type's). Adding an operation never changes an existing signature.
- `GLDbContext { client, selection }`, `GLSelection`, `GLResolving`, `GLResolveException`; key classes (`UserStatsKey`).
- Only the root documents are resolved: stored fields cannot hold entities, so nothing deeper has a resolver to call.
- `fromStore` takes a resolved field as the ready object (a cast); `toStore` leaves it out.
- Types and enums only resolved fields reach are generated without a store form.
- An auto-generated operation returns whole entities, so it calls every resolver of the entity. A resolver that uses
  such an operation through `context.client` can recurse when the entities resolve each other: declare an operation
  that selects what it needs.
- A resolver that fails after `findOneAndUpdate` / `findOneAndDelete` fails the operation, but the write has happened.

Tests: `data_integration_tests/schema/resolved.graphql`, `ResolvedFieldsTest`.

## Open points

- Storing resolved data (to decide later): `toStore` skips resolved fields, so saving an object drops their values. A
  resolver for the store direction, written like the read resolvers, could save them.
- In a cycle of resolved fields, the client's cycle rule makes them nullable on the entity (see "Entity types and API
  types" in `data-layer-mongo.md`).
- `fromStore(user.toStore())` does not hold for an entity with a non-null resolved field: `toStore` leaves it out and
  `fromStore` expects it. Only the generated client, which adds resolved values first, decodes such entities.
- Decided 2026-12-05: the generated names stay without a `GL` prefix (`UserResolvers`, `UserOrdersKey`), and a selection
  gets a suffixed method (`orders_TotalUserUserId`).
- Directive-inferred resolvers (which directive, which cases): later.
- Build order: projected types (with their `fromStore`) come before queries in `data-layer-mongo.md`; the resolver
  interfaces, `GLSelection` and the generated code come after them.
- Languages other than Dart: the contract is the same, in each flavor's async or blocking form.

## Considered and set aside

| Option | Why not |
|---|---|
| Lazy getter (`@glLazy`): load on first access, batched per result, cached | getters can't await in async languages; hidden I/O in getters; mutable state in entities. Selection already says what to load. May come back if a real need appears; nothing here blocks it |
| Resolver receives the parent objects | the parent is projected and may lack the fields the resolver needs |
| Resolver receives keys, GraphLink loads the targets | only works for entities in a known store; this is what generated resolvers do |
| Resolvers return entities, converted with `toStore` then decoded by `fromStore` | a round trip for nothing, and ties resolved fields to `toStore` on types |
| Resolvers return entities, converted by a generated copy | stable hand-written signatures, but hand-written resolvers are rare: one shape for both kinds wins |
| Reusing `@glSkipOnServer` on entities | "skip on server" reads wrong on server-only types |
