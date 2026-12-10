# Data layer: inferred resolvers

> Changed 2026-12-10 by `data-layer-resolution-engine.md`: resolution follows the selection, hand-written resolvers fill one level and return rows, one method per field. Its table "What this changes in other plans" lists the rules here that no longer hold.

Status: designed 2026-12-10; steps 1, 2 and 5 built (IR), no serializer yet, so generation fails on a generated resolver
with "add infer: false". Java is the reference implementation; the other data clients follow it.
Builds on `data-layer-resolved-fields.md` (the resolver contract), `data-layer-mongo.md` and the vision's principles 11
(designed for SQL too, no store emulated on another) and 12 (explicit, errors that state the fix, few concepts).

## Goal

GraphLink is a generator: when a `@glResolved` field points at another entity, GraphLink writes the resolver itself, as
one batched query per field per level, with the exact projection. Hand-written resolvers remain for what can't be
generated, or when the schema asks for one with `infer: false`.

## Syntax

```graphql
type User @glEntity(collection: "users") {
  id: ID! @glId
  region: String!
  orders: [Order!] @glResolved(by: ["userId"], byType: "Order")   # generated, to-many
  stats: Stats! @glResolved(by: ["region", "id"], batch: false)  # hand-written: Stats is not an entity
}

type Order @glEntity(collection: "orders") {
  id: ID! @glId
  userId: ID!
  total: Float!
  user: User @glResolved(by: ["userId"])                           # generated, to-one
  history: [Order!] @glResolved(by: ["region"], infer: false)      # hand-written, asked for
}
```

Arguments of `@glResolved`:

| Argument | Meaning | Default |
|---|---|---|
| `by` | a list of the key field(s), on `byType` | the `@glId` of `byType` (as today: the `@glId` of the declaring type) |
| `byType` | the type that holds the `by` field: the declaring type or the field's type, nothing else | the declaring type |
| `infer` | `false` asks for a hand-written resolver even when one could be generated | `true` |
| `batch` | hand-written only, as today | `true` |

"Declaring type" is the type that declares the resolved field (`User` for `User.orders`); "target type" is the field's
type (`Order`).

## The two shapes

The other side of the key is always the `@glId` of the other type, like an SQL foreign key that points at a primary key.

| `byType` | Shape | Query (Mongo) | Query (SQL, later) |
|---|---|---|---|
| declaring type | to-one: `Order.user`, `Order.userId = User.id` | `users {_id: {$in: keys}}` | `WHERE id = ANY($1)` |
| target type | to-many: `User.orders`, `Order.userId = User.id` | `orders {userId: {$in: keys}}` | `WHERE user_id = ANY($1)` |

- Cardinality comes from the field type: a list gets every matching row.
- To-one with a list field is an error (a `@glId` matches at most one row).
- To-many with a single field (`profile: Profile @glResolved(by: ["userId"], byType: "Profile")`) is allowed. Several rows
  for one key **throw** (non-unique result) and fail the whole operation, naming the field and the key. Decided
  2026-12-10: GraphLink can't enforce uniqueness in the data, so it reports it. There is no sort on relations, so the
  "first with a sort" rule of find-one does not apply yet.
- Self-references (`Employee.manager` / `Employee.reports`, both `by: ["managerId"]`): `byType` can't tell the sides
  apart, so the field type does: a single field is to-one (`manager`), a list is to-many (`reports`). The rare reverse
  one-to-one on the same type needs `infer: false`.
- A bare `@glResolved` on a single entity field (`profile: Profile @glResolved`) matches `Profile.id = User.id`, a
  one-to-one on a shared primary key. Allowed (it is what the defaults say); document it, it is usually a missing `by`.
- No lists of references (`orderIds: [ID!]`) and no many-to-many: they wait for SQL and join tables (`byType` naming a
  join type is the expected extension).

## When a resolver is generated

Decided by the target type, never by which arguments are written:

| Target | Result |
|---|---|
| an `@glEntity` of the same store, `infer` not `false` | **generated**; if it can't be, generation fails with the fix (see Errors) |
| anything else (scalars, enums, plain types like `Stats`) | hand-written, as today |
| `infer: false` | hand-written, as today |

