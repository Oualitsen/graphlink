# Data layer: native queries (MongoDB, Java, read-only)

> Extended 2026-12-11 by `data-layer-native-writes.md`: `update`, `delete`, `findAndModify` on `Mutation`; checks 6 and 11 change there.

Decided with the user on 2026-12-06. Built 2026-12-06 for Java (IR, runtime, serializer, `NativeQueriesTest`); see "Built" at the end. Read `CLAUDE.md`, `plans/data-layer-mongo.md` ("Target entity",
"Storage layout") and `plans/data-layer-vision.md` (principles 11 and 12) first.

## Goal

A data operation whose MongoDB command is written by hand in the schema. GraphLink does not build the command. It only:

- fills the argument slots at runtime,
- sends the command to the adapter,
- decodes the result with `fromStore`,
- runs the resolvers of returned entities.

This is also the answer to aggregations for now: a native `aggregate` with a declared result type.

> Changed 2026-12-13: declared aggregations are planned in `data-layer-aggregations.md`; native `aggregate` stays for what that plan leaves out.

```graphql
type CustomerRevenue {
  customerId: ID! @glField(name: "_id")
  total: Float!
  orders: Int!
}

type OrderSummary {
  id: ID! @glId
  total: Float! @glField(name: "amount")
}

extend type Query @glData(entity: "Order") {           # Order is @glEntity(name: "orders")
  latestPaid(customerId: String!, since: DateTime): [Order!]! @glData(native: """
    { "find": "orders",
      "filter": { "customerId": {"$gl": "customerId"}, "paidAt": { "$gte": {"$gl": "since"} } },
      "sort": { "paidAt": -1 }, "limit": 20 }
  """)

  orderSummaries(customerId: String!): [OrderSummary!]! @glData(native: """
    { "find": "orders", "filter": { "customerId": {"$gl": "customerId"} }, "projection": { "amount": 1 } }
  """)

  revenueByCustomer(since: DateTime!): [CustomerRevenue!]! @glData(nativeFile: "native/revenue_by_customer.json")

  usedStatuses: [OrderStatus!]! @glData(native: """ { "distinct": "orders", "key": "status" } """)

  paidCount(since: DateTime!): Int! @glData(native: """
    { "count": "orders", "query": { "paidAt": { "$gte": {"$gl": "since"} } } }
  """)
}
```

## Decisions

| Topic | Decision |
|---|---|
| Form | `@glData(native: """...""")` inline (the main use) or `@glData(nativeFile: "...")`, exactly one of them, on a field only (not on a root block). `entity:` comes from the block or the field as today |
| Text | The full MongoDB command in MongoDB's database-command syntax (`find`, `aggregate`, `distinct`, `count`), valid JSON. GraphLink never rewrites it, apart from filling the slots |
| Slots | `{"$gl": "<argument>"}`, the same slot node the built templates use (`glSlot`, `gl_store_dialect.dart`). There is no `$name` shorthand: the user chose `$gl` because it shows that GraphLink fills the value and it keeps the text valid JSON |
| Scope | Read-only, `Query` fields only, Java client only |
| Dispatch | The adapter recognizes the command name and calls the matching driver method. An unknown command name is a generation error |
| Single result | A non-list result type with more than one matching document throws "more than one result" at runtime. GraphLink adds no limit; the author writes `"limit": 1` when that is what they mean |
| Collection | The command's collection (the value of `find` / `aggregate` / `distinct` / `count`) must be the target entity's collection. Collections named inside the text (`$lookup.from`, `$unionWith`) are not checked |
| Result types | An entity, any object type, or a list of one. A non-entity object type becomes a stored type: it gets `fromStore`, the stored-type checks and `@glField(name:)`. `distinct` returns a list of scalars or enums; `count` returns `Int` or `Long` |
| Arguments | Scalars, enums and lists of them, each encoded with its own store codec. No inputs in this version |
| Null argument | Same rule as built operations: a slot bound to null removes its key, and any parent left empty |
| Resolvers | They run on returned entities, the same as a built `find` |
| Projection | A `find` with a `"projection"` must cover the stored keys its result type needs (see the checks) |

## Generation checks (all errors)

Each message names the field (`Query.latestPaid`) and says how to fix it.

