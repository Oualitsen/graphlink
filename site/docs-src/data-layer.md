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
`mongodbConfig.includeNulls` decides whether `toStore` writes nulls: see [Nulls in stored documents](#nulls-in-stored-documents).

`glink -h mongo` prints this configuration and the rules of the schema, and `glink -aih mongo` prints them for AI agents.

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
- `toStore` leaves out a `null` field, so the document does not have it. See [Nulls in stored documents](#nulls-in-stored-documents).

### Nulls in stored documents

`mongodbConfig.includeNulls` is the [`includeNulls`](configuration.md#top-level-options) of `toStore` only:

```json title="glink.json"
{
  "schemaPaths": ["schema/*.graphql"],
  "includeNulls": false,
  "mongodbConfig": {
    "includeNulls": true,
    "java": { "packageName": "com.example.db" }
  }
}
```

Here `toStore` writes `"zip": null` and `toJson` leaves `zip` out.

- Without it, `toStore` follows the top-level `includeNulls`. `false` here wins over a top-level `true`.
- [`@glIncludeNulls`](directives.md#glincludenulls) on a field, input or type wins over both settings, for `toJson` and `toStore` alike.
- `@oneOf` inputs always leave nulls out. Filters and patches are not affected.
- In MongoDB, `{zip: null}` matches a missing field and a `null` one. `$exists`, validators and sparse unique indexes tell them apart.
- **Java:** the constructor of an input replaces a `null` field that has a schema default by that default, before `toStore` runs. This follows the top-level `includeNulls` (or the directive), not `mongodbConfig.includeNulls`: with `false` at the top and `true` here, the default is stored, not `null`.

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
- When the list is optional (`lines: [Line!]`), a document with no list (missing or null) is **not matched** by an element
  edit: MongoDB would stop half-way on it, so `glink` adds `lines: {$type: "array"}` to the filter of the document. Its
  other changes in the same patch are skipped too, and `matched` does not count it. For an optional list inside an
  element, the element without it is skipped the same way.
- An upsert (`save...`) refuses an element edit before sending it (`saveCarts: an element edit cannot be inserted; use an
  update for 'lines'`): when no document matches, MongoDB would insert one and stop on the missing list. Use an update.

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

## Rules the client enforces

Each of these fails in the generated code, before the database is called.

- **Paging is stable.** A sort ends with the id of the document (the group keys of an aggregation), and `skip` or
  `limit` without a sort sort by it, so equal values never make pages overlap or skip rows. A read with neither is unsorted.
- **`limit` and `skip`.** A negative value throws; `limit(0)` returns an empty list without calling the database.
- **Filters.** `isNull: true` matches a missing field and an explicit `null`, `isNull: false` a present value.
  `regexOptions` without `regex` throws, and so does an empty `timezone`.
- **Dates and ids.** A `DateTime` is RFC 3339 with an offset (`Z` or `+02:00`) and at most milliseconds; a text with no
  offset, with microseconds, or that is no date throws, instead of being stored in the machine's time zone or cut.
  An id of type `ObjectId` is 24 hexadecimal digits. The date must exist in the calendar: `2026-02-30T10:00:00Z`,
  month 13, hour 24 or minute 60 throw, in every language the same way. A birthday (a date with no time) is `YYYY-MM-DD`
  and exists in the calendar too. A decimal is digits with an optional sign, fraction and exponent (`1.5`, `-2e3`); `abc`
  throws.
- **Numbers.** `NaN` and the infinities are refused in a `Float`, and a fraction in an `Int` (TypeScript included),
  on writes, filters and patches; a stored one fails the read naming the field. In TypeScript a `Long` is written as a
  64-bit integer and must be a safe integer (below 2^53). A JavaScript `number` is exact only up to 2^53, so TypeScript
  refuses a stored `Long` beyond that, written by another language (`DECODE`, the field named), rather than round it, and
  refuses to write one (`INVALID_ARGUMENT`). In every language an `Int` beyond 32 bits, a `Long` beyond 64 bits and a
  `NaN` fail the read. A decimal holds 34 significant digits and an exponent from -6176 to 6111 (Decimal128); a longer
  one is refused (`INVALID_ARGUMENT`) before the driver sees it. A decimal stored as a double reads as its shortest text.
  A date is RFC 3339 in upper case (`T`, `Z`) with milliseconds at most, and in UTC (offset applied) between
  `0001-01-01T00:00:00Z` and `9999-12-31T23:59:59.999Z`; a `Birthday` stored at another time than 00:00:00Z fails the read.
- **Upserts.** An upsert that could insert a document without a required field throws (`saveUser: an inserted document would
  miss status, tags`). The patch must write the field (`set`, `setOnInsert`, `push`, ...), or the filter must say it equals a value.
- **Batch inserts.** `createX([...])` inserts in order and cannot be undone without a transaction. When one document fails, the
  error (`GLDbException` with `written`, `getWritten()` in Java, `GLDbError.Written` in Go) holds the ids already written.
- **Errors.** Every refusal and failure of the data layer is one type, `GLDbException` (`GLDbError` in Go), with a kind:
  `INVALID_ARGUMENT` (refused before the database: empty filter, a bad value, in `toStore` too; an `Int` beyond 32 bits and a `Long` beyond 64 bits), `DECODE` (a stored
  document or value cannot be read, in `fromStore` too), `DUPLICATE_KEY` (a unique key refused the write) and `DATABASE`
  (any other driver error). The driver's own error is the cause, so you can handle a duplicate without importing the
  driver: `e.kind == DUPLICATE_KEY` (`e.getKind()` in Java, `e.kind` in Dart as `GLDbErrorKind.duplicateKey`, `errors.As`
  and `Kind` in Go). The type keeps its old parent (`IllegalArgumentException` in Java and Kotlin, `ValueError` in Python,
  `Error` in TypeScript, `FormatException` in Dart), so existing `catch` blocks still work. A query that returns one document
  and matches more than one is `DECODE`: the stored data does not fit the declared result. Swift's store throws
  `GLDbException` with the same kinds (`GraphLinkDecodeError` is its alias for a decode error), and `toStore` throws.
  Any other failure of an adapter is `DATABASE`, and a command it cannot convert (a malformed tag) is `INVALID_ARGUMENT`.
- **Stored values.** A field stored with the wrong type fails with the entity and field (`User.name is a Integer in the stored
  document ...`). A whole number stored as a double (`2.0`) reads as an integer; one with a fraction does not. Every
  read error names the entity and the field, a date stored as text and an `Int` beyond 32 bits included. A decimal
  stored as a double (`price: 1.5`) reads as its shortest text (`1.5`, a whole `2.0` reads `2`), and one stored as an
  integer reads as its digits. A number is read by its value, plain or tagged with any of `$glInt`, `$glLong`
  and `$glDouble` (`{"$glLong": "42"}` reads as 42 in an `Int` field): the declared GraphQL type decides what is
  accepted, so an `Int` is 32 bits in every language. Writes always use the declared type.
- **Value tags.** A value JSON lacks travels as a one-key object in GraphLink's own form: `{"$glInt": "5"}`,
  `{"$glLong": "5"}`, `{"$glDouble": "1.5"}`, `{"$glDecimal": "12.5"}`, `{"$glOid": "<24 hex digits>"}` and
  `{"$glDate": "<RFC 3339>"}`. They are the same in every language, in `toStore`, `fromStore`, commands and results. They are
  not MongoDB's Extended JSON: the adapter of a database turns them into driver values and back, so a custom `GLDbAdapter`
  maps these six names, and a native command written with MongoDB's names (`$numberLong`, `$oid`, ...) is refused.
- **Resolvers.** A client with `@glResolved` fields refuses to be built with a missing resolver (`GraphLinkDataClient:
  userResolvers is missing`): `null` in Java, Kotlin, TypeScript, Python and Dart, and a nil or typed nil in Go, which panics.

## Aggregations

A result type declares one row of the result: each field is a group key (`@glGroupBy`) or a computed value
(`@glAggregate`). A `Query` field returning it is an aggregation. With at least one key it returns `[R!]!`, one row per
group; with none it returns `R!`, one row for everything.

```graphql
type CustomerRevenue {
  customerId: String  @glGroupBy(field: "customerId")
  orders: Long!       @glAggregate(fn: COUNT)
  total: Float!       @glAggregate(fn: SUM, field: "total")
  average: Float      @glAggregate(fn: AVG, field: "total")
}
type MonthlyRevenue {
  month: DateTime!    @glGroupBy(field: "createdAt", trunc: MONTH)
  total: Float!       @glAggregate(fn: SUM, field: "total")
}
input CustomerRevenueFilter @glFilter(entity: "CustomerRevenue") { orders: Long total: Float }

extend type Query @glData(entity: "Order") {
  revenueByCustomer(filter: OrderFilter, having: CustomerRevenueFilter): [CustomerRevenue!]!
  revenueByMonth(filter: OrderFilter): [MonthlyRevenue!]!
}
```

```dart
final top = await db.queries.revenueByCustomer(
    filter: OrderFilter(status: OrderStatus.paid),
    having: CustomerRevenueFilter(ordersFilter: GlLongFilter(gt: 5)),
    options: GLRevenueByCustomerOptions().sort(GlCustomerRevenueSortField.total, GlSortDirection.desc).limit(10));
final months = await db.queries.revenueByMonth(options: GLRevenueByMonthOptions().timezone('Europe/Paris'));
```

- `field:` is a path on the entity (`"address.city"`). Several keys group by their combination; a missing and a null value
  form one `null` group.
- Functions: `COUNT` (rows, or the values of a field), `COUNT_DISTINCT`, `SUM`, `AVG`, `MIN`, `MAX`, `STD_DEV_POP`,
  `STD_DEV_SAMP`, `COLLECT`, `COLLECT_DISTINCT`. `AVG`, `MIN`, `MAX` and `STD_DEV_*` are null when no value is left, so
  their field must be nullable. `COLLECT` has no promised order.
- `trunc:` (`YEAR`, `QUARTER`, `MONTH`, `WEEK`, `DAY`, `HOUR`, `MINUTE`) keeps the bucket start, written back in the
  field's stored form; `part:` (`YEAR`, `ISO_WEEK_YEAR`, `QUARTER`, `MONTH`, `ISO_WEEK`, `DAY_OF_MONTH`, `DAY_OF_WEEK`,
  `DAY_OF_YEAR`, `HOUR`) gives one component as `Int`. Weeks are ISO (Monday first). The dates are cut in UTC unless the
  options say `timezone('Europe/Paris')`. `trunc:` needs MongoDB 5.0.
- Dates: `DateTime`, `Date`, or a scalar stored as a number declares its unit in `typeMappings`:
  `"db": { "store": "long", "epoch": "millis" }` (or `"seconds"`). Such a scalar is written as a 64-bit integer in every
  language (`"int"` as 32 bits, `"double"` as a double), and a value another program stored as an int32 or a double is
  cut too.
- A scalar stored as a number (`"store"`: `int`, `long`, `double` or `decimal`, or no `db` and `"jsonType": "Int"` /
  `"Double"`) works like `Int`, `Long`, `Float` and `BigDecimal` everywhere: range filters, sort, `min` / `max`, `inc` /
  `mul`, `SUM`, `AVG`, `STD_DEV_*`. A `SUM` field is typed as the scalar or as the built-in of its kind (`Long`, `Float`,
  `BigDecimal`); `AVG` and `STD_DEV_*` stay `Float` (`BigDecimal` for a decimal). A time scalar (`epoch`) keeps its date cuts
  and takes no `SUM`. `"ordered"` is only for a scalar that is neither a number nor a date (a `string` store that sorts);
  `"ordered": false` on a number or date store is refused.
- A filter of the result type (`@glFilter(entity: "CustomerRevenue")`) runs after the grouping, like `HAVING`.
- Grouped results take `sort`, `skip` and `limit` options. Nothing matching gives an empty list, or for a result with no
  key one row: counts and sums `0`, collections empty, the others `null`.
- The whole result type is always returned; selecting part of it is an error. Aggregations are generated for Dart, TypeScript, Python, Go, Java and Kotlin so far.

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
A `null` written in the command itself is kept and keeps its MongoDB meaning: in a filter `{"f": null}` is "null or
missing", `{"f": {"$ne": null}}` "has a value", `{"f": {"$exists": false}}` "missing only" and `{"f": {"$type": "null"}}`
"explicitly null only"; in an update `{"$set": {"f": null}}` stores `null`.

An argument is always a value, never a field path: `"$status"` or `"$$ROOT"` passed as an argument is stored as that
text, in any aggregation stage (`$set`, `$group`, `$facet`, `$lookup`, `$sortByCount`, ...), in a pipeline update or under
`$expr`, where MongoDB would read it as a path. Keys that MongoDB reads as plain values (`$bucket` boundaries, `$sort`,
`$unset`, `$limit`, ...) keep the argument as it is. An argument in a stage `glink` does not know (`$geoNear`, ...) is
refused: write the value in the command. To compute something from a field, write the field path in the command itself.

An argument never reaches a place where MongoDB runs code (`$where`, `$function.body`, `$accumulator.init`, `.accumulate`,
`.merge`, `.finalize`) or reads a name: `distinct.key`, `$lookup` and `$graphLookup` (`from`, the field names, `as`),
`$unionWith`, `$unwind`, `$count` and `$unset`. `glink` refuses these: write them in the command. `$function.args`,
`$sort` directions, `$limit` and `let` stay arguments.

A dotted argument (`{"$gl": "item.sku"}`) is checked step by step: each step before the last is a field of an input
that is not a list. It reads the field under its stored name.

A native write must leave documents every read can decode: `glink` refuses `$unset`, `$rename` (the source) and a
`null` on a required stored field (the `$unset` stage and `$set: null` of a pipeline update too), a literal of the wrong
JSON type, and an argument whose type does not fit the stored field (`ID` and `String` are the same family; an input
written to an embedded field needs the embedded type's required fields). A null below the top level is refused too: a
`[String]` argument does not fit `[String!]`, and an input field `sku: String` does not fit a required `Item.sku`. A key
that names no stored field stays allowed.

A number written in a native command is stored as the BSON type of its field in every language: `glink` rewrites a literal on
a field stored as a 32-bit integer (an `Int`, or a scalar whose `db.store` is `int`) to `{"$glInt": "5"}`, on a 64-bit
one (a `Long`, a scalar stored as `long`, or a scalar with `"jsonType": "Int"` and no `db`) to `{"$glLong": "5"}`, and on
a double (a `Float`, or a scalar stored as `double`) to `{"$glDouble": "5"}`, in `$set`, `$setOnInsert`, `$min`, `$max`,
`$inc`, `$mul`, `$push`, `$addToSet`, `$pullAll`, in an embedded document and in the literals of a pipeline update. A literal
beyond 32 bits on a 32-bit field is refused. A decimal field (a `BigDecimal`, or a scalar stored as `decimal`) needs
`{"$glDecimal": "12.5"}`, an object id scalar needs `{"$glOid": "..."}`, and a bare number or string is refused there.
Write the tag yourself when you prefer; both are the same. An expression, a filter and a key that names no stored field are
left as written. In TypeScript an integer literal beyond 2^53 is rounded; write it as `{"$glLong": "..."}`.
The bare equalities of an upsert filter are tagged the same way, because an upsert copies them into the inserted document.

An argument is stored by the type of the field it is written to: an `Int` argument written to a `Long` field is a 64-bit
integer. An argument written to fields of two number types (`{"$set": {"hits": n, "age": n}}`) is refused: use one argument per
field type. An input (or a dotted argument) whose number member has another type than the field is refused too: declare it
with the type of the field.

A write through a dotted path must leave a document every read can decode, so `glink` refuses:

- a path with an index step (`items.3`, `items.2.sku`): it pads the list with `null`, or makes an object of a missing list. Use
  `$[e]` with `arrayFilters`, or `$`; they reach only existing elements.
- a path through a nullable embedded object (`stats.hits` when `stats: Stats` is nullable) when the same update does not
  write every required field of `Stats` under it: the object would be created without them. Write `stats.hits` and
  `stats.label` together, or write the whole object. A required embedded field is always there, so it is not refused.

Inside a native command, every tag is checked when `glink` runs: `$glDate` is RFC 3339 in upper case with an offset, milliseconds at most and a real calendar date from 0001 to 9999 in UTC (or a `$glLong` of
milliseconds in that range, which `glink` writes as that date text), `$glOid` is 24 hexadecimal digits, `$glDecimal` a decimal number of at most 34 digits, `$glInt` a whole number in 32 bits,
`$glLong` in 64 bits and `$glDouble` a finite number. An argument is checked when the call runs.

A pipeline update cannot use `$project` (it removes the fields it leaves out), and `$unset` of a list element (`items.0`)
is refused when the elements are non-null, because MongoDB leaves `null` there: use `$pull`. A literal must be a value of
the enum and, for a date, `{"$glDate": ...}`. The update operators `glink` knows are `$set`, `$setOnInsert`, `$min`, `$max`,
`$inc`, `$mul`, `$push`, `$addToSet`, `$pull`, `$pullAll`, `$pop`, `$unset`, `$rename` (the destination has the source's
type) and `$currentDate` (a `DateTime` or `Date` field); any other operator is refused.

Inside a list of an expression (`$concat`, `$subtract`, `$cond`, ...), a null argument would remove its element and move
the values after it, so an argument there must be non-null (`String!`); `glink` refuses a nullable one. A filter list
(`$in`) still drops a null value.

A native upsert (`"upsert": true`) is checked like a declared one: every required field must be written by the update with
a non-null value (a whole input counts its non-null fields), or be an equality of the query (a top-level `$and` included). A pipeline update can only be read through `$set` and `$addFields`.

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
