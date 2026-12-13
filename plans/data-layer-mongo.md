# Data layer: MongoDB

Status: all questions resolved (several marked "review later"). Written 2026-12-02, updated 2026-12-03
(`toStore` / `fromStore` replace the runtime translation). Vision: `data-layer-vision.md`.
Replaces the earlier phase 0 draft (Spring-bound codecs and entity classes), now deleted.

## Goal

GraphLink becomes the generated client of the database, the way it is the generated client of the API. The developer
declares entities, filters and operations in `.graphql`; GraphLink validates them and generates typed functions. A generated
function builds a command and hands it to an adapter; the result is decoded by the generated `fromStore`.

```
schema + declared operations ──glink──▶ typed functions ──toStore──▶ command ──▶ adapter ──▶ MongoDB
                                               ▲                                       │
                                               └──────────── fromStore ◀──── map ◀─────┘
```

No migrations, no DDL, no ORM semantics (vision, principles 1, 4).

## Principles

1. **Declare, don't generate a CRUD surface.** Only declared operations exist. GraphLink refuses to generate when a
   declaration doesn't match the entity.
2. **Every language.** The IR decides everything and produces a language-neutral plan. Serializers only render it.
   Java first (the hardest: no default arguments, verbose maps, Java 8), then the others.
3. **Adapter, not driver.** Generated code depends on a generated adapter interface, as clients depend on their transport
   adapter. A reference adapter uses the official driver where one exists; without one, the user implements the interface.
   No framework (no Spring).
4. **Generated `toStore` / `fromStore`.** Database classes serialize themselves to and from the store's shape (stored
   names, store types), decided in the IR. No runtime renaming or normalizing pass, no reflection. Conversion happens in the
   application, never in the query.
5. **Equality is the common case.** Every filter field has a plain equality member; operators are the advanced 10%.
6. **Few built-in directives.** Only where nothing else can express the intent.

## Entities

```graphql
type User @glEntity(name: "users") {     # name: collection; defaults to the type name
  id: ID! @glId                           # stored as _id
  name: String
  age: Float
  status: UserStatus!
  tags: [String!]!
  address: Address                        # a non-entity object type: an embedded document
  createdAt: DateTime!
}
type Address { city: String! zip: String }
```

- Entity types and every operation touching them are never served, never in the emitted schema, never in API clients.
- Exactly one `@glId` per entity, on a non-null field.
- A field whose type is an entity must be `@glResolved`; otherwise it is an error (the guard against ORM-style
  relations). A stored copy of another document is its own embedded type, a snapshot (decided 2026-12-06, see
  `data-layer-storage-layout.md`).
- Fields with arguments are an error on entities and on embedded types.
- Every field type must have a codec (see Values).
- `@glField(name: "user_name")` on an entity or embedded field sets its stored name (existing databases). `toStore` /
  `fromStore`, filters, patches and sort use it; code keeps the GraphQL name. Allowed only on entity and embedded types; two
  fields with the same stored name are an error. The directive takes more arguments later.

### Storage layout (decided 2026-12-06; `COLUMNS` built for MongoDB in #617)

Implementation steps and review notes: `data-layer-storage-layout.md`.

`@glField(storage: GLStorage)` says how a stored field is laid out. No new directive.

```graphql
type Patient @glEntity(name: "patients") {
  id: ID! @glId
  room: RoomSnapshot                                 # copy of a Room document: its own embedded type
  doctor: Doctor @glResolved(by: ["doctorId"])       # fetched, not stored
  doctorId: ID!
  address: Address @glField(storage: COLUMNS)        # flattened: address_city, address_zip
}
```

- `GLStorage { DOCUMENT COLUMNS JSON JSONB XML }`, values added as stores arrive. Which values a store accepts is a
  dialect capability checked in the IR: MongoDB `DOCUMENT`, `COLUMNS` (and maybe `JSON`, a JSON string field);
  Postgres `JSON`, `JSONB`, `XML`, `COLUMNS`.
- `storage` applies to embedded types, which default to the store's natural layout (MongoDB `DOCUMENT`). It does not
  make an entity-typed field storable: copies are snapshot types (stable when the entity changes, partial when needed).
- `COLUMNS` flattens the embedded object into fields of the parent. Consequences:
  - `toStore` / `fromStore` stop being owned by the embedded type alone: the IR computes the store path of every leaf of
    an entity (schema path → store path) and the serializers render the parent's methods from that layout.
  - Filters, patches, sort and projections use the leaf store paths (`address_city` instead of `address.city`).
    Selecting `address` projects all its columns.
  - Merge writes leaf columns. It has the same partial-object risk as a sub-document: writing only `address_zip` into
    a document with no address leaves an object without its required `address_city`. Replace writes every column and unsets the optional ones not given; unset removes every column.
  - **Proposed, not decided:** default prefix `<stored field name>_` with `@glField(prefix:)` to override; an optional
    `COLUMNS` object is null when all its columns are missing, and needs at least one required field to tell "null" from
    "all fields null" (else an error); `COLUMNS` on a list is an error; nested `COLUMNS` chain their prefixes.

## Serialization: `toStore` / `fromStore`

`toJson` / `fromJson` keep their meaning (GraphQL names, API wire format) and don't change for any existing schema.
Database classes get a second pair:

| Class | Methods |
|---|---|
| API types and inputs | `toJson` / `fromJson` |
| Entities, embedded types, projected results of database operations | `toStore` / `fromStore` |
| Filters, patches, options | `toStore` |
| Document inputs (insert) | `toStore`, with the stored names of the entity they map to |
| An input also used by an API operation | both pairs |

```java
user.toStore();   // { "_id": {"$oid": "65f1..."}, "user_name": "bob" }
```

- The IR decides, per field, the store key (`_id` for `@glId`, else `@glField(name:)`, else the GraphQL name) and the codec
  (see Values). Serializers only render them.
- `toStore` / `fromStore` are the same method names for every store; their content belongs to the store of the entity. An
  embedded type shared by entities of two stores with different stored names is rejected when a second store arrives.
- Enums keep their GraphQL value in both pairs.

### Decoding is strict (built, all seven languages)

