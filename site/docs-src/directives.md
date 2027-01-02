---
title: "GraphLink Directives Reference"
description: "Reference for every GraphLink directive: @glCache, @glCacheInvalidate, @glCaptureErrors, @glMapsTo, @glSkipOnServer, @glIntercept, @glValidate and more."
---

# Directives Reference

All GraphLink directives with arguments, placement, and examples.

## Declarations for your IDE

GraphLink knows all of its directives, so a schema does not declare them. Your IDE and other GraphQL tooling do not, and will flag
every `@glCache` as unknown. Generate the declarations and point your tooling at the file:

```bash
glink --print-directives > directives.graphql
```

Keep that file **out of** `schemaPaths`: it also declares the enums and scalars its directives use, and GraphLink would treat those
as part of your schema. This is the output, for reference:

```graphql title="directives.graphql"
# GraphLink directive declarations, for your IDE and GraphQL tooling.
# Keep this file out of the schemaPaths of glink.json: GraphLink already knows these directives.

# Types used by the directives below
enum GLRestMethod { GET POST PUT PATCH DELETE }
enum GLRestEncoding { FLAT JSON SPREAD }
enum GLRestResponseKind { JSON TEXT BINARY }
enum GLStorage { DOCUMENT COLUMNS }
enum GLDateTrunc { YEAR QUARTER MONTH WEEK DAY HOUR MINUTE }
enum GLDatePart { YEAR ISO_WEEK_YEAR QUARTER MONTH ISO_WEEK DAY_OF_MONTH DAY_OF_WEEK DAY_OF_YEAR HOUR }
enum GLAggregateFn { COUNT COUNT_DISTINCT SUM AVG MIN MAX STD_DEV_POP STD_DEV_SAMP COLLECT COLLECT_DISTINCT }
enum GLGeometryType { POINT LINESTRING POLYGON MULTIPOINT MULTILINESTRING MULTIPOLYGON }
scalar GLDuration
scalar GLMap

directive @oneOf on INPUT_OBJECT

# Caching
directive @glCache(ttl: GLDuration, tags: [String!], staleIfOffline: Boolean) on FIELD | FIELD_DEFINITION | QUERY | MUTATION | SUBSCRIPTION
directive @glCacheInvalidate(all: Boolean, tags: [String!]) on FIELD | FIELD_DEFINITION | QUERY | MUTATION | SUBSCRIPTION
directive @glNoCache on FIELD | FIELD_DEFINITION | QUERY | MUTATION | SUBSCRIPTION

# Code generation control
directive @glCaptureErrors on FIELD_DEFINITION | QUERY | MUTATION
directive @glDecorators(value: [String!]!, applyOnClient: Boolean, applyOnServer: Boolean, glImport: String) repeatable on ENUM | ENUM_VALUE | FIELD_DEFINITION | INPUT_FIELD_DEFINITION | INPUT_OBJECT | INTERFACE | OBJECT | SCALAR | UNION | ARGUMENT_DEFINITION
directive @glEqualsHashcode(fields: [String!]) on FIELD | OBJECT | INPUT_OBJECT | INTERFACE
directive @glError(field: String, value: String, status: Int) on OBJECT
directive @glExpand(depth: Int) on OBJECT
directive @glExternal(glClass: String, glImport: String) on INPUT_OBJECT | OBJECT | SCALAR | INTERFACE
directive @glInjectContext on FIELD_DEFINITION
directive @glIncludeNulls(if: Boolean = true) on INPUT_OBJECT | OBJECT | INPUT_FIELD_DEFINITION | FIELD_DEFINITION | ARGUMENT_DEFINITION | VARIABLE_DEFINITION
directive @glIntercept(tag: String) on FIELD_DEFINITION | INPUT_FIELD_DEFINITION | OBJECT
directive @glMapField(to: String!, target: String) repeatable on FIELD_DEFINITION | INPUT_FIELD_DEFINITION
directive @glMapsTo(type: String!) repeatable on OBJECT | INPUT_OBJECT
directive @glRepository(glType: String, glIdType: String) on INTERFACE | OBJECT
directive @glServerLenient on OBJECT
directive @glServiceName(name: String!) on ENUM | FIELD_DEFINITION | INPUT_OBJECT | INTERFACE | OBJECT
directive @glSkipOnClient on ENUM | ENUM_VALUE | FIELD_DEFINITION | INPUT_FIELD_DEFINITION | INPUT_OBJECT | INTERFACE | OBJECT | SCALAR | UNION
directive @glSkipOnServer(batch: Boolean, mapTo: String) on ENUM | ENUM_VALUE | FIELD_DEFINITION | INPUT_FIELD_DEFINITION | INPUT_OBJECT | INTERFACE | OBJECT | SCALAR | UNION
directive @glThrows(errors: [String!]!) on FIELD_DEFINITION
directive @glTypeName(name: String!) on FIELD | INLINE_FRAGMENT | FRAGMENT_DEFINITION | INPUT_OBJECT | QUERY | MUTATION | SUBSCRIPTION
directive @glUpload on SCALAR
directive @glValidate on FIELD_DEFINITION
directive @glInternal on OBJECT | INTERFACE | ENUM | INPUT_OBJECT | SCALAR
directive @glInterfaceFieldAsProperties on INTERFACE
directive @glJson(toJson: Boolean, fromJson: Boolean) on OBJECT | INPUT_OBJECT | INTERFACE | UNION

# Data layer
directive @glEntity(name: String) on OBJECT
directive @glId on FIELD_DEFINITION
directive @glField(name: String, storage: GLStorage, prefix: String) on FIELD_DEFINITION | INPUT_FIELD_DEFINITION
directive @glFilter(entity: String!) on INPUT_OBJECT
directive @glPatch(entity: String!) on INPUT_OBJECT
directive @glAllowEmptyFilter on FIELD_DEFINITION
directive @glResolved(by: [String!], byType: String, infer: Boolean, batch: Boolean) on FIELD_DEFINITION
directive @glData(entity: String, native: String, nativeFile: String) on FIELD_DEFINITION | OBJECT
directive @glGroupBy(field: String!, trunc: GLDateTrunc, part: GLDatePart) on FIELD_DEFINITION
directive @glAggregate(fn: GLAggregateFn!, field: String) on FIELD_DEFINITION
directive @glGeo(type: GLGeometryType) on FIELD_DEFINITION | OBJECT

# REST operations
directive @glRest(path: String, method: GLRestMethod, contentType: String, accept: String, response: GLRestResponseKind, responsePath: String) on FIELD_DEFINITION
directive @glRestPrefix(path: String, method: GLRestMethod) repeatable on OBJECT
directive @glRestPath(name: String) on ARGUMENT_DEFINITION
directive @glRestParam(name: String, encoding: GLRestEncoding) on ARGUMENT_DEFINITION | INPUT_FIELD_DEFINITION
directive @glRestHeader(name: String) on ARGUMENT_DEFINITION | INPUT_FIELD_DEFINITION | INPUT_OBJECT
directive @glRestBody on ARGUMENT_DEFINITION
directive @glRestField(name: String, encoding: GLRestEncoding) on ARGUMENT_DEFINITION | INPUT_FIELD_DEFINITION
directive @glRestPart(name: String, encoding: GLRestEncoding) on ARGUMENT_DEFINITION | INPUT_FIELD_DEFINITION
directive @glRestDiscriminator(field: String!, values: GLMap) on INTERFACE | UNION
directive @glRestNullable on FIELD_DEFINITION | OBJECT
directive @glDownload on SCALAR
directive @glVoid on SCALAR
```