Generated resolvers are private to the client: no interface method, no constructor argument. An entity whose resolved
fields are all generated has no `XxxResolvers` interface at all.

## Defaults pass (IR)

One pass fills every default before anything else reads `@glResolved`, so later code never applies a default itself:

- `byType` absent: the declaring type.
- `by` absent: the `@glId` of `byType`. Today's inline default in `_keyFieldsOf` moves into this pass.
- `infer` absent: `true`.

After the pass the IR holds the decision explicitly on `GLResolver` (see IR model). Serializers and later passes read
`GLResolver`, never the raw directive.

## Errors

Each names the field (`Type.field`) and says the fix. All at generation time.

| Case | Message says |
|---|---|
| `byType` is neither the declaring type nor the field type | the two allowed types |
| `byType` is the field type on a hand-written resolver | `byType` is for generated resolvers: name fields of the declaring type |
| `by` field missing on the declaring type, present on the target, no `byType` | add `byType: "Order"` |
| list of lists on a generated resolver | `infer: false` |
| `by` field not on `byType` | `'x' is not a field of Order` (exists today, now looked up on `byType`) |
| key types differ (`String` vs `ID`), nullability ignored | both fields and their types |
| key type not `ID`, `String`, `Int`, `Long` or an enum (Float, BigDecimal, DateTime, Boolean, other scalars, lists, objects) | the allowed types, or `infer: false` |
| several names in `by` on a generated resolver | one field, or `infer: false` |
| `batch` on a generated resolver | `batch` is for hand-written resolvers: add `infer: false` or remove it |
| to-one with a list field (not a self-reference) | make it single, or set `byType` to the target |
| target entity in another store (not built: there is one store) | `infer: false` |

Why those key types: rows are grouped by comparing keys in code, and the comparison must be exact in every language and
store (`1.0` vs `1.00`, rounding, Mongo milliseconds vs Postgres microseconds).

## Runtime rules

- Keys are collected from the documents of a level; null keys are skipped (the field gets the missing value), duplicates
  are sent once, no keys means no query. `GLResolving.resolve` already does all three; generated resolvers plug into it.
- Keys sent to the store are encoded with the codec of the field being queried (`User.id`'s for to-one, `Order.userId`'s
  for to-many), so a hex-string reference matched against an ObjectId `_id` works.
- Grouping compares decoded values (both sides as their GraphQL type), never stored values.
- Missing values follow today's `GLMissingResult`: null for a nullable single field, empty list for a list, error for a
  required single field.
- The key on the queried side is always fetched and **exposed** on the projected type, selected or not (decided
  2026-12-10): `Order.userId` for to-many, the target's `@glId` for to-one. Same rule as `by` fields today
  (`data-layer-resolved-fields.md`, "`by` fields are fields of the projected type"). Example:
  `findUsers { id orders { id total } }` returns `User_IdOrders { id, orders: List<Order_IdTotalUserId> }`.
- **Level by level.** Generated results are store maps, so GraphLink keeps resolving below them: one query per resolved
  field per level, for all documents of that level. A hand-written resolver below a generated one is called once with
  every key of its level. Below a hand-written resolver nothing changes: it owns its subtree, as today.
- Cycles: explicit selections go exactly as deep as written. A whole-entity result (auto-generated operations) can hold
  itself (`User.orders` → `Order.user` → `User.orders`), so a generated resolver is not followed again with the same
  selected type: the repeated field is left unfilled. **Open**: what a non-null field there should do.
- Native queries, finds and findAndModify all go through the same resolve method, so they get generated resolvers with
  no extra work (`data-layer-native-queries.md`: resolvers run on returned entities).

## IR model

In `gl_grammar_resolved_extension.dart`:

```dart
class GLResolver {
  final GLTypeDefinition entity;          // declaring type
  final GLField field;
  final GLTypeDefinition byType;          // filled by the defaults pass
  final List<GLField> keyFields;          // on the declaring type: where the keys are read
  final GLRelation? relation;             // non-null: generated
  final bool batch;
  final GLMissingResult onMissing;
  final String? keyClassName;
}

/// A generated resolver: which store field is matched against which key. Store-neutral.
class GLRelation {
  final GLTypeDefinition target;          // the entity queried
  final GLField matchedField;             // queried: target @glId (to-one) or the by field on the target (to-many)
  final bool many;                        // the field is a list
}
```