`fromStore` fails on a missing or null non-null field, a null element of a non-null list, a value of the wrong type, and a
typed value that doesn't carry exactly its tag. Unknown document fields are ignored. Where `fromJson` is more lenient,
`fromStore` is stricter: Java list elements, Python numbers and booleans, TypeScript `Long` fractions.

Enums of the store types have their own `toStore` / `fromStore`, which accept only the values the schema declares:
`fromStore` rejects anything else, `unknownValue__` included, and `toStore` throws on the fallback. `fromJson` / `toJson`
keep their tolerant behaviour. In Swift every `toStore` therefore throws.

`BigDecimal` travels as a string and MongoDB rewrites it (`-0.000000000000000001` comes back as `-1E-18`): compare
decimals by value, not text.

## Config and output

A new top-level section next to `clientConfig` and `serverConfig`, one language key, saved as usual (`outputDir`, package):

```json
{ "schemaPaths": ["schema/*.graphql"], "outputDir": "src/main/java",
  "mongodbConfig": { "java": { "packageName": "com.example.db" } } }
```

The generator collects the `@glEntity` types and the `Query` / `Mutation` fields marked `@glData`. Those fields form the
DB client; every other root field stays API. Output layout is revisited after real use.

## Filters

### Declaration

```graphql
input UserFilter @glFilter(entity: "User") {
  id: ID
  name: String
  age: Float
  status: UserStatus
  tags: String              # element type: "contains"
  address: AddressFilter
}
input AddressFilter @glFilter(entity: "Address") { city: String }
```

The input lists the filterable fields. Each one must exist on the entity with the same type (nullability may differ; a list
field is declared with its element type). Anything else is a generation error naming the field:

```
UserFilter.nonExistantFieldInUser: no such field on User
```

### Generated shape

For each declared field, two members:

| Member | Type | Meaning |
|---|---|---|
| `age` | the field type | equality (`$eq`); on a list field, contains; on an embedded field, a nested filter (dotted paths) |
| `ageFilter` | the comparison type of the field type | operators |

Plus `and: [UserFilter]`, `or: [UserFilter]`, `not: UserFilter` (`$and`, `$or`, `$nor`). Keywords are escaped by the existing
keyword handling (`in_`, `and_`, ...).

Embedded fields get no `xFilter` member (the nested filter covers it). A declared field that collides with a generated
member name (`ageFilter`) is an error.

### Comparison types

One per scalar type and per enum, shared by every entity, generated only when a filter uses it. Named `GL<Type>Filter`,
`GL<Type>ListFilter` for a list field (`GLStringFilter`, `GLStatusFilter`, `GLIntListFilter`); a declared type with one of
these names is an error. The IR names the operators neutrally; `$` names belong to the store dialect.

| Field type | Operators |
|---|---|
| `String`, `ID` | `eq ne in nin regex regexOptions exists` |
| `Int`, `Long`, `Float` | `eq ne gt gte lt lte in nin exists` |
| `Boolean` | `eq ne exists` |
| enum | `eq ne in nin exists` |
| ordered custom scalar (`DateTime`, `BigDecimal`, ...) | as numbers |
| other custom scalar | `eq ne in nin exists` |
| list field | element operators plus `all size` |

### Rules

- A null member drops its condition; a null operator drops that operator.
- A nested filter on a list of embedded documents matches **one element** with the whole filter (Mongo `$elemMatch`).
  "Some element for each" is `and: [..]`; "no element" is `not:`. Range operators on a list of scalars: not decided.
- Equality and operators on the same field are AND-ed: `age: 18` + `ageFilter: {gt: 10}` → `{age: {$eq: 18, $gt: 10}}`.
- `in: []` matches nothing (not the same as null).
- Is-null is `exists: false`.
- A non-null declared field (`id: ID!`) makes its equality member required and generates no `xFilter` member. This covers
  lookups by key without scalar arguments.

### Example (Java)

```java
new UserFilter()
    .name("bob")
    .statusFilter(new GLUserStatusFilter().in(UserStatus.ACTIVE, UserStatus.TRIAL))
    .ageFilter(new GLFloatFilter().gte(18.0).lt(30.0))
    .or(new UserFilter().tags("vip"), new UserFilter().address(new AddressFilter().city("Paris")))
```

```json
{ "name": "bob",
  "status": { "$in": ["ACTIVE", "TRIAL"] },
  "age": { "$gte": 18, "$lt": 30 },
  "$or": [ { "tags": "vip" }, { "address.city": "Paris" } ] }
```

## One member on targets with unions (built)

TypeScript and Python merge `x` + `xFilter` (and `x` + `xUpdate`) into one member: `age: 18` or `age: { gt: 10 }`; both
at once is `{ eq: 18, gt: 10 }`. The other languages keep two members. `GLUnionSupport`, set by `grammar_factory`, tells
the IR what the target can tell apart; a merged member keeps its kind and names the extra type (`parser.unionTypeOf`).

- Python merges every member.
- TypeScript merges primitives and enums, and lists in patches. A scalar mapped to an object (`Date`) and embedded objects
  in patches keep two members.
- A merged member cannot be set twice, so the "changed twice" error only remains for the others.
- Python filter, patch and update models reject unknown members (a leftover `age_filter=` would drop the condition), and
  try the filter / update type before the value (a tolerant enum accepts any dict).
- TypeScript types are gone at runtime, so filters, patches, comparison and update types throw on an unknown member
  (`GLQuery.checkMembers`); a null or undefined one is ignored.

## Operations

Database operations are marked `@glData(entity:)`, which names the entity they target (see "Target entity" and
"Entity types and API types").

IR built (`gl_grammar_operation_extension.dart`): the kind, entity, arguments, options and empty-filter guard of every
data field, for database output only. Rules settled while building:

- A data operation takes only `@glFilter`, `@glPatch` and document inputs, at most one of each; scalar arguments are
  an error. Filters and patches of a data operation target an entity, not an embedded type.
