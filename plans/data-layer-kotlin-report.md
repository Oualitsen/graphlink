# Data layer: Kotlin client (report)

Status: built and tested against MongoDB 7, same scope as Java. Branch `feature/data-layer-kotlin-client`.

## What was built

A `mongodbConfig` with `kotlin` now generates the whole database client, not only the store classes:

| Piece | File(s) |
|---|---|
| Filters, comparison filters | `inputs/<Name>Filter.kt`, `inputs/Gl<Type>Filter.kt` |
| Patches, update types, replace inputs | `inputs/<Name>Patch.kt`, `inputs/Gl<Type>Update.kt` |
| Insert inputs (`toStore`) | `inputs/<Name>Input.kt` |
| Sort / pop enums, options | `enums/Gl<Entity>SortField.kt`, `GlSortDirection.kt`, `GlPopFrom.kt`, `inputs/GL<Op>Options.kt` |
| Operations | `client/GraphLinkDataQueries.kt`, `GraphLinkDataMutations.kt`, `GraphLinkDataClient.kt` |
| Runtime | `client/GLDbAdapter.kt`, `GLDbBinder.kt`, `GLQuery.kt`, `GLUpdate.kt` |
| `@glResolved` | `resolvers/<Entity>Resolvers.kt`, key classes, `client/GLDbContext.kt`, `GLSelection.kt`, `GLResolving.kt`, `GLResolveException.kt` |
| Adapter (optional) | `adapters/GLMongoAdapter.kt`, on the official coroutine driver |

Native operations (`@glData(native:/nativeFile:)`) work too: find, aggregate, distinct and count.

Code:

- `lib/src/serializers/kotlin/kotlin_data_serializer.dart`: a port of `JavaDataSerializer`.
- `kotlin_data_resolver_serializer.dart`: the resolver interfaces, key classes and resolve methods.
- `kotlin_data_runtime_constants.dart`: the runtime and the adapter.
- `database_generator.dart`: `_kotlinClient`. It shares `_dataRoots`, `_clientPackages` and `_warnSkipped` with `_javaClient`, which was refactored onto them; the Java output is unchanged.

No IR change: Kotlin uses the same `GLParser` decisions as Java.

## Decisions I took without asking (please review)

1. **`suspend` on the coroutine driver.** `GLDbAdapter.execute` is `suspend`, and so are all client methods and resolver methods. The adapter needs `org.mongodb:mongodb-driver-kotlin-coroutine` (tested with 5.2.1) and `kotlinx-coroutines-core`.
2. **Filters, patches and update types are `data class`es with named arguments**, whatever `inputAsDataClass` says. That replaces Java's fluent setters, for example `UserFilter(name = "ann", ageFilter = GlFloatFilter(gte = 18.0))`.
   - There are no vararg setters: lists are passed as `listOf(...)`.
   - Required members are constructor parameters without a default.
   - Insert inputs still go through `KotlinSerializer`, so they follow the config.
3. **Default arguments instead of overloads.** Nullable parameters and `options` default to `null`, so you can call `findUsers()`. Java has two overloads instead.
4. **Nullable return types.** `findOne`, `updateOne`, `deleteOne` and a native single document return `T?`.
5. **A resolver for one key (`batch: false`) returns `V?`.** `null` means "no value" and goes through the same missing-value rule as Java, so a required field throws `GLResolveException`.
   - Batch resolvers return `Map<K, V>`.
   - Without this, a non-null field could never report a missing value.
6. **Options stay fluent** (`GLFindUsersOptions().sort(...).limit(1)`), like Java.
7. **Command templates are `mapOf<String, Any?>(...)` / `listOf<Any?>(...)` constants** in a private companion object. There is no `GLDoc`.
8. **The operation classes use an `internal constructor`.** You build them only through `GraphLinkDataClient(adapter, resolvers...)`.
9. **Escaped field names:** `in` becomes `in_` and `class` becomes `class_`. `default` and `new` stay as they are, because they are not hard keywords in Kotlin.

## Small shared changes

- `KotlinCodeGenUtils.enumClass` takes optional `params`, for `enum class GlSortDirection(val value: Any)`.
- `KotlinSerializer` now handles `@glResolved` fields in store form like Java: `fromStore` reads them as-is from the map, and `toStore` leaves them out.
- The `@glResolved` error for other languages now says "Java and Kotlin".
- `data_integration_tests/java/.../nativeq/` (Java generated output) had been committed by mistake in #621. It is now in `.gitignore` and removed from the index.

## Tests

- `test/data_layer/kotlin_client_test.dart` (6 tests) checks the generated output. All of `test/data_layer` passes (354 tests).
- The `data_integration_tests/kotlin` harness runs the Java suites ported to Kotlin against a real MongoDB:

  | Suite | Tests |
  |---|---|
  | `GeneratedClientTest` | 9 |
  | `GeneratedWritesTest` | 12 |
  | `ComplexSchemaTest` | 18 |
  | `ColumnsTest` | 10 |
  | `NativeQueriesTest` | 9 |
  | `ResolvedFieldsTest` | 8 |
  | `StoreSerializationTest` (existing) | 54 |

  That is 120 tests, all passing.
- Run them with `make -C data_integration_tests kotlin`. `make store-kotlin` still runs only the store suite, without a database.
- CI: `.github/workflows/data-layer.yml` now runs `make kotlin` after `make java`. It has never run in CI yet.
- The Java suite still passes after the generator refactor (138 tests).

Not ported:

- `CommandContractTest`: it checks the command table with the Java test oracle, not generated code. The table is the same for every language and is also checked by `test/data_layer/command_ir_test.dart`.
- Java's `needsEveryResolver`: Kotlin's non-null parameters already enforce it.

## Limits / open points

- There is no blocking flavor. If you want one, a `kotlin.dataClient: blocking` option could reuse the Java sync driver adapter shape.
- `GLMongoAdapter` is an `open class` so it can be extended. Java's adapter is not final either.
- `kotlinClass(name: 'X internal constructor')` passes the visibility through the name. A `constructorVisibility` parameter on the util would be cleaner.
- The coroutine adapter returns driver `Long`s for counts; the client converts them with `Math.toIntExact` for `Int` counts, like Java.

## Languages skipped

- **Dart:** there is no official MongoDB driver, only the community `mongo_dart`.
- **Swift:** the official Swift driver is retired.

TypeScript (`mongodb`), Python (`pymongo`) and Go (`mongo-go-driver`) follow in their own PRs.