1. `native` and `nativeFile` are both given, or `native` is given on a root block.
2. The text (or the file) is not valid JSON, or is not a JSON object. For `nativeFile`, the file can't be read.
3. The first key is not `find`, `aggregate`, `distinct` or `count`.
4. A key the adapter does not map for that command (table below). Nothing is dropped without a message.
5. The command's collection is not the target entity's collection.
6. The field is on `Mutation`, or an `aggregate` pipeline contains `$out` or `$merge` (read-only for now).
7. A slot names no argument of the field.
8. An argument is not used by any slot.
9. An argument is an input, or another type that isn't a scalar, an enum or a list of them.
10. The result type doesn't fit the command: `find` / `aggregate` need an object type or a list of one, `distinct` a list of scalars or enums, `count` `Int` or `Long`.
11. `@glAllowEmptyFilter`, or any other data-operation argument rule, on a native field.
12. The projection check, for `find` only:
    - Inclusion projection (values `1` / `true`): every required stored key of the result type must be covered.
    - Exclusion projection (`0` / `false`): no required stored key may be excluded.
    - `_id` is included unless `"_id": 0`.
    - A key covers everything under it (`"address": 1`); a dotted path covers only that path (`"address.city": 1`).
    - Keys come from `storedKeysOf`, so COLUMNS fields count through their column keys and `@glField(name:)` renames apply.
    - Required means a non-null field, and inside an embedded object that is projected at all, its non-null fields.
    - The stored `by` fields of the result type's `@glResolved` fields must be projected too, otherwise the resolver gets null.
    - Projection values that compute something (`$slice`, `$elemMatch`, expressions): error "cannot be checked; use an `aggregate`". Revisit if needed.
    - `aggregate` output is not checked; the author is responsible, and decoding stays strict at runtime.

Keys allowed in this version (rule 4):

| Command | Keys |
|---|---|
| `find` | `filter`, `sort`, `projection`, `limit`, `skip` |
| `aggregate` | `pipeline`, `cursor`, `allowDiskUse` |
| `distinct` | `key`, `query` |
| `count` | `query`, `limit`, `skip` |

More keys (`collation`, `hint`, `maxTimeMS`) are added when someone needs them, each with a test.

## Steps

### 1. IR (`test/data_layer/native_ir_test.dart` first, inline schemas)

- `built_in_dirctive_definitions.dart`: `native` and `nativeFile` arguments on `@glData`.
- New `parser_extensions/gl_grammar_native_extension.dart`:
  - `GLNativeOperation` with: the field, the target entity, the command name (enum `find`, `aggregate`, `distinct`, `count`), the parsed command (`Map<String, Object?>`, slots kept as `glSlot` nodes), the argument list, and the result kind (one or many).
  - Text parsing: `dart:convert` `jsonDecode`, then walk the tree to collect slots and run the checks above.
  - `nativeFile` resolves relative to the `.graphql` file that declares it. Check how `gl_grammar_io.dart` keeps file paths; if the declaring file isn't known on the field, stop and ask.
- Native fields must not also enter the built-operation path (`gl_grammar_operation_extension.dart`). Find where data fields are classified and branch there, so a native field never gets a filter, patch or options.
- Result types: add every non-entity object type returned by a native operation, and the embedded types reachable from it, to the stored types. Today `validateEntities` (`gl_grammar_entity_extension.dart:43`) builds `storeTypes` from entities and embedded types, and rejects `@glField` on any other type. Those types must get the stored-type validation and their `fromStore`.
- Distinct values and arguments: their codec comes from their own GraphQL type (`scalarCodecs[token].db`, built-in `DateTime` / `BigDecimal` tags, enum stored values). Write a helper next to `storeTagOf` that works on a type token rather than a field.

### 2. Java runtime (`java_data_runtime_constants.dart`)

- `GLDbBinder.bind` only walks maps; lists are passed through untouched, so a slot inside a pipeline is never filled. Make it walk lists:
  - fill slots inside list elements;
  - an element that is a slot bound to null is removed;
  - an element map left empty by removals is removed (an empty `$match` stage, for instance).

  Then check what MongoDB does with what remains: a stage `{ "$match": {} }` is valid, but a stage left as `{}` is rejected. Add binder cases for each (`data_integration_tests/cases/binder_cases.json`), and probe on mongo:7 before settling the rule.
- Generated code calls `adapter.execute(GLDoc.of("native", <bound command>))`. The wrapper keeps MongoDB's native syntax apart from GraphLink's internal one: the internal `count` reads `filter`, while MongoDB's `count` command uses `query`.
- `GLMongoAdapter.execute`: a `native` branch dispatching on the command name:
  - `find`: `collection.find(filter)` plus `sort` / `projection` / `limit` / `skip`; returns `documents`.
  - `aggregate`: `collection.aggregate(pipeline)` plus `allowDiskUse`; returns `documents`. `cursor` is accepted and ignored, because the driver manages the cursor.
  - `distinct`: `collection.distinct(key, query, Object.class)`, converting each value through `fromBson`; returns `values`.
  - `count`: `countDocuments(query, CountOptions limit/skip)`; returns `n`.

  Every map value goes through `toBson`, so `$oid`, `$date` and `$numberDecimal` tags in the text work. Any other Extended JSON tag in the native text (`$numberLong`, `$regex`, `$binary`) is a generation error until `toBson` supports it.