- A `@glData` field must name its entity with `@glData(entity:)` (see "Target entity").
- A single entity return is nullable, in queries too.
- An insert returns the `@glId` type (a list of it for a list). Its input fields must exist on the entity with the same
  type, resolved fields excluded; every non-null field needs a non-null input field, embedded inputs included. Only an
  `ID` `@glId` may be left out.
- `@glAllowEmptyFilter` on anything but an update or delete is an error.

### Queries

Every field of `type Query` touching an entity is a read. The return type decides the kind:

| Return | Kind | Command |
|---|---|---|
| `[User!]!` | find many | `find` |
| `User` | find one (see "More than one match") | `find`, `limit: 1` with a sort, `limit: 2` without |
| `Int` / `Long` | count | `count` |
| `Boolean` | exists | `find`, `limit: 1`, `_id` only |

Arguments: none (everything) or exactly one `@glFilter` input of the same entity. Anything else is an error.

### Mutations

Every `@glData` field of `Mutation` is a write. An insert is the default; the others are explicit.

```graphql
input UserInput { name: String age: Float status: UserStatus! tags: [String!]! createdAt: DateTime! }
input UserPatch @glPatch(entity: "User") { name: String status: UserStatus age: Float }

extend type Mutation @glData(entity: "User") {
  createUser(user: UserInput!): ID!                                   # insertOne
  createUsers(users: [UserInput!]!): [ID!]!                           # insertMany
  banUsers(filter: UserFilter!, patch: UserPatch!): GLUpdateResult!   # updateMany
  saveUser(filter: UserFilter!, patch: UserPatch!): GLUpsertResult!   # updateMany, upsert: true
  deleteUsers(filter: UserFilter!): GLDeleteResult!                   # deleteMany
}
```

- **Insert:** one document input or a list of them: a plain input shaped like the target entity (same rule as a replace
  input, see "Embedded objects: replace or merge"), no `@glMapsTo`; it writes itself with the entity's stored names. It must set every non-null entity field
  except `@glId` (generated when missing). A mutation with only a filter that doesn't return `GLDeleteResult` therefore fails
  as an incomplete insert, and the message suggests what was probably meant.
- **Update / upsert:** one filter + one patch of the same entity; the return type (`GLUpdateResult` / `GLUpsertResult`) says which.
- **Delete:** one filter; must return `GLDeleteResult`.
- Built-in result types: `GLUpdateResult { matched: Long! modified: Long! }`, `GLUpsertResult { matched: Long! modified: Long!
  upsertedId: ID }`, `GLDeleteResult { deleted: Long! }`, added through `buildExtraGql`.
- Roles come from the input types, so filter and patch can't be swapped by argument order or name.
- **Patch semantics:** see "Patches" below.
- **Empty filter guard:** an update or delete whose bound filter is empty, or shows by itself that it matches every
  document (such as `nin` with an empty list, or the negation of `in` with one), throws at runtime, unless the mutation
  carries `@glAllowEmptyFilter`. Other filters that happen to match everything are not detected. Reads are unaffected.

### Patches

Same pattern as filters: each declared field gets a `$set` shortcut and an `xUpdate` member of a shared update type.

```graphql
input UserPatch @glPatch(entity: "User") { name: String  age: Int }
# generated: name, nameUpdate: GLStringUpdate, age, ageUpdate: GLIntUpdate
```

```java
new UserPatch().name("Bob").ageUpdate(new GLIntUpdate().inc(1))
```

→ `{ "$set": { "name": "Bob" }, "$inc": { "age": 1 } }`