GraphLink validates every directive in your schema: an undeclared directive, an unknown or missing argument, a value of the wrong kind
or a directive used at a location it does not allow stops generation with the line and column. Your own directives need a
`directive @name ... on ...` declaration in the schema; the ones above do not.

---

## Data layer directives

`@glEntity`, `@glId`, `@glField`, `@glFilter`, `@glPatch`, `@glData`, `@glResolved`, `@glAllowEmptyFilter`, `@glGroupBy` and `@glAggregate` describe a
database client. See [Data Layer](data-layer.md).

## @glCache

**Target:** CLIENT · **Placement:** `FIELD_DEFINITION` on `Query` fields

Caches the result of a query field. The generated client checks the cache before making a network request and stores the result on a cache miss.

| Argument | Type | Required | Description |
|---|---|---|---|
| `ttl` | `String!` | Yes | Time-to-live as a duration string (`"30s"`, `"4m"`, `"2h"`, `"1d"`) or a bare integer string (`"300"` = 300 seconds). |
| `tags` | `[String!]` | No | Tags to associate with this cache entry for group invalidation. |
| `staleIfOffline` | `Boolean` | No | When `true`, return the expired cached value if the network request fails. |

**TTL duration formats:**

| Format | Unit | Example | Seconds |
|--------|------|---------|---------|
| `"<n>s"` | seconds | `"90s"` | 90 |
| `"<n>m"` | minutes | `"4m"` | 240 |
| `"<n>h"` | hours | `"2h"` | 7200 |
| `"<n>d"` | days | `"1d"` | 86400 |
| `"<n>"` | seconds (bare) | `"300"` | 300 |

```graphql title="Example"
type Query {
  getVehicle(id: ID!): Vehicle! @glCache(ttl: "2m", tags: ["vehicles"])
  getUserProfile(id: ID!): UserProfile @glCache(ttl: "1m", tags: ["users"], staleIfOffline: true)
  getConfig: AppConfig! @glCache(ttl: "1h")
}
```

---

## @glCacheInvalidate

**Target:** CLIENT · **Placement:** `FIELD_DEFINITION` on `Mutation` fields

Invalidates cache entries after a successful mutation. Either specify `tags` to evict by tag, or set `all: true` to wipe the entire cache.

| Argument | Type | Description |
|---|---|---|
| `tags` | `[String!]` | Evict all entries tagged with any of these values. |
| `all` | `Boolean` | When `true`, evict the entire cache store. |

```graphql title="Example"
type Mutation {
  addVehicle(input: AddVehicleInput!): Vehicle! @glCacheInvalidate(tags: ["vehicles"])
  updatePerson(input: UpdatePersonInput!): Person! @glCacheInvalidate(tags: ["persons", "vehicles"])
  resetDatabase: Boolean! @glCacheInvalidate(all: true)
}
```

---

## @glCaptureErrors

**Target:** CLIENT · **Placement:** `FIELD_DEFINITION` on `Query` and `Mutation` fields

Changes the method contract so errors are returned inline instead of thrown. The generated method return type changes from `{OperationName}Response` to `{OperationName}FullResponse`. A separate `{OperationName}FullResponse` class is generated alongside the original response class (which is left unchanged). The caller inspects `response.errors` directly — the method never throws for GraphQL errors.

No arguments.

```graphql title="Example"
type Query {
  getUser(id: ID!): User! @glCaptureErrors
  listUsers: [User!]! @glCaptureErrors
}

type Mutation {
  createUser(input: CreateUserInput!): User! @glCaptureErrors
}
```

Generated wrapper class (Dart):

```dart title="Generated GetUserFullResponse"
class GetUserFullResponse {
  final GetUserResponse? data;
  final List<GraphLinkError>? errors;

  GetUserFullResponse({this.data, this.errors});
}
```

Generated wrapper interface (TypeScript):

```typescript title="Generated GetUserFullResponse"
export interface GetUserFullResponse {
  data?: GetUserResponse;
  errors?: GraphLinkError[];
}
```

Generated wrapper class (Java):

```java title="Generated GetUserFullResponse.java"
public class GetUserFullResponse {
    private final GetUserResponse data;       // nullable
    private final List<GraphLinkError> errors; // nullable
}
```

**Call-site comparison:**

