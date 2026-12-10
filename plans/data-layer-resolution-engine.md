# Data layer: resolution engine

Decided 2026-12-10. One engine resolves every resolved field, generated or hand-written, level by level, from the
**selection**. Implemented 2026-12-10 in Java, Kotlin, TypeScript, Python, Go and Dart. A hand-written resolver fills one level and returns **rows**. This replaces
`plans/data-layer-selection-cycles-prompt.md` and changes rules of `data-layer-resolved-fields.md` and
`data-layer-inferred-resolvers.md` (listed under "What this changes"). Read both first. IR tests first.

## The problem today

```graphql
type User  @glEntity(name: "users")  { id: ID! @glId  name: String!  orders: [Order!] @glResolved(infer: false) }
type Order @glEntity(name: "orders") { id: ID! @glId  userId: ID!  total: Float!  user: User @glResolved(by: ["userId"], infer: false) }
```

1. **Types are walked, not the selection.** `resolvedCallsOf` loops over `projection.resultType.fields` and
   `_addSelection` walks types (`gl_grammar_resolved_extension.dart`). `findOrders { id userId total }` reduces to
   the class `Order` (its only missing field is the cyclic `user`), so the `user` resolver is called although `user`
   was not selected. Types are a graph (`User → Order → User …`), so two guards were added: `visiting` in
   `_addSelection` and `followed` in `_callsOn`. The client's selection is a tree: the all-fields fragments already
   break the cycle (`_all_fields_User { … orders { id userId total } }`).
2. **A hand-written resolver owns its subtree.** It must fill every nested resolved field itself, so it needs one
   method per selected shape (`orders`, `orders_StatusTotal`) and must read `context.selection` to be correct.
3. **Hand-written resolvers can loop.** `orders()` calls `context.client.queries.findOrders()`, which selects `user`
   and calls `user()`, which calls `findUsers()`, which selects `orders` … `StackOverflowError`
   (`data_integration_tests/java_example`). No rule inside one query stops this: each call is a new operation.

## Rules

1. **The selection decides, at every level.** Calls and `GLSelection` come from the operation's selection with
   fragments expanded (`_collectProjection`), never from result types. A field that is not selected is not resolved,
   whatever its class declares. Keys (`addResolverKeys`) and the matched field of a generated resolver are still
   added. `visiting` and `followed` are deleted: an expanded selection is finite. No cycle rule exists in the data
   layer; the client's fragments are the only one.
2. **Every resolver fills one level.** GraphLink resolves what is selected below any resolver, generated or
   hand-written, with the same engine: one call per resolved field per level, with every key of that level.
3. **A hand-written resolver returns rows.** For an entity target it returns the target's **row type** (see "Row
   classes"), which has no resolved fields, so there is nothing to fill and nothing to forget. For any other target it
   returns the declared type (`Stats`, `Integer`, an enum).
4. **One method per resolved field.** The method no longer depends on the shape selected. `orders_StatusTotal` and
   all suffixed methods go away; GraphLink builds the selected class.
5. **Everything stays a store map until the end.** A resolver's result is converted to its store form
   (`row.toStore()`, `stats.toStore()`, scalar and enum codecs) and put into the parent document. Generated resolvers
   already produce store maps. Keys of the next level are read from those maps. The root's projected class decodes
   the whole tree once with `fromStore`, which decodes resolved fields like stored ones (no more "ready object" cast).
6. **`context.rows` reads without resolving; `context.client` stays.** `rows` is the normal way inside a resolver
   and cannot loop. `client` stays for a resolver that needs resolved data to compute its value.
7. **A loop through `context.client` is an error, not a stack overflow.** See "Re-entry guard".

## Row classes

**Only an entity with at least one resolved field gets a row class** (decided 2026-12-10). Every other entity is
already its own row: its class has stored fields only.

The **row type** of an entity is decided once on the IR, and every later step reads it:

| Entity | Row type |
|---|---|
| has a resolved field (`User`, `Order` above) | a generated `<Entity>Row`: every stored field, no resolved field, with `toStore` / `fromStore` (same codecs, same `@glField` stored names, same strictness as the entity) |
| has none (`Payment`) | the entity class itself; nothing is generated |

```java
public final class OrderRow { String id; String userId; Double total; OrderStatus status; String createdAt; … }
Map<String, List<Payment>> payments(GLDbContext context, List<String> keys);   // Payment has no resolved field
```

- A schema type named `<Entity>Row`, for an entity that gets a row class, is an error that names both types and says
  to rename one. No check for entities without resolved fields: no name is taken.