Declared fields exist on the entity with the same type; a list field declares the whole list (elements may not be looser
than the entity's), an embedded field a `@glPatch` input of that type (merge) or a plain input shaped like it (replace), see
"Embedded objects: replace or merge". The `@glId` field cannot be patched. An input cannot be both `@glFilter` and `@glPatch`.

Update types, one per value type, generated only when used, named `GL<Type>Update`, `GL<Type>ListUpdate`:

| Field type | Operators |
|---|---|
| number (`Int`, `Long`, `Float`, `BigDecimal`, a scalar with a numeric `db.store`) | `inc mul min max unset` |
| other ordered scalar (`DateTime`, `Date`, `db.ordered`) | `min max unset` |
| anything else | `unset` |
| list | `push pushAll addToSet pull pullAll pop unset` |

- All of them also have `setOnInsert`; using it in a mutation that is not an upsert throws at bind time.
- A non-null entity field gets `GL<Type>RequiredUpdate` / `GL<Type>ListRequiredUpdate`, the same without `unset`, which
  would leave a document that `fromStore` rejects.
- `pop` takes `GLPopFrom { FIRST LAST }`. The IR names operators and positions neutrally; `$` names and `-1` / `1`
  belong to the store dialect.
- Null leaves the field untouched (all languages, no absent/null tracking). Clearing is `xUpdate.unset()`.
- Shortcut and `xUpdate` on the same field throw at bind time (filters AND-merge; a patch would contradict itself).
- An empty patch throws.
- A non-null patch field is a required shortcut with no `xUpdate` member. Embedded fields and nested lists have none
  either.
- An embedded patch writes dotted paths (`address.city`) and leaves the other embedded fields alone.
- A declared field or type that takes a generated name is an error.
- One IR mechanism serves `@glFilter` and `@glPatch`; only the operator table and the rules above differ.
- One vs many: a `GL*Result` return updates or deletes every match (`updateMany` / `deleteMany`); a single document is
  the findAndModify form (entity return).
- **Not decided:** patching one element of a list of embedded documents. Planned 2026-12-11 in `data-layer-element-edits.md`.

#### Embedded objects: replace or merge (decided 2026-12-05, not built)

The declared type of the patch field decides, with no new directive. A `@glPatch` input merges; a plain input (no
`@glPatch`, no `@glMapsTo` needed) shaped like the embedded type replaces, the same rule as scalars (`name("x")` sets the
whole value):

```graphql
input AddressInput { city: String!  zip: String }                  # shaped like Address
input AddressPatch @glPatch(entity: "Address") { zip: String }

input MoveUser @glPatch(entity: "User") { address: AddressInput  addresses: [AddressInput!] }   # replace
input FixZip   @glPatch(entity: "User") { address: AddressPatch }                              # merge
```

```java
new MoveUser().address(new AddressInput().city("Lyon").zip("69001"))
// { $set: { address: { city: "Lyon", zip: "69001" } } }

new FixZip().address(new AddressPatch().zip("69002"))
// { $set: { "address.zip": "69002" } }
```

| | Replace (input shaped like the type) | Merge (`@glPatch` input) |
|---|---|---|
| Command | `$set` of the whole object | `$set` of dotted paths |
| Fields not given | absent from the stored object (optional ones) | kept |
| Stored keys outside the schema | dropped | kept |
| Object missing | created, complete | created with only what was written |
| Object `null` | works | MongoDB error |

- Inputs, not the embedded class: GraphQL inputs only.
- **Shaped like the type** is checked in the IR, structurally: every input field has the name of a field of the embedded
  type and the same type (an optional field may be nullable); every required field of the type is in the input as
  non-null; no other field. Nested objects follow the same rule recursively. Anything else is an error naming the field.
  So a replace is never partial.
- The input writes itself: the generated input gets its own store serialization, with the stored names (`@glField`)
  and codecs of the embedded type, decided in the IR. No conversion to the embedded class, no call to its `toStore`.
- Lists of embedded objects: `[AddressInput!]` replaces the whole list; the list update type takes `AddressInput` for
  `push` / `addToSet` / `pull`.
- Unset: an optional embedded field gets `xUpdate` with `unset` (`GLAddressUpdate`), like other optional fields.
- One patch cannot both replace and merge the same field: declare two patches.
- Null keeps its input meaning: in a replace input it writes null, in a merge input it leaves the field alone. The docs
  must say so.
- **Proposed, not decided:** merging into an optional embedded object only when the merge input declares every required
  field as non-null (an absent object would otherwise be created partial); a runtime check that an upsert covers every
  required entity field (non-null patch value, `setOnInsert` or filter equality) before calling the adapter.

### findAndModify (resolved, review later)

> **Review later:** this extends the return-type rule of "Mutations". Revisit it after real use, before other stores
> copy it.

A mutation that returns the entity itself modifies one document and returns it:

```graphql
extend type Mutation @glData(entity: "User") {
  incrementLogin(filter: UserFilter!, patch: UserPatch!): User                       # findOneAndUpdate
  popOldestJob(filter: JobFilter!): Job @glData(entity: "Job")                      # findOneAndDelete, field wins
}
```

```java
Job j = db.popOldestJob(new JobFilter().status(JobStatus.PENDING),
                        new GLPopOldestJobOptions().sort(GLJobSortField.CREATED_AT, GLSortDirection.ASC));
```

- No new directive: like queries, the return type decides (`GL*Result` → many, entity → `findOneAnd*`).
- Single-document: it gets the sort-only options class; the sort picks which document is modified.
- Projection through selection sets, as for queries.
- The return type must be nullable (null = nothing matched); a non-null entity or a list of entities is an error.
- Returns the document after the update; the before-image is deferred.
- Upsert returning the document is deferred (nothing in the signature says upsert; a non-null return meaning upsert was
  rejected as implicit).

### Options

Every list query gets a synthetic, never-declared options class, appended as the last parameter:

```java
List<User> findUsers(UserFilter filter);                              // Java: overload
List<User> findUsers(UserFilter filter, GLFindUsersOptions options);
```

Other languages default the parameter to null; Go gets `FindUsers` and `FindUsersWithOptions`.

IR built (`GLOptionsType`, `parser.optionsTypeOf(operation)`): one class per database field that takes options, named
`GL<Field>Options` and shared by every selection of the field. A declared type with that name, or a query and a mutation
that need the same one, is an error.

`GLFindUsersOptions { limit, skip, sort }`. Options never change the result type or what a write does.
Single-result queries get an options class with `sort` only (`GLFindLatestOrderOptions { sort }`), so "latest order" is
deterministic. Counts and writes get no options class.

### More than one match (resolved, review later)

> **Review later:** decided to move forward; check it against real use.

A single result type promises at most one match, and without a sort "the first one" is arbitrary (no store guarantees an
order). Same reasoning as JPA `getSingleResult` and Spring Data `findFirstBy`:

- **With a sort:** `limit: 1`; the first by that order is intended.
- **Without a sort:** `limit: 2`; a second document throws (non-unique result) instead of returning an arbitrary one.
- findAndModify keeps first match for now (its check would cost a find plus a write by `_id`).

### Sort

Two generated enums, never declared:

- `GLUserSortField { ID NAME AGE CREATED_AT ADDRESS_CITY }`, one `GL<Entity>SortField` per entity, shared by all its
  queries. It lists the id, the enum fields and the sortable scalars (the ordered ones, plus `ID` and `Boolean`; a custom
  scalar needs `db.ordered`), including those inside embedded objects (dotted path). List fields are excluded, and a
  recursive embedded object is listed once. Two fields that give the same value name (`addressCity`, `address.city`) are
  an error (built; revisit if it bites).
- `GLSortDirection { ASC DESC }`, one shared enum.

```java
new GLFindUsersOptions()
    .sort(GLUserSortField.CREATED_AT, GLSortDirection.DESC)
    .sort(GLUserSortField.NAME, GLSortDirection.ASC)
    .limit(20);
```

→ `"sort": [["createdAt", -1], ["name", 1]]` in the command; the adapter turns it into the driver's ordered sort document.

- **Order:** call order is the sort order. The options' `toStore` emits an ordered list of pairs with stored names and
  directions. The IR keeps the stored path of each value and a neutral ascending / descending order; `1` / `-1` belong to
  the Mongo dialect.
- **Dynamic direction:** the direction is a value, so it can come straight from an API argument.
- **No sort given:** natural order. There is no implicit `_id` tie-breaker; the docs warn that skip/limit paging without a
  sort is not stable.
- **Nulls and collation:** store-native, out of v1.
- **Name clash:** a declared `GL<Entity>SortField` or `GLSortDirection` is a generation error.
- Options classes take the `GL` prefix too (decided 2026-12-05): they are generated and never declared.

### Projection

A declared operation returns every field. A projection is a client-style operation against the declared field; its selection
set (or a fragment, `_all_fields` included) is the projection, and the result type is the projected type, as on the client:

```graphql
query activeUserNames($filter: UserFilter) { findUsers(filter: $filter) { id name } }
```

No projection directive.

IR built (`gl_grammar_data_projection_extension.dart`), for database output; no code is generated for it yet:

- The client's projection pipeline builds the types (`User_IdName`; a selection of everything is the entity).
- Per operation: its result type and the stored paths to fetch (dotted for part of an embedded document, none for whole
  documents). Per projected type of a stored type: the same `@glId` / `@glField` / `@glResolved` information as the
  type it comes from, so it can get a `fromStore`.
- The keys of a selected resolved field are added to the selection.
- A data operation passes variables, not values (one projection per root field, see "Entity types and API types"). A `GL*Result` is selected whole.
- Not supported yet, and an error: aliases and `@include` / `@skip`. An alias would separate the field name from the
  stored name; a condition would make the store projection depend on runtime values.
- To do: the `fromStore` of projected types in the generators, and leaving the client's response wrappers and runtime
  types out of database output.

## Values

The IR decides a codec per field from (type, `@glId`). `toStore` writes typed values as Extended JSON tags, `fromStore`
reads them, and the adapter converts tags to driver types and back.

| GraphQL | In the `toStore` map | Stored as | Type in code |
|---|---|---|---|
| `ID` on `@glId` | `{"$oid": hex}` | `ObjectId` | string |
| `ID` (other), `String`, `Boolean`, `Int`, `Long`, `Float` | same | same | same |
| enum | its GraphQL value (string) | string | enum |
| `DateTime` | `{"$date": ISO-8601}` | BSON date | the mapped scalar type |
| `BigDecimal` | `{"$numberDecimal": string}` | `Decimal128` | the mapped scalar type |
| `Date` | ISO string (`yyyy-MM-dd`) | string | the mapped scalar type |
| list | list | array | list |
| embedded type | its `toStore` map | sub-document | class |

### Custom scalars

A custom scalar on an entity answers two questions in its existing `typeMappings` entry:

```json
"Money": { ...existing codec..., "db": { "store": "decimal", "ordered": true } }
```

- `store`: how Mongo stores the JSON value (`string`, `int`, `long`, `double`, `bool`, `decimal`, `date`, `dateTime`,
  `objectId`, `document`, `array`). `toStore` applies it to what the scalar's `toJson` expression produces; `fromStore`
  undoes it before the scalar's `fromJson` expression.
  It must fit `jsonType` (`decimal`, `date`, `dateTime`, `objectId` need a String; `int`, `long` an Int), or generation fails.
- `ordered: true`: the scalar gets `gt` / `gte` / `lt` / `lte` in its filter type and appears in sort enums.
- No `db` entry: stored as its JSON value, equality filters only (`eq ne in nin exists`), not sortable.
- Built-ins have these answers predefined (the table above; `Int`, `Float`, `String`, `Date`, `DateTime`, `BigDecimal`
  are ordered).
- Known limit: `typeMappings` is per config file, so several language configs on one collection repeat the entries. Move
  to a schema directive only if they drift in practice.

## Runtime and generated code

### IR plan

For each operation the IR produces a plan: command name, collection, slots, projection. A shared serializer renders it as
neutral JSON for IR tests; each language serializer renders it as a native literal (no JSON parser needed at runtime):

```json
{ "find": "users",
  "filter": { "$gl": "filter" },
  "projection": { "_id": 1, "user_name": 1 },
  "sort": { "$gl": "options.sort" },
  "limit": { "$gl": "options.limit" },
  "skip":  { "$gl": "options.skip" } }
```

One slot node, `{"$gl": path}`: bound to a variable; null removes the key, an emptied parent is removed too. The variables
are already in store shape, produced by `toStore`.

### Generated `toStore`

Everything that used to need a runtime translation is generated, from member lists the IR computes:

- **Filter:** emits the query itself: stored names, `$eq` / `$gt` / ..., `$and` / `$or` / `$nor`, dotted paths for embedded
  filters. Null members are omitted.
- **Patch:** emits `$set` and the operator documents, dotted paths for embedded patches.
- **Document input and entity:** stored names and codecs.
- **Options:** sort pairs, `limit`, `skip`.

### Per-language runtime (static, small, no dependency)

- `bind(plan, vars)`: slot substitution and null dropping.
- Value helpers used by `toStore` / `fromStore` (tagging and reading `$oid`, `$date`, `$numberDecimal`; dotted paths).
- Errors: empty filter on a write, empty or contradictory patch, `setOnInsert` outside an upsert, decode errors from
  `fromStore`.

### Adapter

```java
public interface GLDbAdapter {
    Map<String, Object> execute(Map<String, Object> command);
}
```

**Map in, map out.** The generated code builds the command as a map (filters, patches and sort are built at runtime, so a
string would only be that map encoded and parsed again). Rules that keep it identical in every language:

- Typed values use Extended JSON tags: `{"$oid": "65f1..."}`, `{"$date": "2026-12-03T10:00:00Z"}`,
  `{"$numberDecimal": "12.50"}`. The map stays plain JSON, so an adapter that wants text (an HTTP API, logs, tests)
  encodes it with one call.
- Anything whose order matters is a list, never a map: sort is `[["createdAt", -1], ["name", 1]]`, and the adapter builds
  the ordered driver document (Go `bson.D`). Go `map` and Swift `Dictionary` do not keep order.
- The command's own key order does not matter, because adapters call driver methods rather than `runCommand`.

Reference adapters dispatch on the command name to the driver's
own methods (`find` with cursor iteration, `insertMany`, `updateMany`, `deleteMany`, `countDocuments`) instead of
`runCommand`, so cursors, retryable writes and sessions stay the driver's job.

Result: one map per command, the same shape in every language. `find` → `{"documents": [...]}`, `count` →
`{"n": 42}`, insert → `{"insertedId": ...}` / `{"insertedIds": [...]}`, update → `{"matched": 3, "modified": 2}`, upsert adds `"upsertedId"`, delete → `{"deleted": 1}`,
findAndModify → `{"document": {...}}` or `{"document": null}`. The interface stays one method; a new operation kind adds
keys, not methods.

### Store dialects (the seam for other stores)

Mongo is the only store in v1, but the seam for others (SQLite next, then Postgres; ES, Cassandra, a GraphQL API later)
is introduced now, with the first code that builds commands (build steps 3 and 4), so adding a store doesn't mean a
refactor. Two independent axes:

```
IR: neutral plan (filter tree, projection, sort, patch ops, keys)
        ├── store dialect        (Mongo; later SQL/SQLite, ES, Cassandra, GraphQL) → command template
        └── language serializer  (Java, Dart, ...)                                  → typed methods + binding
```

```dart
abstract class GLStoreDialect {
  GLCommandTemplate find(GLFindPlan plan);
  GLCommandTemplate count(GLFindPlan plan);
  GLCommandTemplate insert(GLInsertPlan plan);
  GLCommandTemplate update(GLUpdatePlan plan);
  GLCommandTemplate delete(GLDeletePlan plan);
  GLStoreCapabilities get capabilities;   // what the IR may accept for this store
}
```

- **The dialect never knows the language; the language serializer never knows the store.** A dialect renders each
  command template once for all seven languages; a serializer renders methods that bind `$gl` slots and call the adapter.
- **Capabilities keep it honest.** Stores differ: Cassandra can't filter on arbitrary columns, ES has no real patches,
  SQL has no `$push` outside JSON columns. The IR checks every declared operation against the dialect's capabilities and
  refuses to generate (decisions in the IR; the dialect only describes the store).
- **Same adapter shape for every store.** The command is always a map, the result always a map; only the keys differ:

```dart
{'find': 'users', 'filter': {'age': {r'$gt': 18}}, 'projection': {'_id': 1, 'name': 1}}   // Mongo
{'sql': 'SELECT id, name FROM users WHERE age > ?', 'params': [18]}                         // SQL
{'query': 'query { users { id name } }', 'variables': {}}                                   // GraphQL
```

  The adapter turns the driver's cursor or `ResultSet` into maps (`{'documents': [...]}` for Mongo, `{'rows': [...]}`
  for SQL); `fromStore` never sees a driver type.
