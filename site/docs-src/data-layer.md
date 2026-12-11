---
title: "Data Layer: a Generated MongoDB Client"
description: "Declare entities, filters and operations in GraphQL and generate a typed MongoDB client for Java, Kotlin, TypeScript, Python, Go and Dart."
---

# Data Layer (MongoDB)

!!! warning "Alpha"
    The data layer is not in a released binary yet, and its schema directives and generated names can still change.

Declare your entities, filters and operations in `.graphql`, and GraphLink generates a typed client of your MongoDB
database. A generated method builds a command, hands it to an adapter and decodes the result. There is no ORM, no
migration and no framework.

Clients are generated for **Java, Kotlin, TypeScript, Python, Go and Dart**. Swift gets the entity classes with
`toStore` / `fromStore`, without a client.

## Configuration

Give the data layer its own config file, with a `mongodbConfig` section and one language key:

```json title="glink.json"
{
  "schemaPaths": ["schema/*.graphql"],
  "typeMappings": { "DateTime": "String" },
  "outputDir": "src/main/java/com/example/db",
  "mongodbConfig": {
    "java": { "packageName": "com.example.db" }
  }
}
```

Map your custom scalars in `typeMappings`, as for an [API client](configuration.md).

A MongoDB adapter is generated with the client. It needs the driver of your language:

| Language | Driver |
|---|---|
| Java | `org.mongodb:mongodb-driver-sync` |
| Kotlin | `org.mongodb:mongodb-driver-kotlin-coroutine` |
| TypeScript | `mongodb` |
| Python | `pymongo` (and `pydantic` for the models) |
| Go | `go.mongodb.org/mongo-driver/v2` |
| Dart | `mongo_dart` (MongoDB has no official Dart driver) |

Set `"generateAdapters": false` in `mongodbConfig` to write your own `GLDbAdapter`.

## Entities

```graphql
scalar DateTime
enum OrderStatus { NEW PAID CANCELLED }

type Order @glEntity(name: "orders") {
  id: ID! @glId                          # stored as _id
  userId: ID!
  total: Float! @glField(name: "amount") # stored name
  status: OrderStatus!
  address: Address                       # an embedded document
  createdAt: DateTime!
}

type Address { city: String! zip: String }
```

- `@glEntity(name:)` names the collection. Exactly one field is the `@glId`.
- A type that isn't an entity is stored inside its parent. `@glField(storage: COLUMNS)` flattens it into fields of the
  parent (`address_city`, `address_zip`).