- Adding the first resolved field to an entity changes its row type from `Payment` to `PaymentRow` in resolver
  signatures and rows twins. Accepted: the compiler points at every place to change.
- Entity classes don't change: they still carry resolved fields and are what operations return.

## Resolver contract

```java
public interface UserResolvers {
   Map<String, List<OrderRow>> orders(GLDbContext context, List<String> keys);
   Map<UserStatsKey, Stats> stats(GLDbContext context, List<UserStatsKey> keys);   // not an entity: declared type
   Map<String, Integer> rank(GLDbContext context, List<String> keys);
}
public interface OrderResolvers {
   Map<String, UserRow> user(GLDbContext context, List<String> keys);
}
```

- `batch: false`: one call per key, returning `List<OrderRow>` / `UserRow` / `Stats`, as today but with rows.
- Missing keys: unchanged (`null`, empty list, `GLResolveException` for a non-null field).
- Whatever the query selects under `orders` (`{ total status }`, `{ id user { name } }`, the whole entity), the same
  `orders()` is called. GraphLink builds `Order_StatusTotal` or `Order` from the rows and resolves `user` if selected.
- `context.selection` stays as information (which paths are selected, their stored names), so a resolver can read
  less. Correctness never depends on it.

```java
public Map<String, List<OrderRow>> orders(GLDbContext context, List<String> userIds) {
    return context.rows.findOrders(new OrderFilter().userIdFilter(new GlidFilter().in(userIds)))
        .stream().collect(Collectors.groupingBy(OrderRow::getUserId));
}
```

## Rows API

`GLDbContext { client, rows, selection }`. `rows` is a generated `GraphLinkDataRows`, also reachable as
`client.rows`.

- One twin per declared data **query** of the run, same name and arguments. No twins for mutations.
- A twin runs the same command template with the projection of every stored field of the entity, skips resolution,
  and decodes with the row type: `List<OrderRow>` for a find, `OrderRow` for a find one (same "more than one match"
  rule), count and exists unchanged.
- Native queries: a twin when the query returns the entity (decoded with the row type, strict: a pipeline that drops
  a non-null stored field fails like it does today). A native query returning anything else gets a twin with the same
  return type, minus resolution. To verify against `data-layer-native-queries.md` during step 1.

## Re-entry guard

`context.client` is a view of the same client (same adapter, resolvers and session) that carries the **resolution
path**: the `(Entity.field, key)` pairs being resolved above it. Operations called through it extend the path. Before
a resolver is asked for keys, any key whose `(Entity.field, key)` is already on the path throws `GLResolveException`
with the path:

```
User.orders resolves back into itself for key u1: User.orders[u1] → Order.user[u1]. Read with context.rows.
```

- Same field **and** same key, not just same field: `Employee.reports` through `client` ends at employees without
  reports (empty key set, no call), so it must not throw.
- Carried on the client view, not in a thread-local: works in every language, sync or async, including Go.
- A client the user captures outside the context starts a fresh path: the guard does not apply. Documented.
- Generated resolvers never call a client, so they only push onto the path.

## Non-entity targets

- Types reached only through resolved fields (`Stats`) get a store form (`toStore` / `fromStore`) like embedded
  types. This reverses "Types and enums only resolved fields reach are generated without a store form"
  (`data-layer-resolved-fields.md`, "Built in Java").
- `@glResolved` outside an entity is already an error, so nothing is resolved below a non-entity target.

## IR

In `gl_grammar_resolved_extension.dart`:

- `resolvedCallsOf(projection)` walks the expanded selection of `projection.element`; each selected field with a
  resolver gives a `GLResolvedCall`, and its children come from that field's sub-selection, for both kinds.
  `GLResolvedCall.children` moves out of `GLRelationQuery` onto the call.
- `_addSelection` builds `GLSelection` from the sub-selection, not the type.
- A hand-written call's method is the field's code name, no suffix. `resolverInterfaces` gives one method per
  hand-written resolved field, typed with the row type or the declared type.
- New: `rowTypeOf(entity)`: the entity itself when it has no resolved field, else its row class (fields, stored
  names, codecs; resolved fields excluded). The `<Entity>Row` name check runs only for entities that get one. Also
  `rowsOperations` (one twin per data query: kind, command, return).
- Plain types reached through resolved fields are marked as needing a store form.
- Delete `visiting`, `followed`, and the "not followed again with the same selected type" rule.

## What this changes in other plans