`resolvedCallsOf(projection)` today only looks at the root result type and only builds hand-written calls. Generalize
it:

- A `GLResolvedCall` for a generated resolver carries a `GLRelationQuery`: the target's collection, the projected child
  type (the field's selected type), its stored paths (the selection plus `matchedField`), and the calls of that child
  type, built by the same function (recursion = level by level).
- `resolverInterfaces` only collects hand-written calls, at every level reached through generated ones.
- `addResolverKeys` also adds `matchedField` to the child selection (exposed, see above).

Dialect (`gl_store_dialect.dart`): one more method, store-neutral input, Mongo output:

```dart
Map<String, Object> relationCommand(GLRelationQuery query);
// Mongo: {find: "orders", filter: {userId: {$in: {$gl: "keys"}}}, projection: {...}}
const glKeysSlot = 'keys';
```

## Java (reference)

- `JavaDataResolverSerializer.members` emits, per generated call, a private method that plugs into the existing
  `GLResolving.resolve(..., keys -> <invoke>, missing)` in place of the interface call:
  1. encode the keys with `matchedField`'s codec, run the relation command with the keys slot bound;
  2. resolve the rows' own resolved fields (the nested resolve method, generated recursively);
  3. decode each row with the child projected type's `fromStore`;
  4. group by the decoded `matchedField`: `Map<K, List<V>>` for `many`, `Map<K, V>` otherwise, where a second row for
     the same key throws.
- Runtime (`java_data_runtime_constants.dart`, `GLResolving`): two small helpers, `groupMany` and `groupOne` (the
  throwing one). No other runtime change.
- `java_data_serializer.dart`: the client constructor only takes interfaces that still have methods (all generated
  means no argument).
- Everything through `JavaCodeGenUtils` (`createMethod`, `ifStatement`, `forEachLoop`, ...).

## Steps

1. **IR tests first**, `test/data_layer/inferred_resolver_ir_test.dart` (inline `const` schemas, no generated strings):
   defaults pass (each default filled, `by` looked up on `byType`), generated vs hand-written by target type and
   `infer`, both shapes and their `GLRelation`, every error of the table, nested calls (generated → generated →
   hand-written), `resolverInterfaces` without generated methods, exposed `matchedField` and projected type names,
   Mongo `relationCommand` (stored names from `@glField`, `_id` for the `@glId`).
2. **IR**: register `byType` and `infer` in `built_in_dirctive_definitions.dart`; defaults pass; `GLRelation` /
   `GLRelationQuery`; generalized `resolvedCallsOf`; dialect method.
3. **Java serializer and runtime**, then a Java serializer test on one schema.
4. **Integration**, `data_integration_tests/schema/inferred.graphql` + `InferredResolversTest.java`, against Mongo:
   to-one with a hex string referencing an ObjectId `_id`; to-many; three levels with one find per level (count the
   commands); a hand-written resolver under a generated one (gets all keys of its level once); null key; missing
   required to-one (error); duplicate keys sent once; no keys, no query; single to-many field with two matching rows
   throws; `@glField` stored names; findAndModify; native find; the exposed key on the projected type.
5. **Existing schema** `data_integration_tests/schema/resolved.graphql` changes meaning: add `infer: false` to
   `Order.user` and `User.orders` so `ResolvedFieldsTest` keeps testing hand-written resolvers (without it `Order.user`
   becomes generated and `User.orders` becomes an error: a list with the key on the declaring type).
6. **Other data clients**: Kotlin, TypeScript, Python, Go, Dart, following Java, each with its integration test.
7. **Docs and CHANGELOG** (site data-layer pages: the two shapes, `byType`, `infer`, the exposed key, the duplicate
   error); a pointer from `data-layer-resolved-fields.md` ("generated (inferred from directives, later)") to this plan.

## Out of v1

- Filter, sort or limit on a relation ("active orders, newest first"): `infer: false`.
- Composite keys: `infer: false`.
- Lists of references, many-to-many, join tables: with SQL.
- A target in another store: `infer: false`.

## Noticed, not in scope

- The CLI exits with code 0 on a parse error (seen with an unknown `by` field). Report separately.