- **SQL rules, fixed early:**
  - Values never go into the SQL text: always `params`, bound by the driver.
  - The text is not one fixed template, because null filter members drop their condition. The dialect gives each
    filter member a fixed fragment (`age > ?`); the generated code joins the present fragments and appends their
    params. Same for patch members (`SET`).
  - Rows are flat: embedded objects come back as a JSON column or as prefixed columns (`address_city`). The SQL dialect
    picks one and `fromStore` follows it.
- **Not designed now:** the ES, Cassandra and GraphQL dialects. Their capabilities would reshape the plan types; SQLite,
  the second real dialect, adjusts the interface.

### Streaming (draft feature, not in v1)

Kept here so it is not forgotten. A streamed list query sends the same command; only the execution mode differs.

- IR: each list operation gets `modes: [list, stream]`, decided in the IR. The only input for now is a config flag
  (`mongodbConfig.<lang>.streams: true`); a per-query opt-in can be added later as a pure IR change.
- Generated: `findUsers` (list) plus `streamUsers` returning a closable cursor (Java `GLCursor<User>` with
  `AutoCloseable`; later Kotlin `Sequence`/`Flow`, TS `AsyncIterable`, Python generator, Go `iter.Seq2`, Swift
  `AsyncSequence`, Dart `Stream`).