| Plan | Rule | Now |
|---|---|---|
| `data-layer-resolved-fields.md` | "A hand-written resolver owns its subtree" | it fills one level; GraphLink resolves below |
| same | every resolver returns the projected type; one method per shape | rows / declared type; one method per field |
| same | "Resolvers return entities, converted with `toStore` then decoded by `fromStore`" was set aside | taken, with row classes; the round trip is the price of one engine |
| same | `fromStore` takes a resolved field as a ready object | decodes it from its store form |
| same | types reached only by resolved fields have no store form | they have one |
| same | `_all_fields` cycles "stop at `@glExpand(depth:)`" | they stop where the client's fragments stop |
| `data-layer-inferred-resolvers.md` | "Below a hand-written resolver nothing changes: it owns its subtree" | the engine continues below it |
| same | Cycles rule and its open non-null question | gone: the selection is finite |
| same | generated rows decoded with the child `fromStore`, then grouped | grouped as store maps, decoded once at the root |

Both plans point here (added 2026-12-10); their text stays as history.

## Steps

1. **IR tests**, `test/data_layer/resolved_ir_test.dart` and `inferred_resolver_ir_test.dart` (inline `const`
   schemas, no generated strings). Schema with `User.orders` and `Order.user`, both `infer: false`, once with
   `user: User` and once with `user: User!` (the client's cycle pass makes both nullable; the expectations are the
   same):
   - `query rows { findOrders { id userId total } }` has no resolver call.
   - auto `findUsers`: the `orders` selection is `id, userId, total, status, createdAt`, no `user.*`.
   - auto `findOrders`: the `user` selection is `id, name, email, orders.*`, no `orders.user`, and the `user` call has a
     child `orders` call.
   - named fragments and inline fragments are expanded.
   - `usersWithOrders` (`orders { total status }`) and `findUsers` use the same `orders` method; no suffixed method.
   - interfaces are typed with `OrderRow` / `UserRow`, `Stats`, `Integer`; a resolver whose target entity has no
     resolved field (`Payment`) is typed with the entity class.
   - `rowTypeOf`: an entity without a resolved field is its own row type and no row class is generated for it; an
     entity with one gets `<Entity>Row` with stored fields only, `@glField` names, codecs.
   - `OrderRow` declared in the schema is an error when `Order` has a resolved field, and fine when it has none.
   - rows twins: one per data query, none for mutations, return types.
   - `Stats` gets a store form.
   - replace "a whole result stops when a relation comes back to the same type" with: the calls under a generated
     resolver go as deep as the fragment (no `user` under the `orders` of `findUsers`).
2. **IR**: the items under "IR".
3. **Java serializer and runtime**: row classes, `GraphLinkDataRows`, `GLDbContext.rows`, the client view with the
   path, resolution on store maps at every level, `fromStore` decoding resolved fields, `toStore` on plain resolved
   types. Everything through `JavaCodeGenUtils`.
4. **Integration** against Mongo:
   - `java_example`: the two resolvers switch to `context.rows` and rows; `make run` ends without error.
   - a resolver whose target has no resolved field returns the entity class and no `<Entity>Row` file is generated.
   - `ResolvedFieldsTest`: new signatures (one method per field, rows).
   - new `ResolutionEngineTest`: an unselected resolved field is not called (count calls); one method serves two
     shapes; `user` under hand-written `orders` is resolved by GraphLink; three levels mixing generated and
     hand-written (one call per field per level); a resolver looping through `context.client` throws the path error;
     `Employee.reports` through `context.client` ends without an error; a rows twin never calls a resolver.
5. **Other data clients**: Kotlin, TypeScript, Python, Go, Dart, following Java, each with its integration test.
6. **Docs and CHANGELOG**: rows, row classes, one method per field, `context.rows` vs `context.client`, the guard
   error. `plans/data-layer-selection-cycles-prompt.md` can be deleted.

## Considered and set aside

| Option | Why not |
|---|---|
| Entity class as the row | non-null resolved fields (`stats: Stats!`, `rank: Int!`) are required by its constructor, so the resolver would fill them: owning the subtree again |
| A row class for every entity | an entity without resolved fields is already a row: a second class with the same fields would only add names and conflicts |
| Make every resolved field nullable on the entity class | silently relaxes declared non-null fields everywhere, and values put there would be ignored |
| Raw store maps as rows | untyped |
| Remove `context.client` | a resolver that needs resolved data to compute its value would have no way to get it; the guard makes the loop a clear error instead |
| Guard on field only | false positive on recursion that ends (`Employee.reports`) |
| Guard in a thread-local | no equivalent in async and Go code; the client view works everywhere |
| Keep "owns its subtree" and read `context.selection` | one method per shape, correctness depends on the user, loops stay |