- Adapters the user writes (`"generateAdapters": false`) must handle `native` too. Say so in the `GLDbAdapter` Javadoc.

### 3. Java serializer (`java_data_serializer.dart`)

- `javaLiteral` (line ~648) renders maps, strings and `toString()` of anything else. It has to render lists (`GLDoc.list(...)` or `java.util.Arrays.asList(...)`, whichever the runtime already has; add one if neither exists), booleans and `null`. Check numbers: a JSON `20` must stay an `int` / `long`, and `1.5` a `double`.
- One `private static final` command constant per native field, as built operations already do (line ~419).
- The method:
  - takes the arguments as typed parameters;
  - encodes them with their store codecs into the variables map;
  - binds and executes;
  - decodes the result:
    - `documents`: `fromStore` for each document, then the resolvers (reuse the built `find` path), and for a single result throw "more than one result" when there are more than one;
    - `values`: decoded scalars or enums;
    - `n`: the number.
- Render through `JavaCodeGenUtils` builders, as in the rest of the serializer.

### 4. Integration tests (`data_integration_tests`)

- Schema `data_integration_tests/schema/native.graphql`, plus a `native/` folder for `nativeFile` cases.
- `NativeQueriesTest.java`, one test per behaviour:
  - each command (`find`, `aggregate`, `distinct`, `count`);
  - inline and file forms;
  - a null argument removing a `find` filter key, and one inside a pipeline `$match`;
  - a `DateTime` argument;
  - an ObjectId argument through an `ObjectId` scalar;
  - an enum argument and an enum `distinct`;
  - a COLUMNS result type;
  - a projected result type;
  - resolvers running on a native `find`;
  - "more than one result";
  - `$lookup` reading another collection.
- Never run the full Dart suite: `fvm dart test test/data_layer/native_ir_test.dart > <log> 2>&1` and grep for failures.

## Open points (ask the user before deciding)

- **`ID` arguments.** A plain `ID` argument is encoded as a string, so `{"_id": {"$gl": "id"}}` with `id: ID!` won't match an ObjectId `_id`. Built filters avoid this because they take the codec from the entity's `@glId` field, but a native argument has no field to take it from. Options:
  - the argument type decides (the user declares an `ObjectId` scalar), which is explicit but easy to get wrong;
  - an `ID` argument is encoded like the target entity's `@glId`.

  Don't pick one without asking.
- `nativeFile` and watch mode: whether `glink --watch` should regenerate when the file changes.
- Writes (`update`, `delete`, `findAndModify`) are in `data-layer-native-writes.md`; `$merge` comes later; Spring Data MongoDB does not allow updates in its native queries.
- The other six languages: decide after Java works.

## Built (2026-12-06)

- **IR**: `gl_grammar_native_extension.dart` (`GLNativeOperation`, checks 1-12; `GLOperationKind.native`); native fields skip the
  built-operation path. A field's `@glData(native:)` takes the `entity:` of its block. Native result types that are not entities
  are stored types (`embeddedTypes`, `dataTypeNames`) and may use `@glId`.
- **ID arguments** (decided with the user): an `ID` argument is encoded like the target entity's `@glId`.
- **Runtime**: `GLDbBinder` walks lists (a slot bound to null leaves the list, an emptied element or list is removed);
  `GLMongoAdapter` has a `native` branch for `find`, `aggregate`, `distinct`, `count`.
- **Serializer**: arguments are encoded with their store tag; results decoded with `fromStore` (single result throws
  "more than one result"), enums for `distinct`, a number for `count`; `javaLiteral` renders lists.
- **Tests**: `test/data_layer/native_ir_test.dart` (19), `schema/native.graphql` + `native/revenue_by_customer.json`,
  `NativeQueriesTest` (9, against MongoDB).
- Deviations: `$regex` is an operator, not an Extended JSON tag, so only `$numberLong`, `$numberInt`, `$numberDouble`,
  `$binary`, `$regularExpression`, `$timestamp`, `$minKey`, `$maxKey`, `$code`, `$uuid` are rejected. The projection check
  runs against the declared return type, not the type a client operation selects.
- Not done: binder cases in `binder_cases.json` for lists (covered by `NativeQueriesTest`), `$lookup` and COLUMNS-result
  tests, resolvers on a native `find` (code path shared with built finds, not tested), watch mode for `nativeFile`.