- Adapter: a second method `stream(command)` returning a closable iterator of maps; Java gives it a `default` that throws,
  so custom adapters do not break.
- Until then: batch paging on a sorted unique field (`createdAtFilter.gt(lastSeen)` + `limit`), not deep `skip`.

### Sessions, transactions and async (resolved, review later)

> **Review later:** decided to move forward; check it against real use, especially the async signatures.

- The generated client holds an adapter and nothing else; the session belongs to the adapter. A transaction builds a
  client on a session-bound adapter (`new GraphLinkDataClient(new GLMongoAdapter(database, session))`). Generated code never sees
  a session type: no driver dependency, no extra parameter, no IR impact.
- Commit, abort, retry, read/write concern and other transaction options are the driver's, configured on the session or
  the reference adapter. Transactions stay in business logic.
- Go: every generated function takes `ctx context.Context` first; the driver carries the session in the ctx.
- Async flavors are in v1, per language idiom: TS `Promise`, Kotlin `suspend`, Dart `Future`, Swift `async`, Python
  `async def` (plus sync where the language has a sync driver: Java, Kotlin, Python, Go). The adapter signature follows the
  flavor; the session model does not change.

### Command templates (built 2026-12-05)

`GLStoreDialect` / `GLMongoDialect` give the template of every data operation (`parser.commandOf(projection)`), one per
root field, declared or auto-generated. Slots: `filter` (left out when the operation doesn't pass one), `patch`,
`document` / `documents`, `options.sort` / `options.limit` / `options.skip`, and `matchLimit` for a single-result read (1
with a sort, else 2). A projection that doesn't select `_id` excludes it. The empty-filter guard is not part of the
command: the generated method checks it. A patch or document argument must be passed.

### First Java slice (built 2026-12-05)

`database_generator.dart` generates, for the reads with one root field (find many, find one, count, exists, declared or
auto-generated): filter classes, sort enums, `GL<Field>Options`, `GraphLinkDataClient` / `GraphLinkDataQueries`, the
runtime (`GLDbAdapter`, `GLDbBinder`, `GLDoc`, `GLQuery`) and `adapters/GLMongoAdapter` (needs the sync driver). Writes
and batches are skipped with a warning. `make -C data_integration_tests java` runs it against a real MongoDB
(`GeneratedClientTest`). The dialect also names filter, patch and sort operators. `GLQuery` and the adapter are written
for MongoDB.

### Java writes (built 2026-12-05)

`client.mutations` covers insert one and many, update many, upsert, delete many and find-and-update / find-and-delete.
Generated: patch classes and update types (`GLUpdate` runtime), `toStore` on the inputs an insert takes (their shape is
in `parser.documentShapes`), `GLUpdateResult` / `GLUpsertResult` / `GLDeleteResult`. Only batches are still skipped.

- Adapter results of inserts: `{"insertedId": v}` and `{"insertedIds": [v]}`, in the stored form.
- A null member of an insert input is left out of the document (an entity's own `toStore` writes null).
- `createUsers` with an empty list returns an empty list without calling the adapter.
- Thrown before the adapter is called: an empty filter on a guarded write, an empty patch, a field changed twice,
  `setOnInsert` outside an upsert.
- An `or` with an alternative that has no condition matches everything, so it adds nothing: it cannot get a write past
  the empty filter guard. An empty filter inside `and` is dropped too.
- One input cannot be stored two ways (as two types with different stored names): an error.

`data_integration_tests/schema/complex.graphql` is the stress schema (`ComplexSchemaTest`): custom codecs, keyword names
and names the generated code uses itself, deep and recursive embedded types, lists of lists, `String` and `Int` ids, an
entity implementing an interface. Found with it: interfaces of stored types were not generated (fixed in all seven languages;
`store.graphql` has interfaces, and TypeScript's `fromStore` also needed `__typename`), and fields named `query`, `prefix`, `update` or `document` were shadowed
by locals, sending the wrong value.

`"generateAdapters": false` in `mongodbConfig` leaves `GLMongoAdapter` out, so the output compiles without the driver
(default: generated).

To do: batches, a clear error rather than a warning for what is left out, and async flavors.

### Java shape

The client the developer uses (decided 2026-12-05):

```java
GraphLinkDataClient client = new GraphLinkDataClient(adapter);
client.queries.findUser(...);
client.mutations.createUser(...);
```

```java
public class GraphLinkDataQueries {
    private static final Map<String, Object> FIND_USERS = GLDoc.of(
        "find", "users",
        "filter", GLDoc.of("$gl", "filter"),
        "limit", GLDoc.of("$gl", "options.limit"),
        "skip", GLDoc.of("$gl", "options.skip"));

    public List<User> findUsers(UserFilter filter) { return findUsers(filter, null); }

    public List<User> findUsers(UserFilter filter, GLFindUsersOptions options) {
        Map<String, Object> vars = new HashMap<>();
        vars.put("filter", filter == null ? null : filter.toStore());
        vars.put("options", options == null ? null : options.toStore());
        Map<String, Object> command = GLDbBinder.bind(FIND_USERS, vars);
        List<Map<String, Object>> docs = GLDbBinder.documents(adapter.execute(command));
        List<User> result = new ArrayList<>(docs.size());
        for (Map<String, Object> doc : docs) result.add(User.fromStore(doc));
        return result;
    }
}
```

```java
GraphLinkDataClient client = new GraphLinkDataClient(new GLMongoSyncAdapter(mongoClient.getDatabase("app")));
List<User> users = client.queries.findUsers(new UserFilter().status(UserStatus.ACTIVE), new GLFindUsersOptions().limit(20));
```

Java 8 compatible: no records, no `var`, no `List.of`. One way to build filters (`new XFilter()`), no lambda overloads.

## Entity types and API types

Decided 2026-12-05: the data layer complements a client or a server. One schema serves both, and each output is its own
generation run, so that client and server passes never change entity types and the data run never sees the API.

| In the schema | API run | Data run |
|---|---|---|
| `@glEntity` types | removed | generated |
| `@glFilter` / `@glPatch` inputs | removed | generated |
| `@glData` operations, and the queries and fragments on them | removed | generated |
| embedded types | removed | generated |
| enums and scalars used by both | generated | generated again, with the store form |
| API types and operations | generated | ignored |
| `@glResolved` | not seen | applies |

### Target entity (decided 2026-12-06, IR built 2026-12-06)

Every data operation names the entity it targets, explicitly. Nothing is inferred from return types or inputs. The
entity, not the collection: it carries the collection, stored names and codecs.

```graphql
extend type Query @glData(entity: "User") {
  findUsers(filter: UserFilter): [User!]!
  countUsers(filter: UserFilter): Long!
  latestOrder(filter: OrderFilter): Order @glData(entity: "Order")   # the field wins
}
```

- `@glData(entity:)` on a root block (`type` / `extend type Query`, `Mutation`) reaches the fields of that block; on a
  field it targets that field. Priority by specificity, as `@glServiceName`: the field wins over its block.
- `entity` is required: a data field with no entity from its field or its block is an error.
- Checked against the target: filter and patch inputs are of that entity; insert inputs are shaped like it; the return
  type is the entity or a projection of it, `Int` / `Long`, `Boolean` or a `GL*Result`.
- Since the target is declared, the return type no longer has to name the entity, which leaves room for aggregations
  (a result type of their own on an `Order` operation, no `@glAggregate(entity:)`). Planned 2026-12-13 in `data-layer-aggregations.md`.
- `@glMapsTo` has no role in the data layer: it only builds in-memory mappers.
- Built: the IR check and the schemas of `data_integration_tests`. Not yet: projection returns, and `@glMapField(to:)` on a document input still needs `@glMapsTo` (the only place the data layer reads it).

### `@glData` (IR built 2026-12-05)

- Marks a database operation: on a `Query` / `Mutation` field, or on a `type` / `extend type` block of one of them,
  where it reaches the fields declared in that block only. Anywhere else is an error.
- Required, data-only projects included.
- Database and API operations share `Query` and `Mutation`, so their names are unique across both.
- A client-style operation is never mixed: its root fields are all `@glData`, or none is. Checked in every run.
- A batch (several root fields) of data operations is allowed, one projection per field, in the order selected; no root
  aliases, so a field appears once. Not generated yet. Batched mutations are meant to run in that order and are not
  atomic: transactions are for later.
- Subscriptions depend on the store (`GLStore.supportsSubscriptions`). MongoDB: not supported yet, so a subscription
  that is `@glData`, returns a data type or takes a data input is an error.
- Not sent to GraphQL servers.

### Data types and app types (IR built 2026-12-05)

Data types are the entities, everything reachable from their fields (embedded types and the types of resolved fields)
and the write results. Every other object type belongs to the app. Checked in every run, each an error:

- an unmarked operation that returns a data type, or takes a `@glFilter` / `@glPatch` input (a document input alone is
  not a sign: API operations may take an input of the same shape);
- a `@glData` operation that returns an app type;
- an app type, interface or union that holds a data type, or an app input that holds a filter or a patch.

Enums and scalars are shared. A shape needed on both sides, an address say, is declared twice.

### Skip directives (IR built 2026-12-05)

`@glSkipOnClient` / `@glSkipOnServer` are errors on entities, embedded types, their fields, stored enums and their values,
`@glFilter` / `@glPatch` inputs and `@glData` operations: they would silently drop data. This holds in every run.

### The API run (built 2026-12-05)

After validating the whole schema, a client or server run removes the data types, filters and patches, the inputs only data
operations take (documents, replace inputs), the enums only those use, the `@glData` fields (and a root type left
empty), and the operations and fragments on them. An input the app also takes stays (to
revisit: it was found through `@glMapsTo`, now through the data operations that take it). Mappers between app types and
entities come later. A `@glSkipOnServer(mapTo:)` to a data type is an error.

### Not built yet

- No UI generation for the data layer: no Flutter forms (`InputFormWidget`) or type widgets for data types, filters or
  patches.
- Both runs from one config: `mongodbConfig` needs its own output directory and package next to `clientConfig` /
  `serverConfig`. Until then a `mongodbConfig` alone runs the pipeline in client mode.
- Shared enums exist once per output; converting between them is left to `@glMapsTo` mappers, later.
- Resolved fields that form a cycle (`User.orders`, `Order.user`): the client's cycle rule makes them nullable on the
  entity, even when declared `!`. To decide.

Projected types of entities never merge into a declared API type of the same shape: similarity requires the same source
type.

## Validation (one IR test each)

- `@glEntity` only on `type`; exactly one non-null `@glId`; no fields with arguments; no entity-typed fields unless
  `@glResolved` (see `data-layer-resolved-fields.md`).
- `@glFilter` / `@glPatch` name an existing entity or embedded type; every field exists there with the same type.
- A generated member collides with a declared field.
- Query: zero or one filter of the returned entity; return type is a list, the entity, `Int`/`Long` or `Boolean`.
- Mutation: one of the four shapes above; filter and patch of the same entity; result type matches the shape.
- Insert misses a non-null field.
- A field type with no codec.
- A data type reachable from the app (see "Data types and app types").

## Build order (TDD)

1. Register `@glEntity`, `@glId`, `@glField`, `@glFilter`, `@glPatch`, `@glAllowEmptyFilter`, the result types.
2. Done: IR (entities, store keys and tags per field, validation) and `toStore` / `fromStore` on entities and embedded
   types in all seven languages; `mongodbConfig` alone generates them (`generators/database_generator.dart`).
3. IR: filters (members, comparison types, rules, the store path and operator of each member), as a neutral filter
   tree.
4. IR: operation classification and projections (done), neutral plans; `GLStoreDialect` with Mongo as the only implementation (see "Store
   dialects"); neutral JSON plan tests.
5. Shared plan serializer (neutral JSON).
6. Java: filters, patches, options, operations, runtime, adapter interface, reference Mongo adapter; serializer tests.
7. Generator wiring and config (`mongodbConfig`).
8. Integration tests (below).
9. Kotlin, TypeScript, Python, Go, then Swift and Dart.
10. Docs page and directive reference, CHANGELOG.

## Tests

- **IR tests**: inline schemas, assertions on members, store keys, codecs and neutral JSON plans. Shared by every language.
- **Conformance table**: one `cases.json` run by every language against code generated from the suite's schema (filter,
  patch, options → expected `toStore` map; operation + arguments → expected command; stored document → `fromStore` →
  `toStore` round trip).
- **Mock adapter**: generated code against a canned adapter per language (`integration_tests/mock/`).
- **Real MongoDB**: every operation, every filter operator and every codec round trip against a real MongoDB container
  started and stopped by the suite Makefile, per language.

## Out of scope

SQL and other stores, aggregations and native queries, relations / `$lookup`, text and geo search, change streams,
migrations and index management.

## Open questions

1. **Sort.** Resolved: see "Sort" (single-result queries get a sort-only options class; embedded paths are in v1).
2. **Mutation kinds.** Resolved: see "Mutations" (input roles + built-in result types; `GL*Result` = many, entity
   return = one).
3. **Patch operators.** Resolved: see "Patches" (shortcut + `xUpdate`, same as filters).
4. **More than one match.** Resolved, **review later**: see "More than one match".
5. **findAndModify.** Resolved, **review later**: see "findAndModify".
6. **`ID` fields that reference other documents.** Resolved: only `@glId` is stored as `ObjectId`; every other `ID` is a
   plain string. No implicit hex-string conversion. Reference fields stored as `ObjectId` come later through a custom scalar
   whose language type stays `String` and whose store codec is `ObjectId` (question 8).
7. **`Date` in Mongo.** Resolved: ISO string (`"2026-12-03"`). Sorts and ranges work, no timezone shift; a BSON date is opt-in
   through a custom scalar codec (question 8). `DateTime` stays a BSON date.
8. **Custom scalars.** Resolved: a `db` entry (`store`, `ordered`) in `typeMappings` (see "Custom scalars").
9. **Config and output.** Resolved: see "Config and output" (`mongodbConfig`, driven by `@glEntity`).
10. **Docker in CI.** Resolved: the Makefile starts and stops a real MongoDB container, like the other integration suites.
11. **Storage names.** Resolved: `@glField(name:)` on entity and embedded fields (see Entities).
12. **Adapter result contract.** Resolved: one map per command (see "Adapter"). Streaming is a draft feature (see
    "Streaming").
13. **Sessions and transactions.** Resolved, **review later**: see "Sessions, transactions and async".
14. **Default limit.** Resolved: none; the driver behavior applies.
15. **Scalar filter arguments.** Resolved: at most one scalar filter argument per operation for the moment, never more
   (no many-parameter methods). The first build stays inputs-only.
