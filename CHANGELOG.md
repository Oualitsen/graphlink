## 1.0.0+1 - 2023-08-14

- Initial Release.

## 1.1.0 - 2023-09-19

- All generated data classes have `explicitToJson: true`

## 1.1.1 - 2023-10-19

- Updates readme file

## 2.0.0 - 2024-06-03

 - Adds `_all_fields` to target all fields (without class name)
 - Detects cycles in depencies when generating `all fields fragements`
 - You can use the package as a dev depency instead of a dependecy
 - Generates more meaningful class names when a all fields projection is used in queries/mutations.

 ## 2.0.1 - 2024-06-04
  - Fixes `_all_fields` to target all fields (without class name)

 ## 2.0.2 - 2024-06-04
  - Fixes generated code when `_all_fields` is used.

 ## 2.0.3 - 2024-06-11
  - Optimizes code generation.
  - Generates code much faster.

 ## 2.1.0 - 2025-05-14
  - Generate constructor without `required` for nullable arguments
    ### Note:
    if you need to keep generating required nullable fields you need to pass `nullableFieldsRequired: true` on your build.yaml

## 2.1.1 - 2025-05-14
    - Updates project dependcy versions
## 2.1.2 - 2025-05-14
    - Adds project links on generated files
## 2.1.3 - 2025-05-14
    - Fixes transitive frament reference
## 2.2.0 - 2025-05-15
    - Generates declares queries mutations and subscriptions without declaration
      You need to pass `autoGenerateQueries: true` on your build.yaml to enable this option
      You can also pass `autoGenerateQueriesDefaultAlias` as an alias to be used for queries, mutations and subscriptions.

## 3.0.0 - 2025-05-21
    - Generates code for unions
    - Generates == and hashcode method using either:
        1. @gqEqualsHashcode(fields: ["field1", "field2"])
        2. on build.yaml
        identityFields: ["field1", "field2"]
    Note: In case of Unions and Interfaces, the Retrofit Graphql generates empty interfaces instead of base classes.
## 3.0.1 - 2025-05-21
    - Fixed some minor bugs

## 3.1.0 - 2025-05-21
    - Generates all implemented interfaces

## 4.0.0 - 2026-03-12
  ### Java / Spring Boot code generation
  - Generates Java types, inputs, enums with `toJson`/`fromJson` methods
  - Generates Java client serializer
  - Generates Spring for GraphQL controllers and service interfaces
  - Generates repository interfaces (`@glRepository`)
  - Generates null checks on inputs and types
  - Generates Java records support
  - Generates annotations on controllers
  - Validates backend inputs (`@glValidateInput`)
  - Injects data-fetching on mappings
  - Generates schema mappings (identity, refactored)

  ### Dart code generation
  - Generates `toJson`/`fromJson` without `json_serializable` dependency
  - Generates Flutter UI views (optional, `noUi: true` to disable)
  - Projected interfaces support
  - Fixes response generation for single-element queries

  ### New directives
  - `@glDecorators` — attach decorators to generated classes
  - `@glSkipOnServer` / `@glSkipOnClient` — skip fields/types per target
  - `@glArray` — serialize GraphQL lists as arrays (Java)
  - `@glInternal` — skip internal objects from processing
  - `@glExternal` — mark external types
  - `extend` keyword support
  - `repeatable` keyword support for directives
  - Directives can now apply to fields

  ### CLI & tooling
  - CLI configuration support
  - Watch-files mode
  - Wildcard filename support
  - Handle multiple input files
  - Jenkins CI file added

  ### Other improvements & fixes
  - Removes `isScalar` from `GqType`
  - Schema generation support
  - Annotation serialization on controllers
  - Interface directive inheritance
  - `all_fields` projection skips `@glSkipOnClient` fields
  - Wildcard maps/lists instead of `List<Object>` / `Map<Object, Object>`
  - Java primitives auto-boxed when nullable
  - Multiple subscription fixes
  - Various import and serialization bug fixes

## 4.1.0 - 2026-03-12
  - Project renamed to **GraphLink** (package: `graphlink`, CLI: `glink`)
  - Migrating from `retrofit_graphql`: update your `pubspec.yaml` and `build.yaml` references from `retrofit_graphql` to `graphlink`



## 4.2.0 - 2026-03-22
  ### Client-side caching (Dart & Java)
  - New `@glCache(ttl, tags, staleIfOffline)` directive — cache any query or field with a TTL and optional tag groups
  - New `@glCacheInvalidate(tags, all)` directive — invalidate tagged cache entries on mutations
  - Partial query caching: compound queries are split per field; only the uncached fields hit the network
  - `staleIfOffline: true` returns expired cache entries when the network is unavailable instead of throwing
  - Java: generates `ResolverBase`, `GraphLinkCacheEntry`, `GraphLinkTagEntry`, `GraphLinkPartialQuery` helper classes
  - Java: generates thread-safe cache helpers using `ReentrantLock` per tag
  - Java integration tests mirroring the Dart cache integration test suite

  ### Configuration
  - New `config.json` CLI-based configuration (alternative to `build.yaml`) — use with `dart run lib/generate.dart`
  - `clientConfig.java` block for Java-specific options (`packageName`, `immutableInputFields`, `immutableTypeFields`, etc.)

## 4.3.0 - 2026-03-31
  ### New features
  - New built-in GraphQL parser — replaces `petit_parser` dependency (removed)
  - Default type adapters for Dart client serializer
  - Default type adapters for Java client serializer
  - Enum initial/default values support
  - Spring Boot: schema mapping methods now support arguments

  ### Fixes & improvements
  - Code generation is now ~4x faster
  - Fixed FNV1a hash JS compatibility in Dart cache store
  - Internal unique-name refactor for more consistent generated class names
  - Updated Java server example


## 4.3.1 - 2026-04-04
  ### Fixes & improvements
  Fixes a bug immutableInputFields and immutableTypeFields for spring boot code generation.

## 4.4.0 - 2026-04-14
  ### New features
  - **Injectable HTTP client** — `DefaultGraphLinkWebSocketAdapter` now accepts an
    `HttpClient` (Java 11) or `OkHttpClient` (OkHttp) as a constructor argument,
    allowing you to bring your own pre-configured client (proxy, SSL, timeouts, etc.).
    The no-arg and headers-only constructors still work unchanged.

  - **`DefaultGraphLinkWebSocketAdapter` reconnects by default** — the Dart adapter's
    `reconnect` flag now defaults to `true`. Previously it defaulted to `false`,
    requiring an explicit opt-in to enable automatic reconnection after a disconnect.

  - **Safe generated variable names** — internal local variables emitted inside
    generated client methods are now prefixed/suffixed (`__gl_name__`) to avoid
    accidental collisions with user-defined argument names (e.g. a query argument
    named `query` or `response` no longer shadows the internal variable).

  - **MVC security context propagation** — new `useSpringSecurity: true` option in
    `config.json` (`clientConfig.java`). When enabled (MVC mode only), the generated
    controllers capture the `SecurityContext` before entering a `CompletableFuture`
    lambda and restore it on the worker thread, so Spring Security's authentication
    is available inside async service calls. Has no effect in reactive mode.

  - **Forward mappings** — when a type uses `@glSkipOnServer(mapTo: "ServerType")`,
    fields that exist verbatim on the server type (same name and structural type) are now
    auto-forwarded in the generated controller without creating a service method.
    Only fields absent from the server type, or explicitly annotated with `@glSkipOnServer`,
    still get a full `@SchemaMapping` + service delegation.

  - **Reactive Spring server** — new `reactive: true` option in `config.json` enables
    Spring WebFlux-style controller generation. Controllers return `Mono`/`Flux` types
    and file upload fields use `FilePart` instead of `MultipartFile`.

  - **File upload support** — GraphQL multipart upload spec is now supported across all
    three targets. Dart clients (http and Dio) receive a `GLUpload` type with a stream,
    length, filename and mime type. Java clients get the equivalent `GLUpload` class.
    Spring Boot controllers accept `MultipartFile` (MVC) or `FilePart` (reactive).

  - **Input mappings (`@glMapsTo` / `@glMapField`)** — annotate a GraphQL input type
    with `@glMapsTo(type: "GraphqlType")` to declare that it maps to an existing Java/Dart
    class. Use `@glMapField(to: "fieldName")` on individual fields to rename them during
    mapping. GraphLink validates all target types and field names at generation time and
    emits a mapping constructor/method on the generated input class.

  ### Fixes & improvements
  - Validation code calls wrapped in `CompletableFuture`
  - `@glSkipOnClient` / `@glSkipOnServer` applied to validations
  - Completable future support in Spring controllers
  - Optimized Spring service imports
  - Fixed Java input `toJson` call on client
  - Removed `@glArray` support
  - Fixed default Dart WebSocket adapter
  - Refactored GL mapping

## 4.4.1 - 2026-04-19
  ### Fixes
  - Fixed deserialization of query responses when the return type is an interface or union



## 4.5.0 - 2026-04-19
  ### New features
  - **TypeScript client code generation** — new `clientConfig.typescript` block in `config.json`
  - Generates typed client for queries, mutations, and subscriptions
  - HTTP adapter: `fetch` (default, works in Angular, React, Svelte, Vue) or `axios` (Node/Bun environments)
  - Optional RxJS observables mode (`observables: true`) as an alternative to promises
  - Generates a default WebSocket adapter for subscriptions (`generateDefaultWsAdapter: true`)
  - Nullable input fields are optional by default (`optionalNullableInputFields: true`)
  - Supports `generateAllFieldsFragments`, `autoGenerateQueries`, `operationNameAsParameter`, `immutableTypeFields`

  ### Improvements
  - Generated Dart files: version number now embedded in the file header comment
  - Generated GraphQL files: version number now embedded in the file header comment
  - `dart:math` import in generated Dart client only emitted when subscriptions are present

## 4.5.1 - 2026-04-21
  ### Fixes
  - Fixed `@glMapsTo` / `@glMapField`: `toXxx()` and `fromXxx()` now respect `@glSkipOnClient` / `@glSkipOnServer` — fields invisible to the target mode are no longer emitted as parameters or assignments, preventing compilation errors in generated code
  - Fixed `@glMapsTo` / `@glMapField` in Java: primitive `boolean` fields now correctly use `isXxx()` getters instead of `getXxx()` in both `toXxx()` and `fromXxx()` methods

## 4.5.2 - 2026-04-22
  ### Fixes
  - Fixed `@glMapsTo`: nested input fields whose type has no `@glMapsTo` directive are now correctly treated as required parameters instead of being silently auto-mapped
  - Fixed `@glMapsTo`: fields with different GraphQL tokens that serialize to the same target type (e.g. `String!` and `ID!`) are now correctly treated as compatible and auto-mapped
  - Fixed `@glMapsTo` in Java: `java.util.List` is now imported when `requiredParams` or `defaultParams` contain list types

## 4.5.3 - 2026-04-23
  ### Fixes
  - Fixed Dart/Java: interface getter declarations now correctly force nullable field types in server mode
  - Fixed Dart `@glMapsTo` `fromXxx()`: scalar non-list fields where the type field is nullable but the input field is non-null are now emitted as required parameters instead of being silently auto-mapped
  - Fixed Dart `@glMapsTo` `fromXxx()`: list fields whose nested `fromXxx()` requires extra parameters are now escalated to required parameters instead of generating an invalid inline `.map()` call
  - Fixed Dart `@glMapsTo` `fromXxx()`: nullable target type now emits a null-safety guard (`!= null ? … : null`) instead of an unconditional call
  - Fixed Dart client: `http_parser` import is now only emitted when upload mutations are present
  - Fixed Java: type field constructors, getters, and getter declarations now correctly force nullable types in server mode

## 4.5.4 - 2026-05-03

- Fix missing space between fields in dynamically built queries (Dart, Java, TypeScript clients)

## 4.6.1 - 2026-05-15
  ### Fixes
  - Fixed `@glMapsTo` Java: boxed `Boolean` fields now correctly use `getXxx()` accessors instead of `isXxx()` in generated `toXxx()` and `fromXxx()` methods

## 4.6.0 - 2026-05-14

### New features
- **Operation name in URL** — when `operationNameAsParameter: true` is set, the operation name is now appended as a query parameter in the HTTP request URL
- **YAML config support** — the config file can now be `.json`, `.yaml`, or `.yml`. All existing JSON configs continue to work unchanged.
- **Default config discovery** — the `-c` flag is now optional. When omitted, `glink` searches for `glink.json`, `glink.yaml`, or `glink.yml` starting from the current directory and walking up to the filesystem root.

### Fixes & improvements
- Fixed Dart client: subscription connection creation
- Fixed interface: duplicate `__typename` handling in switch statements
- Fixed interface: `@glSkipOnClient` correctly applied to interface implementors on the client
- Fixed `@glMapsTo` client mode: mapping methods and imports are now suppressed when the target type is not among the projected (generated) types, preventing broken type references in the client output
- Fixed `@glMapsTo` Dart & Java: nested non-list mapped input fields whose `fromXxx()` requires extra parameters are now correctly promoted to required parameters instead of generating an invalid auto-call
- Fixed `@glMapsTo` Java: `fromXxx()` primitive `boolean` target fields now correctly use `isXxx()` getters instead of `getXxx()`
- `toXxx()` and `fromXxx()` are no longer generated when the source or target instance would be entirely unused — an input whose mapped fields are all required parameters with nothing derivable from the target no longer emits a misleading method body

### Internal
- `MappingPlan` split into `ToMappingPlan` (forward direction) and `FromMappingPlan` (reverse direction) — all field-categorization logic is now fully encapsulated in the model; serializers are pure emitters with no resolution logic of their own


## 4.7.0 - 2026-05-25

### Breaking changes

- **`@glCache` `ttl` type changed from `Int` to `String`** — the `ttl` argument now accepts a human-readable duration string instead of a bare integer.

  **Migration:** replace every bare integer TTL with a quoted duration string:

  ```graphql
  # Before
  getVehicle(id: ID!): Vehicle! @glCache(ttl: 120, tags: ["vehicles"])

  # After
  getVehicle(id: ID!): Vehicle! @glCache(ttl: "2m", tags: ["vehicles"])
  ```

  Supported formats: `"<n>s"` (seconds), `"<n>m"` (minutes), `"<n>h"` (hours), `"<n>d"` (days), or a bare integer string `"300"` (treated as seconds). The generator emits a clear error if a bare unquoted integer is found.

  Update the directive declaration in your schema file to match:

  ```graphql
  # Before
  directive @glCache(ttl: Int!, ...) on ...

  # After
  directive @glCache(ttl: String!, ...) on ...
  ```

### New features

- **`@glCaptureErrors` directive** — opt a query or mutation into inline error handling. The generated method returns `{OperationName}FullResponse` with a nullable `data` field and a nullable `errors: List<GraphLinkError>` field instead of throwing on GraphQL errors. Supported in Dart, Java, and TypeScript.

  ```graphql
  type Query {
    getUser(id: ID!): User! @glCaptureErrors
  }
  ```

  Enable globally for all queries and mutations via config:

  ```json
  "clientConfig": { "dart": { "captureErrors": true } }
  ```

  Error responses are never written to the cache. Non-annotated operations are unaffected.