| Without `@glCaptureErrors` | With `@glCaptureErrors` |
|---|---|
| `try { final user = await client.queries.getUser(id: id); } catch (e) { … }` | `final r = await client.queries.getUser(id: id); if (r.errors != null) { … }` |

**Caching interaction:** error responses are never cached. On a cache hit, `errors` is always `null`.

**Validation:** applying `@glCaptureErrors` to a subscription field is rejected at parse time with a `ParseException`.

**Global config alternative:** instead of annotating each field, set `captureErrors: true` in `clientConfig.dart` / `clientConfig.java` / `clientConfig.typescript` to apply the behaviour to every query and mutation automatically.

---

## @glError

**Target:** CLIENT · **Placement:** `OBJECT`

!!! note "Preview"
    GraphQL and REST operations throw these classes when they declare them with [`@glThrows`](#glthrows). On a generated
    server the service throws them too (see [On the server](#on-the-server)).

Declares a business error. The type becomes an **exception class** in every client, with its fields as typed members,
and is not a type of your API: it is never a field type, an argument, an input, an interface implementer or a union
member (the schema is rejected with a message if you try), and a server does not serve it.

| Argument | Type | Default | Description |
|---|---|---|---|
| `field` | `String` | GraphQL: `"extensions.code"`, REST: `"code"` | Dotted path of the discriminator, relative to the GraphQL error entry (GraphQL) or the JSON body (REST) |
| `value` | `String` | the type name | The string the discriminator must equal |
| `status` | `Int` | none | REST only: the HTTP status the response must have |

```graphql title="Example"
type ArticleNotFound @glError { id: ID! }
type TitleTaken      @glError { title: String!  suggestions: [String!] }
type Forbidden       @glError { }

# a third-party server that sends { "extensions": { "code": "NOT_FOUND" } }
type NotFound @glError(value: "NOT_FOUND") { id: ID }
```

Fields must be scalars, enums or lists of them, with no arguments and no default values, and their names must not
clash with the exception's own members (`message`, `path`, `extensions`, `cause`, `stack`, `args`, ...). `extend type`
works on an error type.

Every client gets a small `GraphLinkDomainError` base (the language's plain exception with a `message`) and one class
per error, built from a map with `fromJson`:

```dart title="Generated errors/title_taken.dart (Dart)"
class TitleTaken extends GraphLinkDomainError {
  final String title;
  final List<String>? suggestions;
  const TitleTaken({required this.title, this.suggestions, String message = ''}) : super(message);
  static TitleTaken fromJson(Map<String, dynamic> json, {String message = ''}) => /* ... */;
}
```

| Target | Base extends | Caller code |
|---|---|---|
| Dart | `Exception` | `on TitleTaken catch (e)` |
| TypeScript | `Error` | `if (e instanceof TitleTaken)` |
| Java | `RuntimeException` (unchecked) | `catch (TitleTaken e)` |
| Kotlin | `RuntimeException` | `catch (e: TitleTaken)` |
| Python | `Exception` | `except TitleTaken as e:` |
| Swift | `Error` | `catch let e as TitleTaken` |
| Go | `error` | `errors.As(err, &titleTaken)` |

---

## @glThrows

**Target:** CLIENT · **Placement:** `FIELD_DEFINITION` (a root field of `Query` or `Mutation`, GraphQL or `@glRest`)

Lists the [`@glError`](#glerror) types an operation can throw. The generated method throws the matching class, so the
caller writes `catch (ArticleNotFound e)` instead of inspecting `GraphLinkException` or `RestError`. GraphQL and REST
work the same way: moving an operation from one to the other changes no caller code.

| Argument | Type | Description |
|---|---|---|
| `errors` | `[String!]!` | The error types, tried in order. Names are written bare or quoted |

```graphql title="Example"
type Query {
  article(id: ID!): Article @glThrows(errors: [ArticleNotFound, Forbidden])
}
type Mutation {
  createArticle(input: ArticleInput!): Article @glThrows(errors: [TitleTaken])
}
```

```dart title="Caller code (Dart)"
try {
  final res = await client.queries.article(id: '42');
} on ArticleNotFound catch (e) {
  showMissing(e.id);
}
```

A response error is matched on its `path[0]` (the response key of the root field, so an alias works) and on the error's
`field` and `value` (by default `extensions.code` equal to the type name). The error is built from `extensions` and the
entry's `message`. The first entry that matches, in the order of the list, is thrown. The discriminator is looked up in
the entry's `message`, `path` and `extensions` only.

What keeps throwing `GraphLinkException` (it carries every entry): no match, an entry without `path`, a missing or
mistyped field, an operation without `@glThrows`, an operation with several root fields, and, with `@glCaptureErrors`,
nothing is thrown at all.

### REST operations

On a `@glRest` operation the error is matched on a non-2xx response. The JSON body plays the role of the GraphQL entry:

```graphql title="Example"
type ItemNotFound  @glError(status: 404) { id: ID }                         # status alone decides
type ItemConflict  @glError(status: 409, value: "CONFLICT") { reason: String! }  # status and body.code
type RateLimited   @glError(field: "error.kind", value: "rate") { retryAfter: Int! }  # body.error.kind

type Query {
  item(id: ID!): Item! @glRest(path: "/items/{id}") @glThrows(errors: [ItemNotFound, ItemConflict, RateLimited])
}
```

- `status`, when set, must equal the response status. Without `field` and `value`, the status alone decides and the body
  is not needed (a `404` with an HTML body is still an `ItemNotFound` whose fields are empty, which only works if they
  are all optional).
- Otherwise the discriminator is the body's top-level `code` (or the `field` path) equal to `value` (default the type name).
- The error is built from the body, its `message` (a string, if the body has one) becomes the exception's message. The
  first error of the list that matches is thrown.
- No match, a body that does not decode (HTML from a proxy), a missing or mistyped field, or an operation without
  `@glThrows` keep throwing `RestError`.

The generated OpenAPI document lists each REST error as a response (`status` and a schema with its fields, `message` and
the discriminator; two errors with one status become a `oneOf`, an error without a status is the `default` response).

### On the server

The generated servers (Spring Java and Kotlin, blocking and reactive, Express, NestJS, FastAPI and Django) generate the
same classes under `errors/`, so a service just throws one: `throw new ArticleNotFound(id, "Article 42 not found")`.
The server answers the wire convention the clients match, with no code from you:

| Protocol | Answer |
|---|---|
| GraphQL | an `errors` entry with the exception's `message`, `path` of the field, and `extensions` holding the fields plus the discriminator (default `code` = the type name, or the `field` path with `value`) |
| REST | the `status` of the error (`400` if it has none) and a JSON body with the fields, `message` and, unless the error is status-only, the discriminator (`code` by default) |

Any other exception keeps today's behavior (an internal error). A generated server does not require `@glThrows` to
throw an error. A `field` that starts outside `extensions` is written under `extensions` too.

The schema is rejected if `@glThrows` is on a nested field, a subscription, a type, a custom `query` / `mutation`
operation, if it names a type that is not an `@glError`, repeats one, or lists two errors that match the same way.

---

## @glServerLenient

**Target:** SERVER · **Placement:** `OBJECT`, `INTERFACE`

Since v5.0.0, server generation is **strict by default**: every generated type and interface enforces the schema's real nullability (a non-null field stays non-null in the generated getters/constructors/setters). `@glServerLenient` opts a specific type or interface back out of that, restoring the pre-v5.0.0 behavior where all of its own fields are generated as nullable — useful for legacy resolvers that can't guarantee every field is populated on every path.

No arguments.

```graphql title="Example"
# Every field on LegacyReport is generated as nullable, regardless of the schema's "!" markers
type LegacyReport @glServerLenient {
  id: ID!
  title: String!
  total: Float!
}
```

Because generated controllers serialize responses via `toJson()` to a `Map`, a `@glServerLenient` resolver can return a partially-populated object with un-fetched fields left `null` — enough for selection-driven partial fetches.

→ **[Full explanation of strict server generation](spring-server.md#strict-server-generation)**

---

## @glIncludeNulls

**Target:** CLIENT and SERVER (Dart, Java, Kotlin, Swift, TypeScript, Python, Go) · **Placement:** `INPUT_OBJECT`, `OBJECT`, `INPUT_FIELD_DEFINITION`, `FIELD_DEFINITION`, `ARGUMENT_DEFINITION`, `VARIABLE_DEFINITION`

By default a `null` is **left out** of what the generated code writes: `toJson`, `toStore` and the variables of an operation. `@glIncludeNulls` writes it instead.

| Argument | Type | Default | Description |
|---|---|---|---|
| `if` | `Boolean` | `true` | `false` leaves the null out, against the input, the type or the [`includeNulls`](configuration.md#top-level-options) option. |

```graphql title="Example"
input ProfileInput @glIncludeNulls {
  name: String
  nickname: String
  age: Int @glIncludeNulls(if: false)
}

type Query {
  users(name: String @glIncludeNulls, city: String): [User!]!
}
```

With every field `null`, `toJson()` of `ProfileInput` gives `{"name": null, "nickname": null}`. `users` called with no argument sends `{"name": null}` as its variables.

- **Precedence:** field, then input or type, then the [`includeNulls`](configuration.md#top-level-options) option. For an operation argument: argument, then the option.
- **Required fields and arguments** are always written. The directive directly on one is a generation error; on a whole input or type, its required fields are ignored.
- **`@oneOf` inputs** always leave nulls out. The option skips them, and the directive on one, or on its fields, is a generation error.
- **Lists:** a `null` inside a list is always written.
- **Variables of an operation you write yourself** take the directive too: `query Q($name: String @glIncludeNulls)`. Without it they follow the `includeNulls` option, not the directive of the schema argument they fill. The directive is removed from the query text that is sent.
- **Arguments with a default** (`limit: Int = 10 @glIncludeNulls`): a `null` you pass is sent, and the default applies only when you leave the argument out. Without the directive, a `null` means the default. Java arguments are positional and Go cannot tell an unset option from `nil`, so in both an argument you have no value for is sent as `null`.
- **Nested field arguments** that glink groups into an `<Operation>FieldArgs` input keep the directive of the schema argument.
- **Data layer:** [`mongodbConfig.includeNulls`](data-layer.md#nulls-in-stored-documents) sets `toStore` apart from `toJson`. The directive wins over it and applies to both.
- **`@glRest*` arguments** (path, query, header, form) are not affected. An input sent as a REST body follows the rules above.
- A field of an **interface** does not pass the directive on to the implementing types.
- A `null` field stored as columns (`@glField(storage: COLUMNS)`) writes none of its columns, with or without the directive.
- **Java:** the codec you pass must keep nulls. The generated `GsonGraphLinkJsonCodec()` and `JacksonGraphLinkJsonCodec()` do. Your own `Gson` needs `new GsonBuilder().serializeNulls()`, and your own `ObjectMapper` must not exclude nulls.

The server cannot tell a field that was left out from one that was never given a value: use the directive where your server treats `null` and absent differently, for example to clear a column.

### When to use it

Add `@glIncludeNulls` only where the receiver reads `null` as a value: "clear this", "remove this". Everywhere else, leave the default.

```graphql title="A partial update: only nickname can be cleared"
input UpdateUserInput {
  id: ID!
  name: String
  nickname: String @glIncludeNulls
}
```

With only `id` set, the generated client sends:

```json title="Before (every null was sent)"
{"input": {"id": "1", "name": null, "nickname": null}}
```

```json title="Now"
{"input": {"id": "1", "nickname": null}}
```

A server that reads `null` as "clear" no longer wipes `name`.

### Upgrading

Earlier versions sent every `null`. To keep that behaviour, set `"includeNulls": true` at the top level of `glink.json`.

The change covers what `toJson` and `toStore` write, so it also shows in the JSON bodies your REST client sends, the REST responses of a generated server and the documents the [data layer](data-layer.md) stores.

### Common mistakes

- **Expecting "unset" and "null" to differ.** They do not. The choice is made per field when the code is generated. A field with the directive is sent as `null` when you never set it, so on a partial update it clears the value. The one exception is an argument or input field with a default: leaving it out applies the default, passing `null` sends `null`. Java and Go operation arguments cannot be left out (see above), and neither can a field of a Go struct literal: use `New<Input>()` there.
- **Putting the directive on a whole partial-update input.** Every field you do not set is then sent as `null`.
- **Putting it on a schema argument and expecting a hand-written operation to follow.** Put it on the variable.
- **Putting it on a `!` field or argument.** Generation fails.
- **Using your own `Gson` in Java without `serializeNulls()`.** The `null` is dropped before it is sent.

---

## @glInjectContext

**Target:** SERVER · **Placement:** `FIELD_DEFINITION` on `Query`, `Mutation`, `Subscription` fields, or a `@glSkipOnServer` relation field

Injects the request **context** into that one resolver/service method so it can read per-request state (authenticated user, tenant, headers, etc.). The generated method gains the target's context parameter — Spring `GraphQLContext graphQLContext`, Apollo `context: GraphLinkContext`. Without it, the method has no context parameter.

No arguments. Equivalent to enabling the global `injectContext` config for just that field; the directive and the global flag are OR'd together.

```graphql title="Example"
type Query {
  # Only this resolver receives the request context
  me: User! @glInjectContext
  publicStats: Stats!
}
```

```java title="Generated UserService.java (Spring)"
User me(GraphQLContext graphQLContext);
Stats publicStats();
```

```typescript title="Generated UserService.ts (Apollo)"
me(context: GraphLinkContext): Promise<User>;
publicStats(): Promise<Stats>;
```

To inject context into **every** resolver instead, set `injectContext: true` in the server config (`serverConfig.spring`, `serverConfig.kotlinSpring`, or `serverConfig.expressApollo`).

---

## @glIntercept

**Target:** SERVER · **Placement:** `QUERY`, `MUTATION`, `SUBSCRIPTION` root fields, `FIELD_DEFINITION` on a `@glSkipOnServer` schema/batch mapping field, or an `OBJECT`/`extend type` block (applies to every field declared in that block)

A generic pre-resolver interceptor hook, resolver-agnostic — it doesn't know or care what the resolver does. GraphLink generates one `GraphLinkInterceptor` interface (and, if any `tag:` argument is used anywhere in the schema, a `GlInterceptorTag` enum) per server project. You provide exactly one implementation as a bean/service; the generated controller calls `runBefore(...)` before the resolver body runs on every field the directive covers. **Throw to deny, return to proceed** — there is no separate allow/deny return value.

| Argument | Type | Required | Description |
|---|---|---|---|
| `tag` | `String` | No | An arbitrary label describing the check to run (e.g. `"auth"`, `"admin"`). Collected across the whole schema into a generated `GlInterceptorTag` enum, so `runBefore` can `switch`/`when` on it instead of comparing raw strings. Omit it for a bare `@glIntercept` with no tag. |

```graphql title="Example"
type Query {
  me: User! @glIntercept(tag: "auth")
  publicStats: Stats!
}

type Mutation {
  deleteUser(id: ID!): Boolean! @glIntercept(tag: "admin")
}

type Subscription {
  orderUpdates: Order! @glIntercept(tag: "auth")
}

# Applies @glIntercept(tag: "auth") to every field declared in this block
extend type Query @glIntercept(tag: "auth") {
  adminReport: Report!
}
```

`runBefore` receives the resolver's own declared arguments (in schema declaration order, before any input-mapping/`fromJson` conversion), the request context, and — for a root field — the resolver's `GraphQLResolveInfo`/`DataFetchingEnvironment` when the target's `useResolveInfo`/`injectDataFetching` config is enabled:

```typescript title="Generated GraphLinkInterceptor.ts (Express/Apollo)"
export interface GraphLinkInterceptor {
  runBefore(tag: GlInterceptorTag | null, operation: string, args: unknown[], context: GraphLinkContext | null, info: GraphQLResolveInfo | null): void;
}
```

```java title="Generated GraphLinkInterceptor.java (Spring)"
public interface GraphLinkInterceptor {
    void runBefore(GlInterceptorTag tag, String operation, List<Object> args, GraphQLContext context);
}
```

```kotlin title="Generated GraphLinkInterceptor.kt (Spring)"
interface GraphLinkInterceptor {
    suspend fun runBefore(tag: GlInterceptorTag?, operation: String, args: List<Any>, context: GraphQLContext): Unit
}
```

`operation` is the root field's name (e.g. `"me"`) or, for a schema/batch mapping, `"{Type}.{field}"` (e.g. `"Team.members"`) — there is no root query/mutation/subscription name to reuse for a mapping. Provide your implementation as a Spring bean (`@Component`) or (Express/Apollo) as `interceptor` on the services object passed to the generated server bootstrap — a missing bean fails fast at startup/construction when the schema uses `@glIntercept` anywhere.

```java title="Example runBefore implementation"
@Component
public class InterceptorImpl implements GraphLinkInterceptor {
    @Override
    public void runBefore(GlInterceptorTag tag, String operation, List<Object> args, GraphQLContext context) {
        if (tag == GlInterceptorTag.AUTH && context.get("user") == null) {
            throw new RuntimeException("Access denied");
        }
    }
}
```

!!! warning "`@glIntercept` on a batch-mapped field with a real argument requires `batch: false`"
    `@glIntercept` works on a `@glSkipOnServer` mapping field exactly like it does on a root field — but on the JVM targets (Java/Kotlin Spring), Spring GraphQL's `@BatchMapping` handler method can **only** resolve the batch key collection, `GraphQLContext`, `@ContextValue`, `BatchLoaderEnvironment`, or `Principal` as parameters — never a real declared `@Argument`. If the field takes an argument (e.g. `members(role: String!)`), it must use `@glSkipOnServer(batch: false)` (a `@SchemaMapping`, resolved per-parent instead of batched) so the argument can be bound normally. A zero-argument batch-mapped field is unaffected and can freely use `batch: true` with `@glIntercept`. TypeScript's DataLoader-based batching has no such restriction — arguments are threaded through a per-argument-value memoized loader automatically regardless of `batch: true`/`false`.

For a subscription, `runBefore` fires once at subscribe time — before the resolver hands back its stream — not on every emitted event.

---

## @glSkipOnServer

**Target:** SERVER · **Placement:** `OBJECT`, `SCALAR`, `FIELD_DEFINITION`

Excludes a type or field from server generation and generates `@SchemaMapping` or `@BatchMapping` to resolve it. Supports `mapTo` for substituting an existing class and `batch` for N+1-safe batch resolution.

→ **[Full reference with generated code examples](skip-directives.md)**

---

## @glSkipOnClient

**Target:** BOTH · **Placement:** `OBJECT`, `INPUT_OBJECT`, `SCALAR`, `FIELD_DEFINITION`

Enforces server-side access control at two levels. **Always**: generates a `@SchemaMapping` that throws `GraphQLException("Access denied")` — no client can read the field at runtime. **With `generateSchema: true`**: also strips the field from the schema Spring Boot serves, making it invisible in GraphiQL and rejected at validation before execution. Also excludes the type or field from all client-side code generation (Dart, Java, TypeScript, Kotlin, Swift).

→ **[Full reference including the server-side security guarantee](skip-directives.md)**

---

## @glExternal

**Target:** BOTH · **Placement:** `SCALAR`, `OBJECT`

Maps a GraphQL scalar or type to an external class, optionally specifying the import path. Unlike `typeMappings` in the config (which works for scalars globally), `@glExternal` is per-type and can specify an import statement so generated files get the correct import automatically.

| Argument | Type | Description |
|---|---|---|
| `glClass` | `String!` | The fully-qualified class name to use. |
| `glImport` | `String` | Optional import statement to add to generated files that reference this type. |

```graphql title="Example"
# Map the DateTime scalar to Java's OffsetDateTime
scalar DateTime @glExternal(
  glClass: "OffsetDateTime",
  glImport: "java.time.OffsetDateTime"
)

# Map the BigDecimal scalar to Java's BigDecimal
scalar BigDecimal @glExternal(
  glClass: "BigDecimal",
  glImport: "java.math.BigDecimal"
)
```

---

## @glTypeName

**Target:** CLIENT · **Placement:** a query/mutation/subscription, a field in a selection, or an `input` type

Overrides the name of a generated class. Without it GraphLink derives the name: the response class of an operation is named after the operation (`getUser` gives `GetUserResponse`), and an input class keeps its GraphQL name.

| Argument | Type | Description |
|---|---|---|
| `name` | `String!` | The class name to use in generated code. |

```graphql title="Example"
# the generated input class is MyProductInput
input ProductInput @glTypeName(name: "MyProductInput") {
  name: String!
  price: Float!
}

# the operation's response class is ProductsResponse, the class for the selection is ProductSummary
query getAllProducts @glTypeName(name: "ProductsResponse") {
  getAllProducts @glTypeName(name: "ProductSummary") {
    id
    name
  }
}
```

!!! note
    The directive is also accepted on inline fragments, fragment definitions and on fields that return an interface or union, but the name is not applied there today: those types keep the name GraphLink derives.

It is rejected on `type`, `interface` and `enum` definitions, and on the fields of a [REST operation](rest-client.md): a REST operation has no selection set, so its result is the schema type itself.

---

## @glDecorators

**Target:** SERVER · **Placement:** `OBJECT`, `INPUT_OBJECT`

Adds raw annotation strings to the generated class declaration. Useful for adding JPA annotations (`@Entity`, `@Table`), Lombok annotations, or any other annotation that belongs on the class.

| Argument | Type | Description |
|---|---|---|
| `value` | `[String!]!` | List of annotation strings to emit before the class declaration. |

```graphql title="Example"
type Vehicle @glDecorators(value: ["@Entity", "@Table(name = \"vehicles\")"]) {
  id: ID!
  brand: String!
  model: String!
}
```

Generated output:

```java title="Generated Vehicle.java"
@Entity
@Table(name = "vehicles")
public class Vehicle {
    // ...
}
```

---

## @glServiceName

**Target:** SERVER · **Placement:** `OBJECT`, `FIELD_DEFINITION`

Sets a custom name for the generated service interface associated with a type or operation. By default, the service is named `{TypeName}Service`.

| Argument | Type | Description |
|---|---|---|
| `name` | `String!` | The service interface name to generate. |

```graphql title="Example"
# Generates FleetManagementService instead of VehicleService
type Vehicle @glServiceName(name: "FleetManagementService") {
  id: ID!
  brand: String!
}
```

---

## @glEqualsHashcode

**Target:** BOTH · **Placement:** `OBJECT`, `INPUT_OBJECT`

Generates `equals()` and `hashCode()` methods on the produced class, based on the specified fields. In Dart, generates `==` and `hashCode` overrides. In Java, generates standard `equals`/`hashCode` based on the listed fields.

| Argument | Type | Description |
|---|---|---|
| `fields` | `[String!]!` | The field names to include in equality comparison. |

```graphql title="Example"
# Two Vehicles are equal if they have the same id
type Vehicle @glEqualsHashcode(fields: ["id"]) {
  id: ID!
  brand: String!
  model: String!
}

# Two AddVehicleInputs are equal if all fields match
input AddVehicleInput @glEqualsHashcode(fields: ["brand", "model", "year", "fuelType"]) {
  brand: String!
  model: String!
  year: Int!
  fuelType: FuelType!
}
```

---

## @glRepository

**Target:** SERVER · **Placement:** `OBJECT`

Generates a JPA `JpaRepository` interface for this type. Requires `generateRepositories: true` in the server config. The repository is named `{TypeName}Repository`.

| Argument | Type | Description |
|---|---|---|
| `glType` | `String!` | The entity class name. |
| `glIdType` | `String!` | The Java type of the ID field (e.g. `"String"`, `"Long"`, `"UUID"`). |

```graphql title="Example"
type Vehicle @glRepository(glType: "Vehicle", glIdType: "String") {
  id: ID!
  brand: String!
}
```

Generated output (when `generateRepositories: true`):

```java title="Generated VehicleRepository.java"
import org.springframework.data.jpa.repository.JpaRepository;

public interface VehicleRepository extends JpaRepository<Vehicle, String> {
}
```

---

## @glInternal

**Target:** BOTH · **Placement:** `OBJECT`

Marks a type as internal to the GraphLink runtime. Internal types are excluded from `_all_fields` fragment generation and from any UI widget generation. Use this for generated infrastructure types like error wrappers or pagination metadata that should not appear in user-facing code.

```graphql title="Example"
# This type will not get an _all_fields fragment and will be skipped by UI generators
type GraphLinkError @glInternal {
  message: String!
  locations: [GraphLinkErrorLocation]
  path: [String]
}
```

---

## @glJson

**Target:** BOTH · **Placement:** `OBJECT`, `INPUT_OBJECT`, `INTERFACE`, `UNION` · **Arguments:** `toJson: Boolean`, `fromJson: Boolean`

Generated classes only get the JSON methods they use. A client reads types and writes inputs, so a client type has `fromJson` and no `toJson`, and a client input has `toJson` and no `fromJson`. A server is the other way round: types have `toJson`, inputs have `fromJson`. Enums always have both. The data layer needs neither: its classes have `toStore` / `fromStore` only. Interfaces and unions follow the types.

`@glJson` overrides this for one class. `true` generates the method, `false` leaves it out, and an argument you do not give keeps the default.

```graphql title="Example"
# A client type that is also sent to the server
type Draft @glJson(toJson: true) {
  title: String!
}

# A data layer entity that an API operation also returns
type User @glEntity @glJson(toJson: true, fromJson: true) {
  id: ID! @glId
  name: String!
}
```

What a class with a method reads or implements gets that method too (`Draft` above gives its field types a `toJson`; an interface and all its implementations share their methods). Dropping a method that another class needs is an error naming both.

---

## @glValidate

**Target:** SERVER · **Placement:** `FIELD_DEFINITION` on `Mutation` fields

Generates a `validate{OperationName}()` method in the service interface. The generated controller calls this method before the main operation method. Throw any exception in the validate method to abort the mutation.

```graphql title="Example"
type Mutation {
  addVehicle(input: AddVehicleInput!): Vehicle! @glValidate
}
```

Generated service interface additions:

```java title="Generated VehicleService.java"
public interface VehicleService {
    // Called before addVehicle — throw to reject
    void validateAddVehicle(AddVehicleInput input);

    Vehicle addVehicle(AddVehicleInput input);
    // ...
}
```

---

## @glArray — Removed in v4.4.0

!!! danger "@glArray has been removed"
    This directive is no longer supported. As of v4.4.0, all list fields are generated as `List<T>` in Java and Dart regardless of this annotation. Remove any `@glArray` usages from your schema before upgrading to v4.4.0+.

---

## @glMapsTo

**Target:** SERVER by default (clients with `generateMappers: true`) · **Placement:** `OBJECT`, `INPUT_OBJECT` · **Repeatable**

Declared on the source, it generates one method on the source: `to<Target>()`. The target is a GraphQL `type` or `input`. There is no `from` method: a reverse mapping is a second `@glMapsTo` on the other side.

| Argument | Type | Description |
|---|---|---|
| `type` | `String!` | Name of the target type or input. |

```graphql title="Example"
input CreateArticleInput @glMapsTo(type: "Article") {
  title: String!
  authorId: ID!
}

type Article @glMapsTo(type: "ArticleSummary") @glMapsTo(type: "UpdateArticleInput") {
  id: ID!
  title: String! @glMapField(to: "headline", target: "ArticleSummary")
  authorId: ID!
}
```

- Fields with the same name (or `@glMapField` alias) and a compatible type are copied.
- Target fields without a source counterpart become required parameters of `to<Target>()`; nullable-to-non-null fields get a `default<Field>` parameter.
- Fields with arguments and `@glSkipOnServer` fields never take part in a mapping.
- Enums, scalars, unions and interfaces cannot be a source or a target. A source cannot target itself or declare the same target twice.
- On a client, mappers are generated only with `"generateMappers": true` in that client's config.

### Mapper classes and external types

A mapping can live in a separate class, `<Source>Mapper`, generated in a `mappers` folder (`Mappers` in Swift, next to the other files in Go). It is a class of static functions: `UserMapper.toUserEntity(user)` (a namespace in TypeScript, an `enum` in Swift, a struct with methods in Go).

- A mapping that involves an [`@glExternal`](#glexternal) type, as source or as target, is always generated in a mapper class: an external type has no generated class to hold a method, and GraphLink cannot know how to build it.
- Between generated types the mapping stays a method on the source. Set `"mapperStyle": "class"` in the configuration to generate mapper classes for them too.
- The external type is declared with its fields and its import; the fields are the contract your class must expose (getters in Java, properties elsewhere). Java and Kotlin build an external target with its no-argument constructor and setters (JPA convention); the other languages call a constructor taking every field by name.

```graphql title="Hexagonal persistence boundary"
type UserEntity @glExternal(glClass: "UserEntity", glImport: "com.acme.persistence.UserEntity") @glMapsTo(type: "User") {
  id: ID!
  fullName: String!
}

type User @glMapsTo(type: "UserEntity") {
  id: ID!
  fullName: String!
}
```

```java title="Generated (Java)"
UserEntityMapper.toUser(entity);   // UserEntity -> User
UserMapper.toUserEntity(user);     // User -> UserEntity
```

Migrating from v6: replace `X.fromT(t, ...)` with a `@glMapsTo(type: "X")` on `T` and call `t.toX(...)`; add `"generateMappers": true` to client configs that used mappings.

---

## @glMapField

**Target:** BOTH · **Placement:** `FIELD_DEFINITION`, `INPUT_FIELD_DEFINITION` on a source with `@glMapsTo` · **Repeatable**

Renames a field for one mapping target.

| Argument | Type | Description |
|---|---|---|
| `to` | `String!` | The field name on the target. |
| `target` | `String` | Which `@glMapsTo` target the rename applies to. Optional with one target, required on every `@glMapField` when the source declares several. |

Generation fails when `to` does not exist on the target, when `target` is not one of the source's targets, or when the field has arguments or `@glSkipOnServer`.

---

## @glUpload

**Target:** BOTH · **Placement:** `SCALAR`

Marks a scalar as a file upload type. In Dart, the scalar is mapped to `GLUpload`. In Java MVC, mutation arguments become `MultipartFile` (or `List<MultipartFile>`). In WebFlux, they become `FilePart` (or `List<FilePart>`). The generated client adapter handles multipart encoding automatically.

```graphql title="Example"
scalar Upload @glUpload

type Mutation {
  uploadAvatar(userId: ID!, file: Upload!): User!
  uploadDocuments(files: [Upload!]!): [Document!]!
}
```

---

## @glExpand

**Target:** CLIENT · **Placement:** `OBJECT`

Controls how cyclic type references are handled during `_all_fields` fragment generation. When a type references itself (directly or through a chain), GraphLink cannot emit a recursive fragment spread — it would be invalid GraphQL. Instead, it inlines the cyclic type's fields up to `depth` levels deep.

| Argument | Type | Default | Description |
|---|---|---|---|
| `depth` | `Int` | `1` | Number of inline expansion levels for cyclic back-references. `0` omits the cyclic field entirely. |

```graphql title="Example — self-referential type"
type Employee @glExpand(depth: 2) {
  id: ID!
  name: String!
  manager: Employee
}
```

Generated fragment (depth 2 — two levels of inline expansion):

```graphql title="Generated _all_fields_Employee"
fragment _all_fields_Employee on Employee {
  id
  name
  manager {
    id
    name
    manager {
      id
      name
    }
  }
}
```

Without `@glExpand`, the default depth is `1` — one level of inline expansion. Use `depth: 0` to omit the cyclic field entirely from the fragment.

!!! note "Multi-type cycles"
    `@glExpand` also handles indirect cycles — for example `Customer → Order → Product → Supplier → Customer`. Each type in the cycle should declare `@glExpand` if a non-default depth is needed. The cycle is detected automatically; `@glExpand` only controls how deep the inline expansion goes before truncating.

!!! warning "Cyclic fields are always nullable (v5.0.0+)"
    Since v5.0.0, GraphLink runs SCC-based cycle detection by default on the generated *types themselves*, not just on `_all_fields` fragment expansion. Any field participating in a dependency cycle between types (e.g. `Employee.manager: Employee!` in a self-referential type) is generated as nullable in Dart/Java/Kotlin/TypeScript, even though the schema marks it non-null. Code that force-unwraps such a field (`!` in Dart/Kotlin, an unguarded getter call in Java/TS) may need updating after regenerating. `@glExpand` still controls only how deep `_all_fields` fragments inline the cycle — it does not opt a field back into non-null.

---

## @deprecated

**Target:** BOTH · **Placement:** `FIELD_DEFINITION`, `ENUM_VALUE` (standard GraphQL directive)

The spec-standard `@deprecated(reason: "...")` directive is picked up by GraphLink and translated into the target language's native deprecation annotation, carrying the reason through.

```graphql title="Example"
type Vehicle {
  id: ID!
  brand: String!
  # Deprecated field
  fuelKind: FuelType @deprecated(reason: "Use `fuelType` instead")
}

enum FuelType {
  GASOLINE
  DIESEL
  ELECTRIC
  LEGACY_HYBRID @deprecated(reason: "Use HYBRID instead")
}
```

| Target | Emitted annotation |
|---|---|
| Dart | `@Deprecated('Use \`fuelType\` instead')` |
| Java / Kotlin | `@Deprecated` with the reason in a preceding Javadoc/KDoc `@deprecated` line |
| TypeScript | `/** @deprecated Use \`fuelType\` instead */` JSDoc comment |
| Swift | `@available(*, deprecated, message: "Use \`fuelType\` instead")` |

---

## _all_fields — the magic fragment

When `generateAllFieldsFragments: true` is set in the config, GraphLink generates a named fragment for every type in the schema. The fragment selects all fields of that type and is named `_all_fields_{TypeName}`:

```graphql title="Generated _all_fields_Vehicle fragment"
fragment _all_fields_Vehicle on Vehicle {
  id
  brand
  model
  year
  fuelType
  ownerId
}
```

You can reference these fragments in hand-written queries as a shorthand:

```graphql title="Using _all_fields in a query"
query getVehicle($id: ID!) {
  getVehicle(id: $id) {
    ... _all_fields_Vehicle
  }
}

# Or use the shorthand — resolves to the type-appropriate fragment
query getVehicle($id: ID!) {
  getVehicle(id: $id) {
    ... _all_fields
  }
}
```

The shorthand `... _all_fields` (without the type suffix) is resolved by GraphLink based on the return type of the field. It is equivalent to writing `... _all_fields_Vehicle` when the field returns `Vehicle`.

The `autoGenerateQueries: true` config option uses these fragments internally to generate query strings for every operation in the schema — you never write query strings by hand at all.

!!! warning "Types annotated with @glInternal are excluded"
    Internal types (annotated with `@glInternal`) do not get `_all_fields` fragments. This prevents GraphLink's own runtime types from being included in user queries.