- Entities and their operations are never part of your API: they aren't served and don't appear in API clients.
- Entities, embedded types and the inputs of operations get `toStore` / `fromStore` only, no `toJson` / `fromJson`. `@glJson(toJson: true, fromJson: true)` on a type asks for them, for an entity an API operation also returns. See [`@glJson`](directives.md#gljson).

## Filters and patches

A filter lists the fields you can filter on; a patch lists the fields you can change.

```graphql
input OrderFilter @glFilter(entity: "Order") { userId: ID status: OrderStatus total: Float }
input OrderPatch @glPatch(entity: "Order") { status: OrderStatus total: Float }
```

Each filter field has an equality member (`total`) and an operator member (`totalFilter`: `gt`, `lt`, `in`, ...), plus
`and`, `or` and `not`. A null member drops its condition. In a patch, a null member leaves the field untouched, and
`xUpdate` members hold the other operators (`inc`, `unset`, `push`, ...). TypeScript and Python merge the two members:
`total: 10` or `total: { gt: 10 }`.

### Changing elements of a list

For a list of embedded objects, the list's update member can also change the elements that match, in place. The element
type needs exactly one `@glFilter` and exactly one `@glPatch`:

```graphql
type Line { sku: String! qty: Int! }
type Cart @glEntity { id: ID! @glId lines: [Line!]! }

input LineInput { sku: String! qty: Int! }
input LineFilter @glFilter(entity: "Line") { sku: String qty: Int }
input LinePatch @glPatch(entity: "Line") { qty: Int }
input CartFilter @glFilter(entity: "Cart") { id: ID }
input CartPatch @glPatch(entity: "Cart") { lines: [LineInput!] }

extend type Mutation @glData(entity: "Cart") {
  updateCarts(filter: CartFilter!, patch: CartPatch!): GLUpdateResult!
}
```

```java
db.mutations.updateCarts(new CartFilter().id(cartId),
        new CartPatch().linesUpdate(new GlLineInputListRequiredUpdate().update(
                new GlLineEdit(new LineFilter().sku("A1"), new LinePatch().qty(3)))));
```

- `update` changes **every** matching element; `updateAll` takes a patch and changes every element of the list.
- An element filter that is empty or matches everything throws, and so does an element patch that changes nothing.
- One operator per list and patch: `update` with `push` or `pull` on the same list throws.
- The element patch works like any patch (`inc`, `unset`, ...), except `setOnInsert`. Lists inside the element can be
  edited the same way.
- The filter of the document is unchanged: add `lines` to it to match only documents that have such an element.

## Operations

Fields of `Query` and `Mutation` marked with `@glData` become methods of the data client.

```graphql
input OrderInput { userId: ID! total: Float! status: OrderStatus! createdAt: DateTime! }

extend type Query @glData(entity: "Order") {
  findOrders(filter: OrderFilter): [Order!]!   # every match; takes sort, limit and skip
  findOrder(filter: OrderFilter!): Order       # at most one
  countOrders(filter: OrderFilter): Long!
}

extend type Mutation @glData(entity: "Order") {
  createOrder(order: OrderInput!): ID!
  updateOrders(filter: OrderFilter!, patch: OrderPatch!): GLUpdateResult!
  deleteOrders(filter: OrderFilter!): GLDeleteResult!
  takeOrder(filter: OrderFilter!, patch: OrderPatch!): Order   # findOneAndUpdate
}
```

The return type says what the operation does. Returning `GLUpsertResult` instead of `GLUpdateResult` makes an upsert,
which must be able to set every required field of the entity through its patch or filter. An update or delete whose filter ends up empty throws before reaching the
database, unless the field has `@glAllowEmptyFilter`.

A named GraphQL operation selects fewer fields and gets its own method, projection and result class:

```graphql
query orderTotals($filter: OrderFilter) { findOrders(filter: $filter) { id total } }
```

In Java:

```java
GraphLinkDataClient db = new GraphLinkDataClient(new GLMongoAdapter(database));

String id = db.mutations.createOrder(OrderInput.builder()
        .userId(userId).total(25.0).status(OrderStatus.NEW).createdAt(Instant.now().toString()).build());

List<Order> paid = db.queries.findOrders(new OrderFilter().status(OrderStatus.PAID));
```

## Resolved fields

A `@glResolved` field is not stored. GraphLink fills it when an operation selects it, with one query per field and
level, however many documents there are.

```graphql
type User @glEntity(name: "users") {
  id: ID! @glId
  name: String!
  orders: [Order!] @glResolved(by: ["userId"], byType: "Order")   # Order.userId = User.id
}

extend type Order {
  user: User @glResolved(by: ["userId"])                          # User.id = Order.userId
}

extend type Query @glData(entity: "User") {
  findUsers: [User!]!
}
```

When the field's type is an entity, GraphLink writes the resolver. Add `infer: false`, or use a type that isn't an
entity, to write it yourself: the client then takes your implementation of the generated `UserResolvers` interface. A
resolver fills one level and reads with `context.rows`, which resolves nothing.

## Native queries and writes

When the declared operations can't express something, write the MongoDB command in the schema. GraphLink checks it at
generation time and fills each `{"$gl": "argument"}` slot with an argument. A slot bound to null removes its key.

```graphql
type CustomerRevenue {
  customerId: ID! @glField(name: "_id")
  total: Float!
}

extend type Query @glData(entity: "Order") {
  revenueByCustomer(since: DateTime!): [CustomerRevenue!]! @glData(native: """
    { "aggregate": "orders", "pipeline": [
        { "$match": { "createdAt": { "$gte": {"$gl": "since"} } } },
        { "$group": { "_id": "$userId", "total": { "$sum": "$amount" } } },
        { "$sort": { "total": -1 } } ] }
  """)
}
```

Commands are written with **stored** names (`amount`, `_id`). Long ones can live in a file:
`@glData(nativeFile: "native/revenue.json")`.

| On | Commands | Returns |
|---|---|---|
| `Query` | `find`, `aggregate` | objects, or a list of them |
| `Query` | `distinct` | a list of scalars or enums |
| `Query` | `count` | `Int` or `Long` |
| `Mutation` | `update` | `GLUpdateResult`, or `GLUpsertResult` with `"upsert": true` |
| `Mutation` | `delete` | `GLDeleteResult` |
| `Mutation` | `findAndModify` | a nullable object |

### Writes

A write may take an `input` argument, to write an object. Its fields are stored under their own names, or under
`@glField(name:)`.

```graphql
input ItemInput { sku: String! @glField(name: "s")  qty: Int! }

extend type Mutation @glData(entity: "Order") {
  addItem(id: ID!, item: ItemInput!): GLUpdateResult! @glData(native: """
    { "update": "orders", "updates": [ {
        "q": { "_id": {"$gl": "id"} },
        "u": { "$push": { "items": {"$gl": "item"} } } } ] }
  """)

  claimNext: Order @glData(native: """
    { "findAndModify": "orders", "query": { "status": "NEW" }, "sort": { "createdAt": 1 },
      "update": { "$set": { "status": "PAID" } }, "new": true }
  """)
}
```

- `updates` and `deletes` hold exactly one statement. `multi`, `upsert`, `limit`, `remove` and `new` are written as
  values, never as slots, and keep MongoDB's defaults.
- A write can't replace a whole document.
- A filter or an update left empty by null arguments throws before reaching the database. `@glAllowEmptyFilter` allows
  an empty filter.
- `insert`, `$out` and `$merge` are not supported: use a declared insert.

With `"generateAdapters": false`, your adapter must handle the native commands too.