- **Flutter UI widget generation** — new `flutter` config block generates Flutter widgets for GraphQL types and inputs. Configurable options:
  - `generateTypes` (default `true`) — generate display widgets for output types
  - `generateInputs` (default `false`) — generate form widgets for input types
  - `typesToSkip` / `inputsToSkip` — exclude specific types from generation
  - `defaultGap` (default `16`) — spacing between field rows
  - `booleanWidget` — `switchWidget` (default), `checkbox`, or `tristate`
  - `nullableBooleanWidget` — `checkbox` (default) or `tristate`
  - `listWidget` — `chips` (default) or `checkboxes`
  - `defaultLabelPosition` — `floatingLabel` (default), `beside`, or `above`
  - `defaultFormLayout` — `column` (default) or `twoColumn`
  - `defaultRequiredIndicator` — `asterisk` (default), `none`, `requiredText`, or `optionalText`
  - `defaultStepperOrientation` — `vertical` (default) or `horizontal`
  - `defaultTypeLayout` / `defaultGroupLayout` — `labeledRow` (default), `listTile`, `listTileReversed`, or `expandable`
  - `defaultDatePattern`, `defaultDateFirstYear`, `defaultDateLastYear`, `defaultDateMode` (`dialog` or `inline`)
  - `defaultDebounceDuration` (default `300` ms) — debounce delay for text input fields

- **Barrel file generation** — Dart and TypeScript generators now emit a single barrel/index file that re-exports all generated enums, inputs, types, and interfaces. A single import is enough to access the entire generated layer.

- **`@glExpand` directive** — controls inline expansion depth for cyclic types in `_all_fields` fragment generation. When a cycle is detected, the generator inlines the cyclic type's fields up to `depth` levels instead of emitting an invalid recursive fragment spread. Default depth is `1`. Use `depth: 0` to omit the cyclic field entirely.

  ```graphql
  type Employee @glExpand(depth: 2) {
    id: ID!
    name: String!
    manager: Employee
  }
  ```

- **Exhaustive projection reuse** — when a query projects all fields of a type completely (recursively), the generator now reuses the base type name instead of generating a new projected type name. This reduces the number of generated classes and makes generated code easier to navigate.

- **`generateAllFieldsFragments` and `autoGenerateQueries` default to `true`** — these options no longer need to be explicitly set in `config.json`; they are enabled by default.

- **Incremental file writes** — the generator now hashes each output file's content before writing. Files whose content has not changed are skipped, making repeated generation and watch mode significantly faster on large schemas.

### Fixes

- Fixed Flutter input form widget generation (state management, date fields, companion handling)
- Fixed missing import for enum list labels in generated Flutter display widgets
- Improved parse error messages now include line and column numbers

### Documentation

- Site migrated to MkDocs — all documentation pages rebuilt with improved navigation and search
- New **AI Agents** documentation page covering GraphLink's LLM-friendly design
- Configuration, client, and server docs updated throughout

---
## 4.7.1 - 2026-05-26

### Fixes

- Fixed crash when a type's common interface is a projected interface
---

## 4.8.0 - 2026-06-09

### New features

- **Kotlin client code generation** — new `clientConfig.kotlin` block in `config.json`
  - Generates typed client for queries, mutations, and subscriptions
  - Data classes for types and inputs (configurable via `typeAsDataClass` / `inputAsDataClass`)
  - `toJson` / `fromJson` serialization using `kotlinx.serialization`
  - WebSocket adapter: `okhttp` (default) or `none`
  - Enums, interfaces, and union types fully supported
  - `@glMapsTo` / `@glMapField` mapping methods generated

- **JSpecify null-safety annotations for Java** — new `jspecify: true` option in `clientConfig.java` and `clientConfig.server`
  - Adds `@NonNull` / `@Nullable` from `org.jspecify.annotations` to all generated type, input, and interface fields
  - Respects `@glSkipOnClient` / `@glSkipOnServer` and server-mode forced nullability rules
  - Imports are only emitted when the option is enabled

- **Flutter display widget improvements**
  - Serializer split into focused sub-files: `flutter_types_layout_serializer.dart`, `flutter_types_companion_serializer.dart`, `flutter_types_value_renderer.dart`, `flutter_types_constants.dart`
  - New `labelStyle` config option (`bold` / `muted`) for companion label classes
  - Generated `{Type}Widget` now includes an **agent guide header** comment block listing every field, its Dart type, and how it is rendered — makes generated widgets easier to navigate with AI tools
  - New layout helpers: `toTableRow`, `toDataRow`, `toDataColumns`, `labeledTableRows`, `listTileItems`, `expandableItems`

- **Flutter input form enhancements**
  - Async validation state per field (`_<field>Validating`, `_<field>AsyncError`, `_<field>AsyncTimer`) with debounce support
  - Field keys (`GlobalKey<FormFieldState>`) generated for every validatable field — enables `_scrollToFirstError`
  - `isDirty` getter, `scrollToFirstError`, `updateErrorsNotifier`, and `scrollToField` helpers emitted automatically
  - `setSubmitting` propagated to nested sub-input forms (stepper child forms disabled together)
  - Optional `focusNodes` parameter when text fields are present
  - New `${Input}FieldIcons` companion class — pass a `Widget?` per text or dropdown field to render as `prefixIcon` in its `InputDecoration`
  - `TextFieldOptions` gains `prefixIcon` and `suffixIcon` fields — lower-priority icon slot overridden by `FieldIcons` at the field level; password-toggle always wins the suffix
  - New `{field}Avatar` callbacks on `${Input}Widgets` — `Widget? Function(T)?` per enum field and `Widget? Function(bool)?` per bool field; rendered as `ChoiceChip.avatar` in chip/radio rows

### Fixes

- Fixed barrel file to include generated client files (Dart and TypeScript)

## 5.0.0 - 2026-07-12

### Breaking changes

- **Server generation is strict by default** — every server-generated type and interface now enforces real schema nullability on its fields (getters/constructors/setters), instead of the previous always-nullable server model.

  **Migration:** if you relied on server-generated types being fully nullable, annotate them with the new `@glServerLenient` directive to restore the old per-type behavior. Combined with controllers now serializing responses via `toJson()` to `Map` (see below), a resolver can return a partially-populated `@glServerLenient` object with un-fetched fields left `null` — enough to satisfy selection-driven partial fetches without any dedicated projection type.

- **Generated identifiers are always normalized to the target language's casing convention** — field names, argument names, enum values, and type/input/interface/union/enum names are now unconditionally rewritten to canonical casing (e.g. lowerCamelCase fields for Dart/Java/Kotlin/TypeScript, SCREAMING_SNAKE enum values for Java/Kotlin, PascalCase enum values for TypeScript, PascalCase type names everywhere). This is not opt-in.

  **Migration:** if your schema's GraphQL names aren't already in canonical casing (e.g. `snake_case` fields, lowercase type names), regenerating will rename the corresponding generated fields/classes/methods. Review the diff after upgrading and update any application code that references generated identifiers directly.

- **Generated server controllers now return `Map`/`List<Map>` instead of typed objects** — Java Spring, Kotlin Spring, and Express/Apollo controllers serialize responses via `toJson()` at the controller boundary; service interfaces are unchanged. Any code depending on the old typed controller return type needs to be updated after regenerating.

- **Java Spring controllers bind input arguments as `Map<String, Object>`** — controller methods no longer receive Spring-bound typed input objects directly; they receive a raw map and convert it via the input's generated `fromJson`. This keeps keyword-renamed and normalized input fields correct on the wire, but any custom Jackson/Spring binding configuration relying on the previous direct-typed binding will need to be revisited.

- **Kotlin generated enum `fromJson` no longer returns null for unknown values** — signature changed from `fun fromJson(value: String?): T?` to `fun fromJson(value: String): T`; an unrecognized wire value now throws `IllegalArgumentException` instead of returning null.

- **Field-level arguments are no longer silently dropped** — arguments on nested (non-root) fields (e.g. `lastArticles(limit: Int!)`) are now detected wherever the field is selected (explicit query, fragment, or auto-generated all-fields projection) and turned into operation variables / method parameters. Regenerated client methods for existing operations that select such fields gain new parameters. To keep generated method signatures from exploding on schemas with many field-level arguments, these propagated arguments are automatically grouped into a single synthesized `<Operation>FieldArgs` input object rather than appended as a flat parameter list — see `autoGenerateQueriesArgumentLimit` below for schemas where even that isn't enough.

- **Cyclic types are always forced nullable, not just under `@glExpand`** — fields participating in a dependency cycle between types are now unconditionally nullable in generated types (default-on SCC-based cycle detection), rather than only when explicitly bounded by `@glExpand(depth: …)`. Code that force-unwraps such fields (`!` in Dart/Kotlin, non-null assumptions in Java/TS) may need updating after regeneration.

- **Auto-generated query variable names changed** — auto-generated operation variable names are now `$<fieldName><ArgName>` instead of bare `$<argName>`, to avoid collisions across fields and fragments (with further type-suffix disambiguation when the same field+arg name resolves to different types across the schema). This changes the wire-level `.graphql` query strings emitted for auto-generated operations; regenerated output will differ even though behavior is equivalent.

- **`toJson`/`fromJson` generation is now mandatory** — every language serializer (Dart, Java, Kotlin, TypeScript) previously accepted a `generateJsonMethods` flag that could suppress serialization methods on types, inputs, and interfaces. That flag has been removed: `toJson`/`fromJson` are now always generated, on both client and server, since identifier normalization and reserved-keyword renaming mean a field's generated identifier can differ from its wire name — code that reads/writes generated objects without going through `toJson`/`fromJson` can no longer assume the two match.

- **`generateTypes` / `generateInputs` removed from `serverConfig.spring` and `serverConfig.kotlinSpring`** — types, inputs, interfaces, and enums are now always generated for both the Java and Kotlin Spring server targets. `generateControllers` and `generateRepositories` remain and are now correctly honored by the Java target as well (previously only the Kotlin target respected them; Java silently generated controllers and repositories regardless of these settings). **Migration:** remove `generateTypes`/`generateInputs` from your `serverConfig.spring`/`serverConfig.kotlinSpring` config — they are now ignored if left in place — and double check `generateControllers`/`generateRepositories` reflect what you actually want, since Java now enforces them.

### New features

- **`@glInjectContext` directive** — per-field opt-in to inject the request context into a single resolver/service method (Spring `GraphQLContext`, Apollo `context: GraphLinkContext`), without turning it on globally. OR'd with the global `injectContext` config. For Apollo/Express, the `context` parameter is now injected **only** when `@glInjectContext` is present or `injectContext: true` is set (new `serverConfig.expressApollo.injectContext` option) — matching the Spring targets — instead of being passed to every resolver unconditionally.

- **Kotlin Spring Boot server generation** — new `serverConfig.kotlinSpring` block generates Kotlin data-class types/inputs/enums, services, controllers, and repositories, mirroring the existing Java Spring server target. `typeAsDataClass`/`inputAsDataClass` control data-class vs. open-class generation; `blockingServices` (default `true`) wraps service calls in `withContext(Dispatchers.IO)`, or set to `false` for a coroutine-native service layer.

- **Reactive Java client generation** — new `asyncStyle` option in `clientConfig.java`: `blocking` (default, unchanged), `reactor`, `rxjava3`, or `mutiny`. Reactive styles wrap query/mutation results in the library's deferred-single type (`Mono`/`Single`/`Uni`) and subscriptions in the deferred-many type (`Flux`/`Observable`/`Multi`). `reactiveHttpClient` selects the default adapter's transport: `jdk` (`HttpClient.sendAsync`, works with every reactive style, no extra dependency) or `webclient` (Spring WebClient, Reactor only). File upload support was also added for the Java client in this pass.

- **`unknownScalarType` config option** — fallback target-language type for any custom GraphQL scalar not covered by `typeMappings` or `@glExternal`. Without it, an unmapped `scalar UserId` is emitted verbatim as `UserId`; set it to e.g. `"String"` (Dart), `"string"` (TypeScript), or `"Object"` (Java) to map all such scalars uniformly.

  ```json
  "typeMappings": { "ID": "String" },
  "unknownScalarType": "String"
  ```

- **Reserved-keyword-safe generated identifiers** — a GraphQL field, argument, enum value, or input field named after a target-language keyword (e.g. `default`, `return`, `object`) now gets a sanitized generated identifier (`default_`, with numeric suffixing on further collisions) while the wire/GraphQL name is preserved; applied consistently across fields, arguments, enum values, resolver parameters, `@glMapsTo` mappings, and Spring controller/service signatures for Dart, Java, Kotlin, and TypeScript. Fields whose GraphQL name starts with a leading underscore also get a safe generated name where the target language disallows or discourages it.

- **`@glExpand` cyclic-projection nullability, decoupled from opt-in usage** — see the corresponding entry under Breaking changes; SCC-based cycle detection now runs by default instead of only inside explicit `@glExpand(depth: …)` annotations.

- **Bodyless type/interface/input definitions** — a type/interface/input can now be declared with no body (`type Query { }`) as long as a later `extend` block supplies its fields, with a validation error if it's never extended. Useful for schemas split across multiple files where the root type is declared in one file and extended in others.

- **Client-side default values** — GraphQL `= value` defaults on input fields and query/mutation arguments are now emitted as real defaults/params in generated Dart, Java, Kotlin, and TypeScript code (previously parsed but silently dropped). Dart constructors become `const` where possible. The generated `.graphqls` schema output now also preserves the `= value`.

- **`@deprecated` directive support in generated code** — fields and enum values marked `@deprecated(reason: "...")` now emit the target language's native deprecation annotation (`@Deprecated` in Dart/Java/Kotlin, `@deprecated` JSDoc in TypeScript) with the reason carried through.

- **`autoGenerateQueriesFor` config option** — restrict auto-generated queries/mutations/subscriptions to an explicit allow-list per operation type, instead of auto-generating one for every root field:

  ```json
  "clientConfig": {
    "dart": {
      "autoGenerateQueriesFor": {
        "queries": ["getUser", "listOrders"],
        "mutations": ["createOrder"]
      }
    }
  }
  ```

- **`maxFragmentBodySize` config option** (default `8192`) — auto-generated `_all_fields` fragments whose serialized body exceeds this size (and any auto-generated operations depending on them) are skipped with a warning instead of emitting an oversized fragment; hand-written operations are unaffected. Set to `null` to disable the cap. Targets very large schemas (e.g. Shopify, GitHub, GitLab) where fragment bodies can reach tens of kilobytes.

- **`autoGenerateQueriesArgumentLimit` config option** (default `200`) — caps the number of propagated field arguments an auto-generated operation may accumulate before it's skipped with a warning; works alongside the automatic `<Operation>FieldArgs` grouping (see Breaking changes) as a last-resort safety valve for schemas with pathological argument counts.

- **TypeScript `toJson`/`fromJson` generation** — TypeScript types, inputs, enums, and interfaces now get generated `toJson`/`fromJson` functions bridging wire names and normalized code names (mirroring the existing Dart/Java/Kotlin behavior), and the TypeScript client decodes responses through generated `fromJson` instead of raw type casts. TypeScript interfaces implementing a union also emit a `readonly __typename: 'TypeName'` discriminant field plus a union-level `toJson()` that switches on `__typename`, completing proper discriminated-union (de)serialization.

- **Only-used fragments are emitted** — generated clients now include only the fragments actually referenced (directly or transitively) by at least one query, mutation, or subscription, shrinking generated fragment maps on large schemas.

- **Slimmer generated client code for non-cached queries** — operations with no `@glCache`-tagged fields now go through a simplified, smaller code path instead of the full partial-caching machinery, reducing generated client size; shared resolver helpers were also factored out across Dart/Java/Kotlin/TypeScript client serializers to cut duplicated boilerplate.

- **Multi-arch Docker release images** — the published `glink` Docker image is now built and released for multiple architectures.

- **`@glIntercept` directive** — generic pre-execution interceptor for server targets, giving Apollo/Express the same "authorization runs before the service method" guarantee Spring Boot gets from AOP. Annotate a field or an `extend type ... @glIntercept(tag: "...")` block; intercepted operations call a single generated `GlInterceptor.runBefore(tag, operation, args, context)` before dispatching to the service — throwing denies the call, returning normally proceeds. Object-level `@glIntercept` scopes only to the fields declared in that block, not the fully-merged type. Server-only: the same schema still builds cleanly in client mode, where the directive is silently ignored (no interceptor enum/interface/call site emitted). Supported on Express/Apollo (TypeScript), Java Spring, and Kotlin Spring.

### Fixes & improvements

- Fixed several field-level-argument propagation and cache-scoping bugs: dropped field args in partial/divided-query variable declarations, and incorrect per-query-element variable scoping.
- Fixed the default WebSocket subprotocol negotiation on the Dart/Java/Kotlin adapters and the TypeScript server/client (now consistently `graphql-transport-ws`); the TS adapter also reconnects on socket error, not just close.
- Fixed a parser crash on description strings attached to a directive/field argument.
- GraphQL spec-compliance fixes in the lexer/parser: optional leading `|`/`&` in directive-location, union-member, and `implements` lists; `extend` without a `{ }` body; `"""` inside block strings no longer prematurely terminates the string.
- Fixed a stack overflow in cyclic-fragment expansion for long non-cyclic dependency chains, and an out-of-memory issue in the large-schema fragment pipeline.
- Fixed `fromJson` dispatch when an interface extends another interface — sub-interfaces are no longer emitted as bogus concrete `case` branches.
- Fixed exponential-time field-argument-variable propagation over shared fragment graphs via memoization (large measured speedup on synthetic large-schema benchmarks); added a fast path for exhaustive projection registration on interfaces/unions.
- Fixed auto-generated response wrapper type names (`<Field>Response`) colliding with a user-declared type of the same name — falls back deterministically to `<Field><Operation>` and then a numeric suffix only on collision.
- Fixed a collision between a query and a mutation sharing the same field name.
- Fixed union "common fields" validation incorrectly accepting/rejecting fields with mismatched types across union members.
- Fixed Java interface list fields to use covariant wildcards (`List<? extends T>`) only where a server implementor actually narrows the element type, and only in server mode — client-generated list fields stay unwildcarded for ergonomic caller-side types.
- Fixed multiline and otherwise special-character `@deprecated(reason: "...")` strings producing invalid generated syntax.
- Fixed a null-default leak when merging field arguments.
- Fixed a duplicate TypeScript enum value emitted for deprecated enum members.
- Fixed a TypeScript self-import in generated import dependency resolution.
- Fixed unescaped quotes in generated Java query strings.
- Fixed an unqualified enum member reference in generated Dart/Kotlin `fromJson`.
- Fixed several identifier-normalization/keyword-safe-naming ordering bugs affecting auto-generated query codenames, and `hasQueries`/type-emission bookkeeping around fragments skipped by `maxFragmentBodySize`.
- Fixed Kotlin/Java `toJson`/`fromJson` for enums to always use explicit wire-name mapping instead of `.name`/`valueOf`, since normalization can make code names diverge from wire names even without a keyword collision.
- Fixed a TypeScript default-argument bug where a non-null-typed argument with a default value could be `undefined` at runtime and bypass the default via unguarded nullish coalescing.
- Fixed the generated Dart barrel file emitting duplicate export lines.
- Fixed a missing space between `implements ...` and the opening brace in generated Java interfaces.
- Fixed Java/Kotlin Spring controllers emitting `getXxx()` for primitive `boolean` fields instead of the correct `isXxx()` getter.
- Fixed TypeScript/Express server generator parity gaps against the Java/Kotlin targets and hardened the associated integration tests.
- Fixed `@glServerLenient` being applied after schema mappings instead of before, which could leave mapped fields incorrectly non-nullable.
- Fixed Express/Apollo generated resolvers to scope DataLoaders per-request instead of sharing them across requests, preventing stale/cross-request cache leaks.

## 5.1.0 - 2026-08-08

### New features

- **Swift client code generation** — new `clientConfig.swift` block in `config.json` generates a fully typed Swift client (types, inputs, enums, interfaces/unions as `struct`/`protocol`, plus the operation-independent and per-operation runtime) with zero third-party dependencies:
  - `async`/`await` throughout; queries, mutations, and uploads are `async throws`, subscriptions return an `AsyncThrowingStream`
  - Default WebSocket adapter (`wsAdapter: "urlsession"`, or `"none"` to emit only the adapter typealias) built on `URLSessionWebSocketTask` — no dependency, works on Apple platforms and Linux (swift-corelibs-foundation)
  - Default multipart upload adapter (`DefaultGraphLinkURLSessionMultipartAdapter`) and a `GLUpload` type for file upload mutations
  - `actor`-based `InMemoryGraphLinkCacheStore` implementing `GraphLinkCacheStore` for `@glCache`/`@glCacheInvalidate` support, mirroring the Kotlin client's cache shape
  - `@glCaptureErrors` support (`captureErrors` config option or per-field directive)
  - `toJson`/`fromJson` generated on every type, input, enum, and interface, matching the mandatory-serialization behavior introduced for the other targets in v5.0.0
  - `immutableTypeFields` (default `true`), `autoGenerateQueriesFor`, `maxFragmentBodySize`, and `autoGenerateQueriesArgumentLimit` all supported, same as the Kotlin/TypeScript/Java client configs
  - New `integration_tests/swift_client_tests/` and `swift_client_tests_real/` suites covering caching, cycles, enums, error capture, inputs, lists, nullability, query strings, scalars, subscriptions, and uploads

### Fixes

- Fixed a crash when merging structurally-identical projected interfaces derived from different original interfaces (e.g. two queries each selecting the exact same field subset off a base interface and one of its sub-interfaces) — the merge re-added a directive already present on the shared field and threw "Directive already exists" instead of treating it as a no-op.

### Internal

- Java, Kotlin, TypeScript, and Express/Apollo client/server serializers reworked to build their generated code through the shared `*CodeGenUtils` block builders instead of hand-formatted string templates, for consistency with the new Swift serializer.
- Removed dead payload-handling code duplicated between the Kotlin and Swift client constants.
- Refactored the Java client's reactive type wrapper (`JavaReactiveFlavor`) and added a `java_reactive_client` suite to the server integration test matrix.
- Release workflow now builds each platform artifact (Linux x86_64/arm64, Windows, macOS x86_64/arm64) as an independent job instead of one shared matrix.

## 5.1.1 - 2026-09-09

### Fixes

- Fixed `@glSkipOnClient` on a whole type/interface/input/enum not being stripped from the client pipeline — only individually-marked fields/enum values were being removed before. Whole skipped definitions (and their interface implementation links) are now removed as well, and a field/argument/input that still references a skipped definition now raises a clear parse error instead of leaking it into generated client code.
- Fixed the Flutter `noUi` types serializer not honoring `@glSkipOnClient` on a whole type, so a client-skipped type could still be emitted as a Flutter UI type.
- Fixed generated Flutter input `List` fields with hidden defaults being typed/serialized incorrectly instead of `List<T>?`.

## 5.1.2 - 2026-09-14

### Fixes

- Fixed Java Spring controllers throwing `NullPointerException` when a nullable list-of-input argument (e.g. `items: [ItemInput!]`) is omitted by the client — the generated `fromJson` conversion now null-guards the list before calling `.stream()`, matching the null-safety already present for scalar/single-input nullable arguments (and already correct in the Kotlin/TypeScript server targets).

## 5.2.0 - 2026-09-24

### New features

- **Flutter: non-deprecated widget APIs via `flutter.sdkVersion`** — new `sdkVersion` option in the `flutter` config block (e.g. `"3.47.5"`) selects which Flutter APIs the generated widgets use. From `3.35` on, generated input forms emit `RadioGroup<T>` around their radio tiles instead of the deprecated `RadioListTile.groupValue` / `onChanged` (per-tile disabling moves to `enabled:`), and `DropdownButtonFormField(initialValue:)` instead of the deprecated `value:`. This removes the deprecation warnings generated forms produced on recent Flutter SDKs. When unset, the pre-3.35 API is generated, so existing projects see no change. Quote the value in YAML (`sdkVersion: "3.10"`): an unquoted `3.10` is read as the number `3.1`. A malformed value fails generation with a clear error.

  ```json
  "flutter": { "generateInputs": true, "sdkVersion": "3.47.5" }
  ```

- **Flutter: `designLibrary` option for the standalone Material/Cupertino packages** — new `designLibrary` option in the `flutter` config block: `flutter` (default) keeps `package:flutter/material.dart` and `package:flutter/cupertino.dart`; `standalone` makes generated files import `package:material_ui/material_ui.dart` and `package:cupertino_ui/cupertino_ui.dart` (Flutter 3.47+; add both packages to your `pubspec.yaml`). It must match the library your app uses, since generated types such as `TextFieldOptions` expose Material types.

- **Flutter: clear (X) button on generated text fields** — new `flutter.defaultClearButton` option (default `false`) and a per-field `TextFieldOptions.clearButton` (`bool?`, set through the form's `TextConfig`; `null` falls back to the default). The button appears on `String`, `int`, `double` and dialog-mode date text fields while the field is enabled and non-empty, and clearing a required field lets normal validation block submission. It is replaced by the spinner during async validation, never shown on password fields, and sits next to a date field's calendar button or a custom `suffixIcon`. Tooltip text comes from the new `FormStrings.clear` (default `"Clear"`).

### Improvements

- Generated Flutter `boolean_labels.dart` now imports `package:flutter/widgets.dart` instead of Material, and `date_input_config.dart` no longer emits an unused Material import. Regenerating changes these two files even with the default config.
- Generated dialog-mode date fields now honor the field's `TextConfig` entry for `prefixIcon` and `decoration` (previously ignored); `FieldIcons` and the calendar button keep precedence.
- Generated `GraphLinkQueries` / `GraphLinkMutations` constructors with nothing to initialize now end in `;` instead of an empty `{}` block (`GraphLinkSubscriptions` keeps its block). `createConstructor` treats an empty statement list like no statements.

### Internal

- New `FlutterApi` (`serializers/flutter_api.dart`) centralizes the Flutter SDK-version feature gates and the Material/Cupertino import paths; the four radio sites (enum, nullable bool, non-null bool, select) now share one `FlutterInputsRadioBinding` instead of four hand-written `RadioListTile` blocks.

## 5.3.0 - 2026-09-28

### Breaking changes

- **Flutter input forms: `${Input}Values` overrides for text, enum and bool fields now receive the field label** — the builder signature changed from `InputFormWidget<T> Function(Key)?` to `InputFormWidget<T> Function(Key, Widget label)?`. Previously an override replaced the whole generated row, so the required indicator (`*`) and the info tooltip were silently lost. `label` is the same combined widget the default row uses (required indicator plus info icon); place it wherever you want, or ignore it. List and nested-input fields keep the `Function(Key)` signature.

  **Migration:** update your override callbacks.

  ```dart
  // Before
  values: PersonValues(name: (key) => MyNameField(key: key))

  // After
  values: PersonValues(name: (key, label) => MyNameField(key: key, label: label))
  ```

### New features

- **Flutter: replace a whole nested-input form (stepper step) via `${Input}Values`** — nested input fields can now be overridden with any `InputFormWidget<Child> Function(Key)`, in both the stepper layout and the `column`/`twoColumn` layouts. The custom widget's `InputFormState<Child>` is driven by the parent form exactly like a generated child form (`read`, `validate`, `reset`, `isDirty`, `setSubmitting`). Step titles/subtitles still come from `${Input}StepConfig`.

## 5.4.0 - 2026-10-15

### New features

- **`--debounce <ms>` CLI flag for watch mode** — `glink -w` now waits until schema changes have settled for `--debounce` milliseconds (default `500`) before regenerating, so a burst of saves, or replacing a whole directory of `.gql` files (`rm -rf` + `cp -r`), triggers a single run instead of one per detected change. Must be a non-negative integer.

### Fixes & improvements

- Fixed watch mode exiting when a `schemaPaths` glob momentarily matches nothing (e.g. while files are being replaced). It now reports the error and keeps watching, regenerating once the files reappear. Outside watch mode the behavior is unchanged (exit code 1).
- Watch mode no longer starts a new generation while one is still running; changes that arrive mid-run are collapsed into a single follow-up run. All files changed in one poll are now picked up together.
- Fixed generated files not being recreated in watch mode when they were deleted from disk after a previous generation in the same process: the incremental-write cache now also checks that the file still exists.

### Documentation

- `--debounce` documented in the CLI flags reference, the getting-started watch-mode section, `--help`, and the LLM context headers.

## 5.4.1 - 2026-10-26

### Fixes

- Fixed Java Spring controllers calling the service method twice when the result is nullable (once for the null check, once for `.toJson()`). The result is now stored in a local variable and the type is imported in the controller.

## 5.5.0 - 2026-10-29

### New features

- **Flutter: draft persistence for generated input forms** — new `flutter.persistDrafts` option (default `false`). When enabled, every generated form gets optional `draftStore` and `draftId` parameters, so a user who fills in part of a form and leaves finds their progress when they come back. Storage is up to you: implement the generated `FormDraftStore` interface (`read` / `write` / `delete` by key, all async) over SharedPreferences, secure storage, a file, or your backend. GraphLink adds no dependency.
  - Drafts are saved as JSON under `graphlink_generated_form_<InputName>` (suffixed with `:<draftId>` when given), a short debounce after each change, and flushed when the form is disposed, so leaving right after typing still saves. `<Input>Form.draftKeyFor(id)` returns the key.
  - The form is disabled until its saved draft is restored, and `read()` throws while restoring. A missing, unreadable or failing store never leaves the form disabled.
  - Password-like fields are never saved. A draft saved by a different version of the input (fields added, removed or retyped) is discarded.
  - Nested input forms save their own drafts under the path-derived id `<parentId>.<field>`.
  - A full `reset()` deletes the draft. After a successful submit, delete it yourself with `store.delete(MyInputForm.draftKeyFor(id))`.
  - Fields replaced through `${Input}Values` are saved through their `read()` and restored through the new `InputFormState.restore(T value)`, a no-op by default that your widget can override. This hook is generated only when `persistDrafts` is on.

  ```json
  "flutter": { "generateInputs": true, "persistDrafts": true }
  ```

  With the option off, generated output is unchanged.

## 5.6.0 - 2026-11-01

### New features

- **Persisted queries (APQ)** — new `persistedQueries` option (`false` | `"apq"`, default `false`) on every client language (Dart, Java including Reactor / RxJava3 / Mutiny, Kotlin, TypeScript, Swift). Long operations are sent as a SHA-256 hash with no query text. On `PersistedQueryNotFound` the client retries once with the text and the same hash, which makes the server register the query. The wire format is the Apollo APQ protocol. See the new [Persisted Queries](https://graphlink.dev/persisted-queries.html) page.
  - The hash is computed at runtime over the exact string that is sent (fragments and `@glCache` partial-query merges included), with a dependency-free SHA-256 generated into each client.
  - Operations shorter than about 144 characters are sent normally, since the hash payload would be bigger. Queries and mutations both use it; subscriptions and uploads are unchanged.
  - Retries are strict: only `PersistedQueryNotFound` triggers the full-query request, never timeouts or 5xx responses. `PersistedQueryNotSupported` makes the client send full queries for the rest of its life.
  - New `persistedQueriesUseGet` option (requires `persistedQueries: "apq"`) sends hash-only queries over GET through a separate `getAdapter`. The registering retry and every mutation use POST. A server that refuses GET (405) makes the adapter throw the new `GraphLinkGetNotSupported`; the client re-sends by POST and remembers.
  - **Behaviour change when enabled:** the POST adapter receives payloads without a `query` field for persisted operations. Adapters that forward the body as-is keep working. With `persistedQueriesUseGet`, the client constructors take a `getAdapter` right after `adapter` (the `withHttp`-style convenience constructors wire it for you).
  - The server has to implement APQ. Apollo Server does; Spring for GraphQL needs a `WebGraphQlInterceptor` (and a GET filter for `persistedQueriesUseGet`). Bound the server-side cache.
  - With the option off, generated output is unchanged.

- **Client enums tolerate unknown values** — new `strictEnums` option (default `false`) on every client language. Adding a value to a server enum used to make already-shipped clients throw while decoding the response. Now each generated client enum gets an `unknownValue__` member and `fromJson` returns it for any value the schema did not declare. Encoding it back throws (Dart, Java, Kotlin, TypeScript); Swift's `toJson()` is non-throwing everywhere, so the fallback encodes as the literal string `unknownValue__` and is sent; the server then rejects it as an invalid enum value. An enum that already declares `unknownValue__` gets the fallback `unknownValue__2` (then `3`, …), and generator-internal enums never get one. Server mode is unchanged and always strict.
  - **Behaviour change:** client enums gain one member, so exhaustive `switch`/`when` over a generated enum needs a branch for it. Set `"strictEnums": true` to keep the previous output.

- **Literal arguments in custom queries** — `query findUser0 { findById(id: "0") { id } }` used to fail with `Could not find argument "0"`, because every argument value was looked up as a declared variable. Only `$name` values are variable references now; anything else is a literal, sent as written and not turned into a method parameter. Literals and variables can be mixed.
  - Literals are checked against the field's declared argument type at generation time: undeclared argument names, wrong scalar kinds, undeclared enum values, unknown or missing input-object fields, and `null` for non-null types are all parse errors.
  - **Behaviour change:** the same checks now apply to `= value` defaults on input fields and arguments. Defaults like `Int = "x"` or `Status = BOGUS` were accepted before and are now rejected. Custom scalars are not checked.

### Fixes

- Dart: the generated enum `toJson` no longer has an unreachable `break;` after `throw`.
- Java: the Spring WebClient multipart adapter imported `MultipartBodyBuilder` from the wrong package, so generated Java reactive clients with file uploads did not compile.
- Java reactive (Mutiny): `flatMap` now generates `chain`, as Mutiny's API requires.

## 6.0.0 - 2026-11-04

### New features

- **Scalar codecs** — a `typeMappings` entry can now be an object, `{"type": "Decimal", "import": "package:decimal/decimal.dart", "fromJson": "Decimal.parse({} as String)", "toJson": "{}.toString()"}`, so a custom scalar (`DateTime`, `Money`, ...) is converted when it is decoded and encoded, in fields, list elements, input fields and operation arguments. `{}` is the value; `import` is a string or a list and lands in every generated file that uses the scalar. A string value is still a plain type alias. Either side may be declared alone, and generation fails with a clear message when the schema uses a scalar on a side the codec does not cover (write `"toJson": "{}"` to pass a value through on purpose) and when a codec scalar has a default value.
- **`jsonType` for Swift scalar codecs** — a `typeMappings` object may declare `"jsonType": "String" | "Int" | "Double" | "Bool" | "Map" | "List"`. The Swift generator then reads the field through the checked `gl*` helper and passes a value of that type to `fromJson`, so a template no longer needs `as!` and a `null` or wrong-typed value throws a `GraphLinkDecodeError` instead of trapping. Omit it and the template receives an untyped value, as before. The other targets ignore the key for now.
- **`jsonType` for Go scalar codecs** — the `jsonType` key (see the Swift entry) is now read by the Go generator. The field is read with a checked reader (`glString`, `glInt`, `glFloat64`, `glBool`, `glMapAny`, `glListAny`) and the template receives a typed value, so `fromJson` needs no `{}.(string)` assertion, and a `null` or wrong-typed value is returned as an error instead of panicking. Omit it and the template receives an `any`, as before.
- **`jsonType` for TypeScript and Python scalar codecs** — the `jsonType` key is now read by the TypeScript and Python generators. TypeScript checks the field with `GraphLinkJson.expectString` / `expectInteger` / `expectNumber` / `expectBoolean` / `expectObject` / `expectArray` (the last two are new in `graph-link-json.ts`), so `fromJson` needs no `as` cast that is erased at run time. Python gets a new generated `client/graph_link_json.py` (`expect_str`, `expect_int`, `expect_float`, `expect_bool`, `expect_dict`, `expect_list`, each raising a `TypeError` that names the field). A `null`, missing or wrong-typed value fails and the template never runs; nullable fields keep `null`/`None`. Omit it and the template receives the untyped value, as before.
- **`jsonType` for Dart, Java and Kotlin scalar codecs** — the `jsonType` key is now read by the last three client generators, so every client supports it. Dart casts to `String`/`int`/`num`/`bool`/`Map<String, dynamic>`/`List<dynamic>`; Java and Kotlin cast to the boxed type, convert `Int` exactly to a `long`/`Long` (`BigDecimal.longValueExact`) and `Double` to `double`/`Double`, and Java rejects `null` for a non-null codec. The template no longer needs its own cast. Omit it and the template receives the untyped value, as before.
- **Go client** — new `clientConfig.go` target. Types, inputs and enums are plain structs and string types with `json` tags, generated into one flat package (`packageName`); nullable scalars, enums and objects are pointers, interfaces and unions are Go interfaces decoded from `__typename`, and inputs with schema defaults get a `New<Input>()` constructor. The client is `context`-aware: every operation returns `(value, error)` (a `*GraphLinkException` for GraphQL errors), optional and defaulted arguments go in a trailing `<Operation>Options` struct, subscriptions are channels of `GraphLinkEvent[T]`, and the transport is an injectable function. Includes `@glCache` with tag invalidation and `staleIfOffline`, file uploads with exact progress reporting, `@glCaptureErrors`, and persisted queries (APQ, optional GET) with the same wire behaviour as the other clients. Default `net/http` adapter and `coder/websocket` subscription adapter with auto-reconnect (`httpAdapter` / `wsAdapter`: `"none"` to bring your own; with `wsAdapter: "none"` the package imports only the standard library). Requires Go 1.22+.
- **Python client** — new `clientConfig.python` target. Types, inputs, interfaces/unions and enums are pydantic v2 models (snake_case fields keeping the wire name as alias, `to_json` / `from_json`, `__typename` dispatch for interfaces and unions, tolerant enums). The client is `asyncio`-based: queries and mutations are `async` methods with keyword-only arguments, subscriptions are `AsyncIterator`s, and the transport is an injectable `async` adapter. Includes `@glCache` with tag invalidation and `staleIfOffline`, file uploads, `@glCaptureErrors`, and persisted queries (APQ, optional GET) with the same wire behaviour as the other clients. Default `httpx` HTTP adapter and `websockets` subscription adapter with auto-reconnect (`httpAdapter` / `wsAdapter`: `"none"` to bring your own). Requires pydantic >= 2.10.
- **REST operations (Dart client)** — fields of `Query` and `Mutation` annotated with `@glRest` are served over HTTP/JSON instead of GraphQL, from the same schema and through the same generated client (`client.queries.product(...)`, `client.mutations.createProduct(...)`). Adoption path from REST to GraphQL: flip a field by removing the directive. Arguments get explicit roles (`@glRestPath`, `@glRestParam`, `@glRestHeader`, `@glRestBody`, `@glRestField`, `@glRestPart`); input objects spread or nest into query strings, headers, forms and multipart; `@glRestPrefix` shares a path and method across a block; responses can be JSON, text (`response: TEXT`), `Void` (`scalar Void @glVoid`) or a streamed `Download` (`scalar Download @glDownload`); interfaces and unions decode through `@glRestDiscriminator`. `@glCache`, `@glNoCache` and `@glCacheInvalidate` work on REST and share the cache and tag space with GraphQL operations; a non-2xx status raises `RestError`. The transport is one injectable function (`Future<RestResponse> Function(RestRequest)`) with generated `package:http` and Dio adapters (`restHttpAdapter`, `queryListStyle`, `formNesting`). See `rest-client-specs.md`.
- **REST operations (Java client)** — `@glRest*` operations are generated for the Java client, blocking and reactive (`asyncStyle`: Reactor `Mono`, RxJava 3 `Single`/`Maybe`/`Completable`, Mutiny `Uni`): `GraphLinkRestUtils` and the `RestRequest` / `RestResponse` / `RestError` / `GLDownload` runtime types, `GraphLinkRestResolver`, a JDK `HttpClient` `DefaultGraphLinkRestAdapter` (`restHttpAdapter`, `queryListStyle`, `formNesting`; `"none"` to bring your own `GLRestAdapter`), discriminated interface/union decoding and named missing-field errors. Operations that upload or download get overloads with a progress callback. See [REST operations](rest-client.md#java).
- **REST operations (TypeScript client)** — `@glRest*` operations are generated for the TypeScript client too: `graph-link-rest.ts` (runtime types, helpers), `GraphLinkRestResolver`, fetch and axios adapters (`restHttpAdapter`, `queryListStyle`, `formNesting`), discriminated interface/union decoding and named missing-field errors. See [REST operations](rest-client.md#typescript).
- **REST operations (Kotlin client)** — `@glRest*` operations are generated for the Kotlin client: `GraphLinkRest.kt` (runtime types, helpers), `GraphLinkRestResolver`, an OkHttp `DefaultGraphLinkRestAdapter` (`restHttpAdapter`, `queryListStyle`, `formNesting`), discriminated interface/union decoding and named missing-field errors. See [REST operations](rest-client.md#kotlin).
- **REST operations (Python client)** — `@glRest*` operations are generated for the Python client: `graph_link_rest.py` (runtime types, helpers), `GraphLinkRestResolver`, an httpx `GraphLinkRestHttpxAdapter` (`restHttpAdapter`, `queryListStyle`, `formNesting`), discriminated interface/union decoding through the pydantic dispatch validator. See [REST operations](rest-client.md#python).
- **REST operations (Swift client)** — `@glRest*` operations are generated for the Swift client: `GraphLinkRest.swift` (runtime types, helpers, `RestDecode`), `GraphLinkRestResolver`, a URLSession `DefaultGraphLinkRestAdapter` (`restHttpAdapter`, `queryListStyle`, `formNesting`), and discriminated interface/union dispatch through the regular `fromJson`. See [REST operations](rest-client.md#swift).
- **REST operations (Go client)** — `@glRest*` operations are generated for the Go client: `graph_link_rest.go` (runtime types, ordered value collection), `GraphLinkRestResolver`, a `net/http` `GraphLinkRestHttpAdapter` (`restHttpAdapter`, `queryListStyle`, `formNesting`), per-operation `Options` structs, discriminated interface/union decoding and `UnmarshalJSON` required-field errors. See [REST operations](rest-client.md#go).
- **REST operations (Java, WebClient)** — with `reactiveHttpClient: "webclient"` the generated `DefaultGraphLinkRestAdapter` now uses Spring `WebClient` (it used to be the JDK `HttpClient` whatever the setting). Uploads and downloads stream, redirects are followed, `gzip`/`deflate` responses are decoded, and non-2xx responses reach the client as `RestError`.
- **`@glRestNullable`** — a REST operation marked `@glRestNullable` decodes into a generated copy of its response type (`Product` gives `ProductRest`) in which every field is nullable, so an API that omits fields or sends `null` for fields the schema declares non-null no longer fails the call. The copy is deep and includes the members of interfaces and unions, whose discriminator keeps the original wire values. List elements follow the schema. GraphQL operations and operations without the directive keep the original type. The suffix is the new top-level option `restNullableSuffix` (default `Rest`). The directive is rejected on text, binary and `Void` responses, on scalar or enum results and on fields that are not REST operations; `@glTypeName` on a REST operation now says so instead of the generic placement error.
- **`@glRestNullable` on a whole root type, and the `restNullable` option** — `type Query @glRestNullable { ... }` (or `Mutation`, or an `extend type` block, which covers its own fields) applies the directive to every REST operation it declares, and the new top-level `restNullable` option (default `false`) applies it to every REST operation in the project. Operations that cannot be copied (text, binary or void responses, scalar or enum results) and plain GraphQL fields are skipped without an error; the directive on such a single operation is still an error, and so is the directive on any type other than `Query` or `Mutation`. **Behaviour change when enabled:** result types at call sites become `<Type>Rest`.
- **`glink --print-directives`** writes the declarations of every GraphLink directive (generated from the same table the validator uses) so your IDE stops flagging them. The hand-written "copy-paste declarations" block in `directives.md` had wrong locations for several directives and is replaced by this output.

### Breaking changes

- **Python and Go decode and encode explicitly.** Every generated type and input has `to_json` / `from_json` (Python) and `ToJson` / `<Type>FromJson` (Go), like the other languages, instead of leaving it to pydantic and `encoding/json`. Pydantic aliases and Go struct tags stay as a fallback. Go's `ToJson` returns an ordered `JsonObject` and `MarshalJSON` / `UnmarshalJSON` delegate to the explicit methods.
- **A missing non-null field is an error in Go and Python** on every type (it was only checked for REST responses in Go). The message names the type and the field.
- **Swift decodes interfaces and unions with `throws`.** An unknown or absent `__typename` (and, for REST, an unknown, absent or null discriminator) used to end in `fatalError`, which terminated the app and could not be caught. It now throws a `GraphLinkDecodeError` naming the type and the value. The generated `fromJson` of an interface or union dispatch, and of every type that holds one (directly, in a list, or through other types), is `throws`; call it with `try`. Client methods are unchanged (`client.queries.x()` was already `async throws`), a bad element of a subscription ends the stream with the error, and the `fromJson` of plain types and enums is unchanged. A missing non-null field still traps in Swift (force unwrap).
- **Type names that clash with the target language's standard library are renamed** — a schema type, input, enum, interface or union called like a type the generated code relies on (`Map`, `List`, `Object`, `Error`, `Result`, `Optional`, `Date`, ... depending on the language) used to produce code that did not compile (`Map<String, dynamic>` resolved to your type). It now gets a trailing underscore in the generated code (`Map_`); the schema name and the JSON `__typename` stay as declared. Go keeps every name. The sets are in `lib/src/model/reserved_words.dart` (`*ReservedTypeNames`).
- **Directives are validated** — every directive in a schema is now checked, both GraphLink's own (`@glCache`, `@glMapsTo`, `@glRest`, ...) and the ones you declare. Generation fails, with the line and column, when:
  - a directive that is not built in has no `directive @name ... on ...` declaration in your schema;
  - an argument name is unknown or misspelled (`@glRest(path: "/p", methdo: PUT)` used to be accepted and silently ignored), or a required argument is missing;
  - an argument value has the wrong kind (a string where an `Int` is declared, an enum value that does not exist, a list where a scalar is expected);
  - a directive is used at a location it does not allow (`@glUpload` on a type, `@deprecated` on a type or union, a user directive declared `on FIELD_DEFINITION` but applied to an object).

  GraphLink's own directives, the standard ones (`@include`, `@skip`, `@deprecated`, `@specifiedBy`) and `@oneOf` are built in and need no declaration. A hand-written declaration of a built-in one is still accepted as long as it only uses arguments the built-in has (plus the annotation arguments `glClass`, `glImport`, `glOnClient`, `glOnServer`, `glAnnotation`).

  **Migration:** declare every custom or third-party directive your schemas use (for example federation's `@key` and `@link`, or your own `@auth`), and fix the typos and wrong values the new errors point to. See `plans/directive-validation.md` for the inventory.
- **Conflicting fields in unions and interfaces** — GraphQL rejects a selection where a field with the same response name has a different type on two members (`... on Photo { size } ... on Video { size }` with `size` an `Int!` on one and a `String!` on the other, `Int` against `Int!`, or a list against a scalar). GraphLink used to generate such selections, so the server rejected the operation at runtime.
  - A hand-written selection or named fragment that does this now fails generation with the field and both types. **Migration:** select one of them under an alias (`... on Video { videoSize: size }`).
  - `..._all_fields` on a type that reaches such a union or interface now fails the same way.
  - Auto-generated queries, mutations and subscriptions that reach one are no longer generated. The CLI prints one warning per cause, with the operations skipped and how to fix it: write a custom operation with an alias, or give the fields the same type in the schema. On GitHub's schema this removes 67 operations, all reaching five unions and interfaces whose members disagree (`descriptionHTML` is `HTML!` on `Enterprise` but `String` on `Organization`).
  - Operations that spread GraphLink's generated `_all_fields_` fragments by name are not checked.
- **Cycle breaking in `_all_fields` fragments** — the edge that is inlined to break a cycle is now chosen the same way for every file order: the traversal starts at `Query`, `Mutation` and `Subscription` and visits types and fields by name, and an edge that carries field arguments is cut in preference to the edge that closes the cycle, so the arguments stay reachable. This cuts fewer edges (the GitHub schema goes from 610 to 329). **Migration:** regenerate; the `_all_fields_<Type>` fragments of types in a cycle, and the auto-generated operations that spread them, can differ from earlier output (a field is inlined where it used to be spread, or the other way round).
- **Projected interface and union names** — a selection on an interface or union no longer takes the schema name unless it selects every implementer in full. It is named after the declared type and the fields it declares (`Entity_CreatedById`), with a short hash suffix when the same fields are selected over different members (`Entity_CreatedById_199d2ij`); a union with no common fields is named `Animal_<hash>` instead of `Animal`. Types that implement them are renamed accordingly. **Migration:** regenerate and update the references to the old interface names (for example `Animal` becomes `Animal_<hash>`); the generated response types already carry the right type, so code that only reads `response.field` keeps compiling. A selection on an interface that names no implementer (`node { id }`) now returns an interface with a single implementation and no per-implementer types: code that tested such a result with `is Article` no longer compiles; select the implementer (`... on Article { ... }`) to get the dispatching interface.
- **GraphQL transport failures** — a GraphQL call whose response has no `data` and no errors, or whose HTTP status is not 2xx without a GraphQL body (a gateway page, `{"error": "unauthorized"}`), now fails with the same error type as server-side GraphQL errors (`GraphLinkException` in Java, Kotlin, Python, Go and Swift; the `GraphLinkError` list in Dart and TypeScript) instead of returning `null`/`None`, throwing a cast error, or crashing the Swift process. `GraphLinkError` has two new nullable fields, `status` and `body`, set for HTTP failures. The Dart dio and TypeScript axios adapters no longer throw their own exception on a non-2xx status; they go through the same check.
  - **Breaking (Java, Kotlin):** `DefaultGraphLinkClientAdapter` now takes a `GraphLinkJsonDecoder`, like `DefaultGraphLinkGetAdapter` already did, so it can tell a GraphQL response from a gateway page by parsing it. Java: `new DefaultGraphLinkClientAdapter(url, decoder)`, `(url, headersProvider, decoder)`, `(url, headersProvider, decoder, httpClient)`. Kotlin: `DefaultGraphLinkClientAdapter(url, decoder, headersProvider, httpClient)`. The `GraphLinkClient` factory methods are unchanged.
- **Empty `errors` list** — a response such as `{"data": {...}, "errors": []}` is now a success in Dart, TypeScript and Python, as it already was in the other targets; an empty list counts as no errors, including for cached operations and `@glCaptureErrors`.
- **Exact integers in Java and Kotlin** — decoding an `Int` or `Long` field no longer wraps, clamps or truncates. A value outside the type's range (`99999999999999999999999`) or with a fraction (`19.5`) now fails with an `ArithmeticException`; a whole number written as `19.0` or `1e3` is still accepted. **Migration:** none for valid responses; a server that sent out-of-range or fractional numbers for an integer field used to get a wrong value silently and now gets an exception. The other targets keep their language's own integer (64-bit in Dart, Go and Swift, unbounded in Python, a double in TypeScript) and do not range-check `Int` to 32 bits; to get another type, declare a scalar with a codec, which bypasses this conversion.
- **Run-time type checks in TypeScript** — the generated `fromJson` of every type and input, and the result of a REST operation, now check scalars at run time (a new generated file `client/graph-link-json.ts`) instead of casting them with `as`. A value of the wrong type, a non-integer or unsafe integer for an `Int`, or a non-finite number for a `Float` throws a `TypeError` naming the field (`Product.id: expected string, got number`). The check follows the type a scalar is mapped to: an `ID` mapped to `string` accepts only strings, mapped to `number` accepts numbers. A scalar with a codec is not checked. **Migration:** regenerate; a server that sent `"19"` for an `Int` used to be accepted and now throws.
- **UTF-8 byte order mark** — a response body that starts with a BOM (`EF BB BF`) is now decoded in Python, Go, Java and Kotlin, as it already was in Dart, TypeScript and Swift. The clients drop the mark from GraphQL bodies and from REST text and JSON bodies; binary downloads are untouched.
- **Wrong-typed nullable values in Kotlin** — decoding a nullable field, list element or REST result whose JSON value has the wrong type (an array or a string where an object is expected, a number where a string is expected) no longer yields `null`. It now throws a `ClassCastException`, as it already did for non-null values and as Java does. `null` and absent values are still `null`. **Migration:** regenerate; a server that sent the wrong type for a nullable field used to get `null` silently and now gets an exception.
- **Throwing decoders in Swift** — a bad response no longer terminates the process. Every generated `fromJson` now `throws` a `GraphLinkDecodeError` naming the field (`Product.id: missing or null`, `expected Int, got Bool`) instead of trapping on `as!`, a force unwrap or the NSNumber bridge, and a nullable field with the wrong type throws instead of becoming `nil`. The checks live in a new generated file, `GraphLinkDecode.swift`. `Int` must be an exact integer: a fraction, an overflow, a string or a boolean throws. An enum generated without an unknown fallback (`strictEnums`) throws for an undeclared value. An unreadable cache entry or cache tag entry (corrupt JSON, wrong types) is treated as a miss and removed, instead of trapping, and the default GET adapter throws `URLError(.badURL)` instead of force-unwrapping the URL. **Breaking:** `fromJson` on every type, input and enum without a fallback is now `throws`; call it with `try`. The generated client already does. **Migration:** regenerate and add `try` where you call `fromJson` yourself.

### Fixes

- Java: a `Long` default beyond 32 bits (or any `Long` default) is emitted with the `L` suffix; `Long total = 9007199254740993;` did not compile.
- **Kotlin subscriptions never ended** — a `Flow` stayed open after the server completed the subscription and ignored a server error; `collect` and `toList()` hung. The flow now completes on `complete` and fails with a `GraphLinkException` on `error` (and with the cause on a connection failure).
- **TypeScript subscriptions can observe completion** — the callback form gets an optional `onComplete` after `onError`, called when the server completes the stream.
- **Interface selections that mix shared fields with inline fragments** — `feed { ...EntityBits ... on Article { title } }` only asked for `__typename` inside `... on Article`, so every other implementor reached the generated decoder without one and decoding threw. The selection now requests `__typename` at its own level.
- **Operation names that collide after normalisation** — a hand-written `query Photo` and the generated `photo` both became the method `photo` (Dart, Kotlin, Swift, ...) and the code did not compile. Generated operations keep their name, the hand-written one gets a numeric suffix (`photo2`). Its wire name is unchanged.
- **A custom operation named like a generated one** (`query listUsers` next to the schema field `listUsers`) failed generation with "has already been declared", pointing at the schema. The custom operation now wins and the generated one is skipped with a warning.
- **String literals with special characters** — a string default or argument value containing `"`, `\`, `$`, `${x}`, a newline, `*/` or a unicode escape produced wrong or uncompilable code in every target (the value was pasted between the target's quotes with its GraphQL escapes, and the lexer dropped the backslash of `\"` and never closed a string ending in `\\`). The literal is now decoded once and each target writes it with its own escaping, in default values, operation text and `@deprecated` reasons.
- **`@oneOf` inputs** — the unused members were sent as `null`, which the server rejects. They are now left out of the payload in every target.
- **Default object values** — `= {}` or `= {n: 9}` on an argument whose input type declares its own field defaults left those defaults out in TypeScript and Go; they are now filled in.
- **Swift recursive inputs and types** — a field that holds its own type, directly or through other types (`input Ping { pong: Pong }` / `input Pong { ping: Ping }`), no longer fails to compile; the field is stored behind a box and keeps its public type.
- **Generated code no longer breaks on a few names** — an operation argument or field named `await` or `yield` (Dart) and a field named `await` (Swift) now get a trailing underscore like the other reserved words. The Java `toJson()` local variable is no longer called `map`, so a field named `map` stays reachable.
- **Dart uploads (GraphQL and REST)** — the `http` and Dio adapters stream multipart and raw uploads lazily (`GLMultipartBody` in `graph_link_uploads.dart`) instead of building them in memory, so progress is real on both. A `GLUpload` with no `length` used to fail on GraphQL with `Content size exceeds specified contentLength` and was read into memory on REST; it is now sent chunked. `onProgress` is no longer called when the total size is unknown (REST used to report a total of `-1`).
- **Java uploads (GraphQL and REST, blocking and reactive)** — the JDK, OkHttp and WebClient adapters stream multipart and raw uploads (a new `GLMultipartBody`) instead of building the body in memory; the JDK GraphQL adapter used to copy every file into a `ByteArrayOutputStream`. A `GLUpload` with a negative `length` is sent chunked, and `onProgress` is no longer called when the total size is unknown. OkHttp now reports progress for the whole request body instead of per file, and the WebClient adapter reports progress at all.
- **Kotlin uploads (GraphQL and REST)** — REST multipart no longer reads each file into memory (`readBytes()`); file parts are streamed like raw uploads. On both transports `onProgress` is no longer called when the total size is unknown, and the GraphQL adapter reports progress for the whole request body instead of per file.
- **TypeScript uploads (GraphQL and REST)** — multipart bodies are streamed lazily (`glMultipartBody` in `graph-link-uploads.ts`) instead of being assembled in memory. The GraphQL fetch adapter used `FormData`, which silently broke `ReadableStream` uploads and never reported progress; it now streams and reports progress, falling back to `FormData` only on runtimes without streaming request bodies (Firefox, Safari) for `Blob`/`File` uploads. The axios REST adapter streams on Node and passes `Blob`/`FormData` to XHR in the browser; it no longer reads raw uploads into memory. `onProgress` is not called when the total size is unknown.
- **Python uploads (GraphQL and REST)** — the httpx GraphQL adapter streams multipart bodies (`gl_multipart_stream` in `graph_link_uploads.py`, shared with REST) instead of reading every file into memory and reporting fake `0` and `total` progress; async-iterable uploads now work over GraphQL, and unknown lengths are sent chunked. `on_progress` is not called when the total size is unknown (REST used to report `-1`).
- **Swift uploads (GraphQL and REST)** — `GLUpload` is no longer backed by a `Data`. It pulls its bytes lazily from memory (`init(data:)`, unchanged), from disk (new `init(fileURL:)`) or from any async sequence (new `init(length:chunks:)`), and the multipart and raw bodies are streamed through a bound `InputStream` with `URLSessionUploadTask(withStreamedRequest:)` instead of being assembled in a `Data`. Progress now reports bytes written to the socket (the default GraphQL adapter used to call it once, at the end); `onProgress` is not called when the total size is unknown, and an upload of unknown size is sent chunked. **Breaking:** `GLUpload.data` is gone (use `try await upload.readAll()`), and the public `restMultipart(_:)` helper is replaced by `GLMultipartBody`.
- **Go uploads (GraphQL and REST)** — `OnProgress` is no longer called when the total size is unknown (`Length: -1`); it used to report a total of `-1`. A multipart file part without a filename now defaults it to the part name, so the server sees a file rather than a plain form field.
- **Java reactive REST: cached nullable queries** — a `@glCache` REST query with a nullable result no longer fails when the response is empty: with Reactor it threw `NullPointerException: The mapper returned a null value`, and with RxJava 3 the generated client did not compile (`Single<T>` returned where `Maybe<T>` was declared). They now go through a new `restCachedOrNull` and complete empty (or `null` with Mutiny) without caching anything. The blocking client is unchanged.
- **Interfaces and unions in operations** — several selections over interfaces and unions generated wrong or incomplete code:
  - an operation that crossed an interface or union edge (`feed`, `article` in the integration schema) sent only part of the fragments it needs, and the server rejected it with `Undefined fragment`;
  - a named fragment on a union or interface (`fragment F on Attachment { ... on Photo { width } }`) failed to parse with `Could not find field ... on type`;
  - a fragment spread inside an inline fragment (`... on Article { cover { ...F } }`) was not sent with the operation;
  - fields selected through an interface fragment (`... on Entity { createdBy }`) were dropped from the implementing types, and `... on Entity` inside a union selection was rejected. Fragments are now valid when their possible types overlap the parent's (the GraphQL rule);
  - the Go client emitted the getter of an interface field twice for a type implementing two interfaces (`Article implements Entity & Node`), which did not compile;
  - a type whose nested selection was partial (`post { cover { id } }`) took the schema name (`Post`) and replaced the real type, so another query selecting `cover` in full decoded into a class that needed fields the first query never fetched;
  - two selections of the same interface or union with different members or fields shared one interface, whose `fromJson` dispatched a `__typename` to one fixed class, so one of the queries lost fields or failed to decode.
  - the TypeScript client tagged a projected type with its own generated name (`Photo_IdWidth`) and dispatched on it, so a union member selected partially never matched the `__typename` sent by the server and failed with `Unknown Attachment_Id: Photo`. Projected types now carry, write and dispatch on the wire `__typename` (`Photo`);
  - an alias on a field below the root of an operation (`gallery { t: title }`) produced `t:` without the field name, so the server rejected the query; aliases inside inline fragments (`... on Video { videoSize: size }`) were broken the same way;
  - a selection on an interface that names no implementer (`node(id: $id) { id }`) generated a dispatching interface that read `__typename`, which the operation never asked for, so every call failed to decode (and a Swift app trapped). It now generates an interface named after the declared one (`Node_Id`) with a single implementation (`Node_Id_Impl`) that is returned directly, without reading `__typename`, so an implementer added later by the server cannot break it. The interface was also named after another interface the members implement (`Entity_Id` for a query on `Node`).
- **Generated code depended on the order of the schema files** — a schema with a cycle through a field with arguments (`Article.author` → `Author.latestArticles(limit: Int!)` → `Article`) generated different clients depending on which file was parsed first, and the file order comes from the filesystem. On Linux CI, `getArticle`, `listArticles`, `createArticle` and the other operations returning `Article` lost their `<Operation>FieldArgs` input and the `fieldArgs` parameter, so the same schemas compiled on macOS and failed on the runner. The all-fields fragments are now built the same way whatever the order of the files.
- **Unparseable `Content-Type` in the Java WebClient adapters** — a response whose `Content-Type` Spring cannot parse (`application/json; charset=nonsense`) no longer fails every call with `InvalidMediaTypeException`. The WebClient-based `DefaultGraphLinkClientAdapter`, `DefaultGraphLinkGetAdapter` and `DefaultGraphLinkRestAdapter` now wrap the `WebClient` (including one you pass in) with a generated filter, `GLWebClientContentType`, that drops the unknown charset, or the header if it still does not parse, so the body decodes as UTF-8 like in the JDK adapters. A header that parses is left alone.
- **Kotlin: a cancelled or timed-out call is aborted** — the OkHttp adapters (GraphQL, GraphQL with upload, GET, REST) ran the blocking `execute()` inside `withContext(Dispatchers.IO)`, which a coroutine cancellation cannot interrupt: `job.cancel()` or `withTimeout` kept the caller waiting until the server answered, and the socket stayed busy. The adapters now call `Call.cancel()` when the coroutine is cancelled, so the call stops at once and surfaces as a `CancellationException` (or `TimeoutCancellationException`).

## 6.0.1 - 2026-11-15

### Fixes

- **`@glMapsTo` to a type whose generated name differs from its schema name** — a target renamed in the generated code (a type called like a standard-library type, such as `Error` becoming `Error_`) crashed Java generation with `Null check operator used on a null value`. Kotlin and Swift did not crash but generated `toError_()` with no constructor arguments, which did not compile. The target is now looked up by its schema name.

## 6.1.0 - 2026-11-15

### New features

- **Flutter: number inputs accept `3,14` and tell the user when a keystroke is refused** — `int` and `double` fields of a generated form only accepted `.` as the decimal separator: the validator and `read()` used `double.tryParse` / `double.parse`, and iOS showed a number keyboard without a decimal key. Every `int` and `double` field now has a `NumberInputConfig` (new generated file `number_input_config.dart`), passed per field through the form's new `numberConfig` (`<Input>NumberConfig`).
  - The field never rewrites what the user typed. An input formatter accepts an edit as typed or refuses the whole edit (a pasted `1,234.56` included), keeps the text, and shows a short message under the field for two seconds. The message goes away on the next valid edit. The new `FormStrings` entries are `numberCharNotAllowed`, `numberOneSeparator`, `numberTooManyDecimals` and `numberNoNegative`; a separator typed into an `int` field uses `mustBeWholeNumber`.
  - Options: `decimalSeparator` (`either`, `dot`, `comma`; default `either`, which takes one `.` or one `,` and never a grouping character, so `3,14` is always 3.14), `locale` (accepts grouping in that locale, such as `1 234,5` in French, and shows initial values in the same format; Latin digits only), `allowNegative`, `maxFractionDigits` and `rejectHaptics`. `double` fields now get a keyboard with a decimal key, and `allowNegative` controls the sign key.
  - The validator, `read()`, the keyboard, and the initial and reset text of a field all use its config. A non-null field whose text cannot be parsed makes `read()` throw `InputReadException` (`<field>: invalid number`) instead of a `FormatException`.
  - New top-level `flutter.defaultDecimalSeparator` option (default `"either"`) sets the default of every `NumberInputConfig`.
  - **Behaviour change:** typing `1,234` in a field with the default config now gives 1.234, not a rejection. Use `maxFractionDigits` or a `locale` when users type thousands separators.
  - A form without `int` or `double` fields generates none of this.

### Fixes

- **Flutter: generated enum labels did not compile with `strictEnums: false`** — the `call` method of an enum's `Labels` class switched over every member except `unknownValue__`, which Dart 3 rejects as a non-exhaustive switch. It now returns `null` for `unknownValue__`, so the field shows the member name, as it does for any enum without a label. With `strictEnums: true` the output is unchanged.
- **Flutter: forms without text, enum or bool fields no longer generate the async validation members** — the unused `_asyncNotifying` field (flagged by `prefer_final_fields`), the guard that read it, and the empty `_scheduleAllAsyncValidations()` method are left out.
- **Flutter: guards in generated forms use braces** — the `if` guards of the error summary and change handlers (`mounted`, `state == null`, `errors.isEmpty`, `!_asyncNotifying`, ...) are generated as blocks instead of one-line `if` statements.
- **Flutter: the time picker follows the date pattern's hour format** — a date-time field with a 24-hour pattern (`yyyy-MM-dd HH:mm`) showed "Enter a valid time" when the user typed an hour above 12 in the picker's keyboard entry, whenever the app's locale or `MediaQuery` was 12-hour (the default en_US, for example). Typing `14:30` worked or failed depending on the browser's language. The generated pickers now set the hour format from the pattern: `H` or `k` selects 24-hour, `h` or `K` selects 12-hour (quoted text in the pattern is ignored), and a pattern with none of them keeps the platform setting. This applies to the Material time picker and to the Cupertino date picker (`use24hFormat`), in dialog and inline mode.
- **Spring: a repository on a renamed type uses the generated name** — `@glRepository(glType: "Supplier")` on a type whose name is reserved (`Supplier` becomes `Supplier_` in Java, `Result` becomes `Result_` in Kotlin) generated `extends JpaRepository<Supplier, String>` next to the `Supplier_` import. The type argument now uses the generated name; the schema keeps the original name in `glType`.

## 6.1.1 - 2026-11-27

### Fixes

- **Flutter: `unknownValue__` was offered as a choice in generated forms** — with `strictEnums: false` (the default) every enum has a fallback member, `unknownValue__`, for wire values the client does not know. The input forms listed `Enum.values`, which includes it, so the dropdown, choice chips, radio group, checkbox list and filter chips all showed `unknownValue__` as something the user could pick. The forms now list only the members the schema declares, in the schema's order. With `strictEnums: true` the output keeps the same choices.
- **Note on `strictEnums: false`** — the fallback adds `unknownValue__` to every generated Dart enum, so an exhaustive `switch` over a generated enum in your own code needs a case for it (or a default).

## Unreleased

### Features

- **A `null` is now left out unless the schema says to write it (BREAKING)** — the generated `toJson`, `toStore` and the variables of GraphQL operations no longer write the `null` of a nullable field or argument, in Dart, Java, Kotlin, Swift, TypeScript, Python and Go. Before, an input field or argument you did not set was sent as `null`, which a server may read as "clear this value". The new `@glIncludeNulls(if: Boolean = true)` directive writes it, on an argument, a variable of a hand-written operation, a field, or a whole input or type, and the new `includeNulls: true` config option restores the old behaviour everywhere. Precedence: field, argument or variable, then input or type, then config. With the directive, a `null` passed for an argument or input field that has a default is sent as `null` instead of becoming the default. In Java, a `Gson` of your own needs `serializeNulls()`. Required fields, nulls inside lists and `@oneOf` inputs behave as before. **To keep the previous behaviour, set `"includeNulls": true`.**
- **`mongodbConfig.includeNulls`** — sets apart whether `toStore` writes nulls; `toJson`, operation variables and arguments keep following the top-level `includeNulls`. Without it `toStore` follows the top-level value, so existing configs generate the same code, and `false` wins over a top-level `true`. `@glIncludeNulls` wins over both and applies to `toJson` and `toStore`. In MongoDB `{f: null}` matches a missing field and a `null` one, but `$exists`, validators and sparse unique indexes tell them apart. In Java, a `null` input field with a schema default is still replaced by the default before `toStore`, unless the top-level setting or the directive writes the null.
- **Generated classes only get the JSON methods they use (breaking)** — a client type has `fromJson` and no `toJson`, a client input has `toJson` and no `fromJson`; a server is the other way round. Enums keep both and interfaces follow their types. Data layer classes have `toStore` / `fromStore` only. `@glJson(toJson: Boolean, fromJson: Boolean)` on a type, input, interface or union forces a method or drops it; what a class with a method reads or implements gets the method too. Code that calls `toJson` on a client type or `fromJson` on a client input needs `@glJson`.
- **Data layer, alpha: a generated MongoDB client (Java, Kotlin, TypeScript, Python, Go, Dart)** — a `mongodbConfig` section generates a typed database client from the schema: `@glEntity` types with `toStore` / `fromStore` (Swift gets these classes only), `@glFilter` and `@glPatch` inputs, `@glData` finds, counts, inserts, updates, upserts, deletes and findAndModify, projections from the selections of your operations, and a reference adapter on each language's driver. See the new [Data Layer](https://graphlink.dev/data-layer.html) page.
- **Data layer: aggregations (Dart, TypeScript, Python, Go, Java, Kotlin)** — a result type whose fields carry `@glGroupBy(field:, trunc:, part:)` or `@glAggregate(fn:, field:)`, returned by a `@glData` query, groups the documents of an entity and computes `COUNT`, `SUM`, `AVG`, `MIN`, `MAX`, standard deviations and collections. Date keys are cut by unit or part in a runtime time zone, a `@glFilter` of the result type filters after the grouping, and results sort and page. `typeMappings` gains `db.epoch` (`millis` / `seconds`) for a number that holds a time. Other languages follow.
- **Data layer: release hardening (breaking for `exists`)** — pages are stable: a sort ends with the document id (the group keys of an aggregation), and `skip` / `limit` without a sort sort by it. A negative `limit` or `skip`, a `regexOptions` without `regex` and an empty `timezone` throw; `limit(0)` returns nothing. A `DateTime` that is not RFC 3339 with an offset, has microseconds, or an id that is not 24 hex digits throws instead of being stored wrongly (Go stored it as a subdocument, TypeScript and Dart in the machine's time zone). An upsert that could insert a document missing a required field throws. A failed batch insert throws `GLDbException` carrying the ids already written. A stored value of the wrong type names its field in Java, Kotlin and Dart, and a whole-number double reads as an integer in Python and Dart. Dart no longer fails on `skip(0)`. The filter operator `exists` is replaced by `isNull`, which also matches an explicit `null`.
- **Data layer: element edits** — the update member of a list of embedded objects has `update` (the elements matching the element type's `@glFilter` get its `@glPatch`) and `updateAll`, in the same write as the other changes; they nest. Needs exactly one filter and one patch of the element type.
- **Data layer: resolved fields** — `@glResolved` fields are filled when selected, one query per field and level. GraphLink writes the resolver when the field points at an entity; `infer: false` or any other type asks for a hand-written one.
- **Data layer: native queries and writes** — `@glData(native: """...""")` or `nativeFile:` runs a hand-written `find`, `aggregate`, `distinct`, `count`, `update`, `delete` or `findAndModify`, checked at generation time, with `{"$gl": "argument"}` slots. Writes can take input objects.
- **Data layer: round 5 hardening** — Every language writes a `Long` as the tag `{"$numberLong": "5"}` and its adapter stores it as a 64-bit integer, so Python and Dart no longer store a small one as 32 bits. A native write is refused when it leaves a null in a list or an embedded field one level down, uses `$project` in a pipeline update, unsets a list element, uses an unknown update operator, or writes a value that is not an enum value or a `{"$date": ...}`; `$rename`, `$currentDate`, `$pull`, `$pullAll` and `$pop` are checked. An upsert refuses an element edit before sending it.
- **Data layer: native commands are checked for what an argument can do (breaking for native queries that relied on it)** — an argument `{"$gl": "x"}` cannot sit where MongoDB runs code (`$where`, `$function`, `$accumulator`) or names a collection or a field (`distinct.key`, `$lookup` / `$graphLookup` / `$unionWith` names, `$unwind`, `$count`, `$unset`): glink refuses it when it generates. In a pipeline an argument is always a value, never a field path, and a stage not known to glink refuses arguments instead of guessing. A dotted argument (`item.sku`) through a renamed input field is written to the stored name; before, it was dropped without a word.
- **Data layer: a native write must leave documents readable** — an `$unset`, `$rename` or `null` on a required field, a literal or an argument whose type does not fit the stored field (`Int` fits `Long` and `Float`, `ID` and `String` are one family), `$inc` / `$mul` on a field that is not a number and `$push` / `$addToSet` on one that is not a list are refused when glink generates. A native upsert also counts the equalities of a top-level `$and` and the members of a whole-input `$set`.
- **Data layer: TypeScript writes a `Long` as a 64-bit integer** — it was a double, so a `Long` beyond 2^53 lost digits without a word. A value beyond 2^53, or with a fraction, now throws on write, and a stored one beyond 2^53 throws on read. The adapter maps it to `Long` of the driver.
- **Data layer: an element edit on an optional list skips a document that has no list** — `lines: [Line!]` missing or `null` made MongoDB stop half-way through `updateMany`. glink now adds `{lines: {$type: "array"}}` to the filter of the document (and of the element when the list is inside an element): such a document is not matched, its other changes in the same patch are skipped, and `matched` does not count it.
- **Data layer: release hardening, rounds 2 and 3** — a date must exist in the calendar (`2026-02-30T10:00:00Z` throws in every language), a birthday is `YYYY-MM-DD`, a decimal is digits with an optional sign, fraction and exponent, every read error names the entity and the field, and a decimal stored as a double reads as its shortest text. A client with `@glResolved` fields refuses to be built without its resolver. `NaN` and the infinities are refused, and so are an `Int` with a fraction (TypeScript) and a `null` argument inside an expression list of a native pipeline. Go no longer cuts `1.5` to `1` when it reads an `Int` from decoded JSON. Every language runs the same list of integration tests (`data_integration_tests/tests.json`), checked by `make parity`.
- **Help by mode, by target and for AI agents** — `glink -h` lists the topics, `glink -h client java`, `glink -h server express` and `glink -h mongo` print every option of one target with its type, choices and default, and `glink -aih` prints the same reference in a compact form for AI agents. The help covers all seven client languages, all six servers, `serverConfig.openapi` and the data layer; it was Dart, Java, Kotlin, TypeScript and Spring only, with wrong defaults. A test checks that each topic documents exactly the options its config class reads. See [Configuration](https://graphlink.dev/configuration.html#built-in-help).
- **Generated Java and Kotlin import what they use** — the data layer, the decoders and the `GLStore` runtime wrote `java.util.Arrays`, `java.util.Objects`, `java.math.BigDecimal`, `java.util.regex.Pattern` and others in full, 968 lines in the test harnesses. They are imported now. A schema type with the name of an imported class (`List`, `Set`, `Pattern`) still clashes, as `List` and `Map` already did.
- **Typed errors on the upload servers (tested)** — the TypeScript, NestJS, FastAPI and Django upload servers throw `UploadRejected` for `userId: "rejected"` after reading the file(s), and the Dart upload harness (`server_integration_tests/clients/dart_upload_client`) catches it by type for `uploadOneFile` and `uploadFileList` (`make ci-upload`, `ci-upload-python`, `ci-upload-python-django`, `ci-upload-nestjs`, already in CI).
- **Typed domain errors on the server (Spring Java and Kotlin, blocking and reactive, Express, NestJS, FastAPI, Django)** — a generated server now generates the `@glError` classes (`errors/`, with `toJson` and the wire metadata) and a service just throws one. GraphQL: an `errors` entry with the message, the path and `extensions` = the fields plus the discriminator (`code` = the type name by default, or the error's `field` / `value`): Apollo `formatError` (Express, NestJS), the Ariadne `error_formatter`, a generated Spring `DataFetcherExceptionResolver`. REST: the error's `status` (`400` without one) and a JSON body with the fields, `message` and the discriminator unless it is status-only: the Express and Python `handle`, the NestJS exception filter, a generated `@RestControllerAdvice`. Any other exception is an internal error as before. `@glThrows` is not required on the server. `@glThrows` is no longer part of the generated GraphQL schema. Covered by `server_integration_tests/server_errors` (`make ci-errors-<server>`, also part of `ci-http-<server>`) against `schema_errors/errors.gql`.
- **`@glThrows` on REST operations: clients throw the declared domain errors on a non-2xx response** — `item(id: ID!): Item! @glRest(path: "/items/{id}") @glThrows(errors: [ItemNotFound, ItemConflict])` makes every client throw the matching `@glError` class instead of `RestError`. An error is matched on its `status` (when set) and on the JSON body: the top-level `code` equal to the type name by default, or the `field` / `value` of the error; an error with a `status` and no `field` or `value` is chosen by its status alone and needs no JSON body. The class is built from the body with `fromJson` and the body's `message`. No match, a body that does not decode, a missing or mistyped field and operations without `@glThrows` keep throwing `RestError`. The generated OpenAPI document lists each REST error as a response (`status` with its schema, `oneOf` for several on one status, `default` for an error without a status). Covered end to end in all seven targets (and the three Java reactive flavors) by the REST cases of `integration_tests/real/*_client_errors_tests_real` against `integration_tests/real/errors_server`. See `site/docs-src/directives.md`.
- **CI runs the typed-errors real tests** — `ci.yml` has one `*-errors-real` job per target; the Java ones accept `MVN_SETTINGS=<settings.xml>` for a Maven mirror.
- **`@glThrows`: clients throw the declared domain errors** — `article(id: ID!): Article @glThrows(errors: [ArticleNotFound, Forbidden])` on a root field of `Query` or `Mutation` makes every client (Dart, Java including the Reactor, RxJava 3 and Mutiny flavors, Kotlin, Swift, Python, Go, TypeScript) throw the matching `@glError` class instead of `GraphLinkException`: `try { ... } catch (ArticleNotFound e) { ... }`. A response error is matched on its `path[0]` (the response key of the root field, so an alias works) and on the error's `field` / `value` (default `extensions.code` equal to the type name), in the order of the list, and the class is built from `extensions` with its `fromJson` and the entry's `message`. Anything else keeps today's behavior: no match, an entry without `path`, a missing or mistyped field, an operation without `@glThrows`, a combined operation with several root fields (it carries every entry) and `@glCaptureErrors` operations. The directive is rejected on other types, on subscriptions, on nested fields, on custom `query` / `mutation` operations, with an unknown or duplicated error, or with two errors that match the same way in one list. Matching is on `message`, `path` and `extensions` of the entry only (a discriminator outside them is never found). REST is covered by the entry above; the server side comes later (see `plans/typed-errors.md`). Covered end to end by `integration_tests/real/*_client_errors_tests_real` against `integration_tests/real/errors_server` (`make -C integration_tests <lang>-errors-real`). See `site/docs-src/directives.md`.
- **`@glError`: typed domain errors** — `type ArticleNotFound @glError { id: ID! }` declares a business error. Every client (Dart, Java, Kotlin, Swift, Python, Go, TypeScript) now generates one exception class per error, in its own file, with the type's fields as typed members, a `fromJson(map, message)` and a small generated `GraphLinkDomainError` base (the language's plain exception plus a `message`: `Exception` in Dart and Python, `Error` in TypeScript and Swift, an unchecked `RuntimeException` in Java and Kotlin, an `error` in Go). The arguments `field` (default `extensions.code`) and `value` (default the type name) say how a response entry is recognised; `status` is accepted for the REST step. An error type is parsed into its own map (`GLParser.errors`), not into `types`, so no generator or server schema sees it, and the schema is rejected if one is used as a field type, an argument, an input field, an interface implementer or a union member, if it has object-typed fields, arguments or default values, or if a field name clashes with the exception's members. `extend type` works on an error type. They are thrown by operations that declare them with `@glThrows` (next entry); REST and the server side come in later steps (see `plans/typed-errors.md`). See `site/docs-src/directives.md`.
- **REST operations on the server (Spring Boot Java and Kotlin, Express)** — the `@glRest*` operations of the schema are now served, next to the GraphQL ones, by the generated server. Each service that has REST operations gets a separate `<Service>RestController` (Spring `@RestController`, or one Express router `rest/build-rest-router.ts` for all of them) that calls the same service interface as the GraphQL controller, so the business code is written once. REST operations are removed from the GraphQL controllers, resolvers and the generated GraphQL schema; a schema with REST operations only generates nothing GraphQL (no schema file, no Apollo, no resolvers). Supported: path variables, query parameters (scalars, enums, lists of them, an input object spread into keys), headers (scalars, an input object spread), JSON bodies (an input object or a list of them), JSON, `String`, `TEXT` and `Void` (204) responses, `@glValidate`, and **binary uploads**: multipart file parts (`@glRestPart` on an `Upload` or `[Upload!]`, plus scalar and enum text parts) and a raw `Upload` body (`@glRestBody`). The service receives `MultipartFile` (Spring MVC, Kotlin), `FilePart` (WebFlux) or `FileUpload` (Express, backed by `busboy`; add `busboy` and `@types/busboy` to the server's `package.json`). A malformed or missing value is a `400`, a wrong method on a known path a `405`, a service exception a `500` without a stack trace. Form bodies (`@glRestField`), downloads, `responsePath`, nested objects in a query and `@glIntercept` are rejected at generation time with a message. See `server_integration_tests/REST_SERVER.md`.
- **Spring Boot servers: new generated `rest/GraphLinkRest` helper (and `rest/GraphLinkRestUpload` for raw upload bodies)** next to the controllers (turns a malformed request value into a `400`, and writes a plain `String` result as a JSON string instead of bare text).
- **REST on the server: forms, structured values, downloads, `responsePath`, interceptors** — the server now serves everything the REST clients send. `@glRestField` forms (`application/x-www-form-urlencoded`; WebFlux reads `ServerWebExchange.getFormData()`, since `@RequestParam` only sees its query string). Input objects with nested objects, lists of input objects and `encoding: JSON` values in a query string or a form, read from dotted or bracketed keys by the new generated `rest/GraphLinkRestParams` (Spring) or the shapes the router already had (Express). `@glDownload` responses: services return the new generated `GraphLinkDownload` (a Spring `Resource` or an Express stream, plus an optional file name and content type) and the server streams it with `Content-Disposition`; `null` is `204`. `responsePath` nests the result (`{"data":{"items":[...]}}`). `@glIntercept` (on the operation or on its block) and `@glInjectContext` work on REST operations: the interceptor runs after the arguments are decoded and before `@glValidate` and the service, with a per-request context that holds the HTTP request under `request` (Express keeps `contextFactory`). Still rejected at generation time: an input object as a multipart part, a recursive input object in a query or a form, lists of lists.
- **Generated code compiles on Java 8, Express resolves `mapTo` source fields, Spring refuses HTTP subscriptions** — `JavaCodeGenUtils.forEachLoop` and `constDecl` need an element type (no `var`), and the Java REST and persisted-queries client runtimes no longer use Java 9–11 APIs. Express servers emit `field: (parent) => parent` for the field of a `@glSkipOnServer(mapTo:)` type typed as its source. Spring servers with subscriptions get `GraphLinkSubscriptionTransportConfig`, a `WebGraphQlInterceptor` that answers an error for a subscription sent over plain HTTP instead of a serialized `Flux`. A schema mapping now receives the same object its service returned (not a rebuilt copy) on every server: controllers keep it next to the map under `__glSource__`.
- **Spring Boot servers: `GraphLinkDownload`, `GraphLinkRestParams`** are generated into `rest/` only when a REST operation downloads or takes a structured value. Express servers get `rest/download.ts` for downloads.
- **NestJS / Apollo server (`serverConfig.nestApollo`)** — generates a NestJS server written the way you would by hand: service and guard contracts are abstract classes (their own injection tokens), root fields are `@Resolver` classes, `@glMapsTo` and batch fields are `@ResolveField` classes, `@glRest*` operations are `@Controller` classes, and a dynamic `GraphLinkModule.forRoot({ imports })` ties them together with constructor injection throughout. Subscriptions, uploads, `@glValidate`, `@glIntercept`, `@glInjectContext` and the exception filter (GraphQL errors on the GraphQL path, REST errors elsewhere) behave as on the Express target; the server runs the same fault, REST and GraphQL suites and every client harness. See `site/docs-src/nestjs-apollo.md`.

### Fixes

- **REST cached calls (`@glRest*` with `@glCache`) coalesce identical concurrent calls and skip the cache write when their tag was invalidated while the request was in flight**, like the GraphQL cache already did. All 7 clients; the shared in-flight helper is now generic (`glFlight` / `_glFlight` / `shared`). Swift: a cancelled cached call now cancels its request when it was the only waiter. Java reactive flavors: a subscriber that cancels no longer poisons the shared in-flight future.
- **Java reactive clients (Reactor, RxJava 3, Mutiny) coalesce identical concurrent cached queries** like the blocking client: the in-flight map is shared and registered when the call is subscribed to.
- **Java and Kotlin: the 5 s connection_ack timeout no longer fails subscriptions while a reconnect is pending.** `GraphLinkWebSocketAdapter` has a new default `setDisconnectListener`; the default adapters call it before scheduling a reconnect and the handler cancels the pending ack timer.
- **Server integration tests: `java_server_reactive` now runs on Spring WebFlux** (`spring-boot-starter-webflux` instead of the servlet WebSocket starter), so reactive-mode code (`FilePart`, `Mono`) runs on the stack it is generated for. Two GraphQL fault cases (`empty_body`, `huge_body`) are now known Spring GraphQL WebFlux defects.
- **Express/Apollo server: `GraphQLUpload` is wired only when a GraphQL operation takes an upload** (a REST-only upload no longer pulls in `graphql-upload`, `csrfPrevention: false` or the GraphQL scalar), and a nullable `Upload` argument is typed `FileUpload | null`.
- **Express/Apollo server: stack traces no longer leave the server** — every GraphQL error response (validation errors included) carried `extensions.stacktrace` with absolute file paths. The generated `ApolloServer` now sets `includeStacktraceInErrorResponses: false`.
- **Express/Apollo server: a malformed or oversized JSON body returns a GraphQL error** — `express.json()` answered with Express's default HTML error page, which includes the stack trace. A generated error handler now returns `400` (or `413`) with `{"errors": [...]}`.
- **Express/Apollo server: one deeply nested query could kill the process** — a 15 KB query nesting `articles { author { ... } }` 300 levels deep ran the server out of memory (4 GB heap, process exit). Queries and subscriptions deeper than `maxQueryDepth` (new optional field of `GraphLinkServices`, default 32, `Infinity` turns it off) are rejected with `GRAPHQL_VALIDATION_FAILED` before validation runs.
- **Server integration tests: `server.sh` waits for the previous server to release its port** — Gradle's `bootRun` JVM outlives the process group the script kills, so an immediate restart failed with "port is held by pid(s) that this script did not start".
- **Express/Apollo server: a syntax error in a subscription is an `error` message** — `graphql-ws` closed the socket with `4500` instead.
- **Clients: WebSocket subscriptions survive a misbehaving server (all seven targets)** — a missing `connection_ack` fails the subscription after 5 s instead of hanging (Go waited 30 s); a server close with `4400`, `4401`, `4403` or `4409` is final (no reconnect, every open subscription fails with a message naming the code); a frame that is not JSON, or a binary frame, is ignored (Dart and TypeScript left an unhandled error and the subscription never settled); Dart answers the server `ping` from the connection (it never did); Swift keeps the server's error message in a `GraphLinkException`. The headers provider is no longer asked for a new token after a `4401`.
- **Kotlin and Java (OkHttp) clients: a server that closes the socket with a close frame no longer hangs the subscription** — the adapters only handled `onClosed`, which OkHttp fires after the app answers `onClosing`, so no reconnect ever started. They now close the socket on `onClosing`.
- **Clients: identical in-flight cached queries share one network call, and a response that was in flight during an invalidation is not stored** (all seven targets; reactive Java flavors and REST cached calls are not coalesced).
- **Express and NestJS servers: batch-mapping loaders compile** — `items.map(sourceOf)` inferred `unknown[]` and failed `tsc` for a mapping whose parent carries a source; the loader now calls `sourceOf<Parent>(item)`.
- **Server integration tests: the Java, Java reactive and Kotlin client harnesses compile again** — their `Fixtures` built `DefaultGraphLinkClientAdapter` without the JSON decoder the generated adapter requires.
- **BREAKING: `@glMapsTo` is declared on the source and generates one `to<Target>()` method** — it is repeatable, allowed on `type` and `input`, and the target can be a type or an input. There is no `from` method any more: replace `X.fromT(t, ...)` with a `@glMapsTo(type: "X")` on `T` and call `t.toX(...)`. `@glMapField` is repeatable with a new `target:` argument (required on every `@glMapField` of a source that declares several `@glMapsTo`) and is rejected on fields with arguments or `@glSkipOnServer`. Mappings are validated on servers too (they were only validated for clients).
- **BREAKING: clients no longer generate mappers by default** — set `"generateMappers": true` in the client config. Servers always generate them. TypeScript (Express, NestJS, client) gets mappers as `Type.toTarget(obj)` functions in the type's namespace.
- **Examples: `gl_mapping` (Dart, Java) and `app_record` use the v7 rule** — `generateMappers: true` in their client configs, the `from*` tests removed, and a new Case 11 (`@glMapsTo` on a type with two targets and a per-target `@glMapField`).
- **`@glMapsTo` mapper classes and `@glExternal` mapping targets and sources (all seven targets)** — a mapping that involves an `@glExternal` type (a hand-written JPA entity or Mongo document declared in the schema) is generated in a `<Source>Mapper` class of static functions in `mappers/` (`UserEntityMapper.toUser(entity)`, `UserMapper.toUserEntity(user)`), since an external type has no generated class to hold a method. New top-level config `"mapperStyle": "class"` does the same for mappings between generated types (default `"inline"`). Java and Kotlin build an external target with a no-argument constructor and setters; the others use a named-field constructor.
- **Integration tests: mapper classes run in every target** — `integration_tests/mock/<lang>_mapper_tests` (Dart, TypeScript, Java, Kotlin, Python, Go, Swift) generate `@glExternal` mappings and `mapperStyle: "class"`, compile them against hand-written entities and run them (external source, external target, nested value, list, null default, per-target `@glMapField` rename). TypeScript also covers Express and NestJS, Python FastAPI and Django, Java and Kotlin the Spring server. They are `make mappers` and CI jobs of `ci.yml`.
- **Go client: mappers compile** — a nullable mapped field wrapped the mapped value in a pointer twice (`**T`), and a non-null source assigned to a nullable target was not turned into a pointer.
- **TypeScript client: a `Long` with a fraction is rejected** — the generated `fromJson` accepted `1.5` for a `Long`. It now throws a `TypeError` naming the field. Whole numbers beyond 2^53 are still accepted.
- **Clients: fields under `@include` / `@skip` are nullable wherever the directive is** — it only worked on the field itself. A fragment spread or inline fragment with `@include` / `@skip` left its fields non-null, so a valid response without them failed to decode (Dart) or failed on the getter (Java). Operation root fields and shared interface fields follow the same rule (a union selection with such a field did not compile in Dart). **Migration:** these fields are now nullable in generated code, and a projection that only differs by that no longer takes the schema type's name.
- **BREAKING: Java client types refuse a `null` required value** — the constructor of a generated type (compact constructor for records) throws a `NullPointerException` naming the field, so a response missing a non-null field now fails while decoding instead of at the getter. Server output is unchanged.
- **TypeScript client: a missing required enum is rejected** — the generated `fromJson` read a missing or `null` required enum, or a `null` element of an enum list, as `unknownValue__`; a value that is not a string was too. They now throw a `TypeError` naming the field. Unknown strings are still read as `unknownValue__`.
- **BREAKING: Python client numbers, booleans and enums are checked** — the generated `from_json` left them to pydantic, which converted `"5"` and `"true"`, and read a `null` required enum or a `null` element of an enum list as `unknownValue__`. They now raise a `TypeError` naming the field. A float such as `1.0` is no longer accepted for an `Int` or `Long`. Unknown enum strings are still tolerated; server output is unchanged.
- **BREAKING: Java client refuses a `null` element of a non-null list** — `fromJson` accepted `null` inside `[String!]`, `[Boolean!]`, lists of enums and lists of custom scalars. It now throws a `NullPointerException` naming the field, for every non-null list level. The check runs inside the loop that already copies the list. Server output is unchanged.
- **Data layer: a whole number written to a `Long` in a native command is stored as 64 bits in every language** — `"hits": 5` was an int32 in Python and Dart (the driver's choice). `glink` now writes it as `{"$numberLong": "5"}` in the command, for `$set`, `$setOnInsert`, `$min`, `$max`, `$inc`, `$mul`, `$push`, `$addToSet`, `$pullAll`, embedded documents and the literals of a pipeline update.
- **Data layer tests: the command contract runs in every language** — `data_integration_tests/cases/binder_cases.json` is bound by each runtime's own `GLDbBinder` and run through each **generated** `GLMongoAdapter` (it was Java only, through a hand-written adapter). A case may state the BSON type of a stored path, so a 32-bit value where 64 bits are expected fails. Known limit: the Dart adapter drops the trailing zeros of a decimal (`1.50` is stored as `1.5`), because `Decimal` of the `decimal` package has no scale.
- **BREAKING: Data layer: one error type with a kind, in every language** — the same refusal threw `IllegalArgumentException`, `ValueError`, `Error`, `FormatException` or the driver's own exception depending on the language. `GLDbException` (`GLDbError` in Go) now carries a kind (`INVALID_ARGUMENT`, `DECODE`, `DUPLICATE_KEY`, `DATABASE`) and the driver error as its cause. `GLStore`, the generated `toStore` / `fromStore`, `GLUpdate`, `GLDbBinder` and every adapter raise it; an adapter maps a unique-key error to `DUPLICATE_KEY` and any other driver error to `DATABASE`. The class moved to the store runtime (`graph_link_store`, `GLDbException.java`/`.kt`), and `graph_link_data` still exports it. It keeps its old parent, so code that catches `IllegalArgumentException`, `ValueError`, `Error` or `FormatException` still works. **Migration:** a server error no longer arrives as the driver's exception (`MongoWriteException`, `DuplicateKeyError`, `MongoServerError`, `MongoDartError`): catch `GLDbException` and read the kind, or its cause. Swift is unchanged (it has no adapter). Kotlin's `toJson` of an unwritable enum value still throws `IllegalArgumentException`.
- **Data layer: a native write through a dotted path can no longer make an unreadable document** — `glink` refuses an index step (`items.3`, `items.2.sku`), which padded a list with `null` or made an object of a missing list, and a step through a nullable embedded object (`stats.hits`) when the update does not also write the required fields of the embedded type. `$`, `$[]` and `$[e]` are still allowed.
- **BREAKING: Data layer: every `Int`, `Long` and `Float` is stored as its own BSON type in every language** — `GLStore.whole` writes `{"$numberInt": ...}` (an `Int` beyond 32 bits is refused with `INVALID_ARGUMENT`) and `GLStore.real` writes `{"$numberDouble": ...}` in all seven languages, so a whole-number `Float` is a double in TypeScript too (the Node driver wrote it as int32, which a `$type: "double"` query missed). The readers accept the tags, plain numbers and the data of other programs. A literal in a native command is tagged as the type of its field, and the bare equalities of an upsert filter are too (an upsert copies them into the inserted document). An `Int` argument written to a `Long` or `Float` field is stored as the field's type; one argument written to two number types is refused. `$numberInt` and `$numberDouble` are now accepted in a native command. Swift does not check the range of an `Int`.
- **Data layer: every tag in a native command is checked at generation** — `$date` (RFC 3339 with an offset), `$oid`, `$numberDecimal`, `$numberInt`, `$numberDouble` and `$numberLong`. A bad `$date` was stored as 1970-01-01 by the TypeScript adapter; the adapter now refuses an invalid date too.
- **Data layer: the remaining refusals are `GLDbException`s** — Kotlin's empty native filter and update, its element patches, and the "more than one result" of Java and Kotlin threw `IllegalArgumentException` or `IllegalStateException`. A single-result query that finds several documents is now `DECODE` in every language. Python refuses a `Long` beyond 64 bits with `INVALID_ARGUMENT` (it raised `OverflowError`), and the other languages refuse it too.
- **Data layer tests: the command contract has native commands** — an update with upsert, a pipeline update, a delete with `limit` 0 and 1, a `findAndModify` that returns the new or the old document and one that removes, an aggregate, a duplicate key through a native upsert and a refused native write (`DATABASE`).
- **Data layer: a `null` written in a native command is kept** — the binder dropped every `null`, so `{"deletedAt": null}` matched everything, `$set: {"f": null}` did nothing and a `$match` stage vanished. Only a slot bound to null removes its key now; MongoDB's own meaning applies to a literal `null`, in all six languages.
- **Data layer: one rule for decimals, dates and reads in every language** — a decimal beyond 34 digits or outside the Decimal128 exponent range is `INVALID_ARGUMENT` (Dart stored `0`, Python raised `decimal.Inexact`); a date must use upper-case `T` and `Z`, at most milliseconds, and exist in the calendar (native `$date` literals too); `{"$date": {"$numberLong": "<ms>"}}` is written as its date text at generation, so it runs in every adapter. An `Int` beyond 32 bits, a `Long` beyond 64 bits and a `NaN` fail the read in all seven languages, a decimal stored as a double reads as its shortest text in all of them, and a `Birthday` not stored at 00:00:00Z fails the read instead of reading the wrong day.
- **Data layer: every adapter failure has a kind** — a failure while converting a command is `INVALID_ARGUMENT`, any other one `DATABASE`, with the original error as the cause (Java, Kotlin, TypeScript and Python let some escape raw).
- **BREAKING: Swift store: `GLDbException` with a kind, and the write checks** — `GLStore.oid`, `date`, `decimal`, `day`, `real`, `whole` and `wide` check their input like the other six languages and throw `GLDbException` (`INVALID_ARGUMENT`); reads throw `DECODE`. `GraphLinkDecodeError` is an alias of it in the store output.
- **Data layer: a stored value of the wrong JSON type is `DECODE` in TypeScript and Python** — a string where a list goes (TypeScript raised a raw `TypeError`) and a list, a document or a number where a string or an `ID` goes (Python raised pydantic's `ValidationError`) now fail with `GLDbException` of kind `DECODE` naming the field, as in the other five languages.
- **Data layer: Kotlin refuses to store an unknown enum value with `INVALID_ARGUMENT`** — `toStore()` of the fallback value threw `IllegalArgumentException`; it now throws `GLDbException` like Java. `toJson()` is unchanged.
- **Data layer: a date is in 0001 to 9999 in UTC in every language** — year 0000 and an offset that moves the instant out of the range were accepted by `GLStore.date`, `GLStore.day` and the native `$date` check, then failed in Python's adapter only. They are `INVALID_ARGUMENT` everywhere; `{"$date": {"$numberLong": ...}}` is accepted from -62135596800000.
- **Data layer tests: store runners check the error kind** — `invalid` must be `DECODE`, `unwritable` `INVALID_ARGUMENT` (any raw error passed before), a new `writable` section locks the edges of the decimal, date and day rules in all seven languages, and Swift checks `real`, `wide` and `whole` directly.
- **Data layer: the key of a resolved field and the values of a `distinct` are checked like any stored value** — a wrong type or a `null` is `DECODE` naming the field (`Order.userId`, `usedCustomers`) in the six MongoDB languages. Some raised raw cast errors, and Python and TypeScript returned the wrong values of a `distinct`.
- **Data layer: a `distinct` over a field that holds `null` no longer fails in the Java adapter and no longer drops the `null` in the Kotlin one** — both return it, so the decode refuses it for a non-null list.
- **Data layer: `isNull` no longer replaces `eq` or `ne` on the same field** — `{ne: x, isNull: false}` sent only `{"$ne": null}` and matched `x` too, in reads, updates and deletes (all six languages). `isNull` is now written as `{"$not": ...}`, with the same meaning.
- **Data layer (Dart): a `findOneAndUpdate` or `findOneAndDelete` refused by the server (duplicate key, update error) now throws `GLDbException` instead of returning `null`.**
- **Data layer (Dart): a count or a native distinct the server refuses now throws `GLDbException` instead of returning `0` or an empty list.**
- **Data layer (Java): an integer literal beyond 32 bits in a native command is written as a `long`; the generated client failed to compile.**
- **Data layer: an operation argument named like generated code (`variables`, `result`, `adapter`, `this`, `self`, ...) no longer breaks the client or sends the wrong value** — the locals the generator writes are reserved names (`glVariables__`, `glResult__`, ...) and a keyword is renamed in a database-only output too. Kotlin also accepts the smallest `Long` in a native command.
- **Data layer: an argument named `document`, `found`, `decoded`, `where`, `store`, `update`, `changes`, `item` or `id` no longer breaks the build of a native operation (Java, TypeScript, Dart)** — every local the six data serializers write in an operation method now has a reserved name, and a generator test checks it.
- **Data layer (Go): a composite resolution key with a field named `document`, `found` or `err` no longer breaks the build** — the key extractor now uses reserved names and one local per key part by position.
- **Data layer: TypeScript `fromStore` reads a `Long` written by `toStore`; every language reads a number tagged with another number type (`{"$numberLong": "42"}` for an `Int`) when the value fits, as it does untagged** — the declared GraphQL type sets the limits (an `Int` is 32 bits everywhere), and text in a number field is quoted in the error.
- **Data layer: a scalar stored as a number (`"db": {"store": "long"}`, `"int"` or `"double"` in `typeMappings`) is stored in that type in every language** — it was written as its raw value, so TypeScript stored a double and Python and Dart an int32 for a small value. Date cuts (`trunc`, `part`) on an epoch also read one stored as an int32 by another program, which MongoDB's `$toDate` refused.
- **Data layer: a scalar stored as a number works like a number in every operation** — one rule (`"db": {"store": "int" | "long" | "double" | "decimal"}`, or no `db` and `"jsonType": "Int"` / `"Double"`) now decides its store tag, range filters (`gt` to `lte`) and sort without `"ordered": true`, `inc` / `mul` / `min` / `max` in patches, `SUM` / `AVG` / `STD_DEV_*` in aggregations (`SUM` may be typed as the scalar), and native writes: a literal is tagged `$numberLong` / `$numberInt` / `$numberDouble` (it was stored as int32, or a double in TypeScript), a literal of another type, a bare number on a decimal field (`{"$numberDecimal": ...}` needed) and a string on an object id scalar are refused when generating, and `$inc` / `$mul` are accepted on those fields. A scalar with `"jsonType": "Int"` and no `db` is now stored as a 64-bit integer (old documents still read). `"ordered": false` on a number or date store is refused.
- **Data layer: `toStore`, `fromStore` and the commands use GraphLink's own tags instead of MongoDB's Extended JSON** — `{"$numberInt"}`, `{"$numberLong"}`, `{"$numberDouble"}`, `{"$numberDecimal"}`, `{"$oid"}` and `{"$date"}` are now `{"$glInt"}`, `{"$glLong"}`, `{"$glDouble"}`, `{"$glDecimal"}`, `{"$glOid"}` and `{"$glDate"}` in every language's store form and command contract; the adapter turns them into driver types and back. A native command that still uses MongoDB's names is refused when generating, with the new name in the message. Rewrite the tags of your native commands and of any custom `GLDbAdapter`; regenerate the clients.
- **Data layer: `@glMapsTo` mappings are generated in a database run** — a config with only `mongodbConfig` runs in client mode, so `to<Target>()` was skipped unless `generateMappers` was on; it now generates them as a server does.
