# Data layer: Dart client (report)

Status: built and tested against MongoDB 7. The scope is the same as Java, Kotlin, TypeScript, Python and Go. Branch `feature/data-layer-dart-client`.

**Driver caveat:** MongoDB has no official Dart driver. The optional adapter is built on `mongo_dart` (0.10.10), a community package. The generated client depends only on `GLDbAdapter`, so you can swap in another adapter, but the one GraphLink generates relies on a driver MongoDB does not support.

## What was built

A `mongodbConfig` with `dart` now generates the whole database client, not only the store models:

| Piece | File(s) |
|---|---|
| Filters, comparison filters | `inputs/<name>_filter.dart`, `inputs/gl_<type>_filter.dart` |
| Patches, update types, replace inputs | `inputs/<name>_patch.dart`, `inputs/gl_<type>_update.dart` |
| Insert inputs (`toStore`) | `inputs/<name>_input.dart` |
| Sort / pop enums, options | `enums/gl_<entity>_sort_field.dart`, `gl_sort_direction.dart`, `gl_pop_from.dart`, `inputs/glfind_<op>_options.dart` |
| Operations | `client/graph_link_data_queries.dart`, `graph_link_data_mutations.dart`, `graph_link_data_client.dart` |
| Runtime | `client/graph_link_data.dart` (`GLDbAdapter`, `GLDbBinder`, `GLDbException`, `GLQuery`, `GLUpdate`) |
| `@glResolved` | `resolvers/<entity>_resolvers.dart`, key classes, `client/graph_link_resolving.dart` |
| Adapter (optional) | `adapters/gl_mongo_adapter.dart`, on `mongo_dart` |

Native operations (find, aggregate, distinct, count) work too.

Code:

- `lib/src/serializers/dart/dart_data_serializer.dart`: a port of the TypeScript data serializer.
- `dart_data_runtime_constants.dart`: the runtime, the resolver runtime and the adapter.
- `database_generator.dart`: `_dartClient`, on the shared `_dataRoots` / `_warnSkipped` helpers. Projected store types are now generated for Dart too.
- `DartSerializer`:
  - Insert inputs get `toStore`.
  - `@glResolved` fields are left out of `toStore`, and `fromStore` reads them as-is.
- The `@glResolved` language check now accepts Dart, and the error text says "Java, Kotlin, TypeScript, Python, Go and Dart".
  - `resolved_ir_test.dart` used Dart as its example of a rejected language, so it now uses Swift.

No IR change.

## Decisions I took without asking (please review)

1. **`async` / `Future` everywhere.** Client methods, `GLDbAdapter.execute` and resolver methods all return futures.
2. **Every operation parameter is named.** Nullable ones are optional and non-null ones are `required`: `findUsers(filter: ..., options: ...)`, `createUser(document: ...)`. TypeScript instead had to keep a nullable parameter positional when a required one followed it; named parameters avoid that problem here.
3. **Filters, patches and update types are immutable classes** with a `const` constructor and `toStore` / `writeTo` methods: `const UserFilter(name: 'ann', ageFilter: GlFloatFilter(gte: 18))`.
   - Keyword fields follow the existing Dart naming (`in_`, `class_`, `default_`, `new_`).
   - `and`, `or` and `not` are not reserved in Dart, so they keep their names.
4. **Members are read through `this.`** in the generated methods (`this.prefix`, `this.document`). The complex schema has fields named `prefix` and `document`, which a parameter or local of the same name shadowed. The analyzer caught it before any test ran.
5. **Single results are `T?`.**
6. **Store enums are enhanced enums holding the store value**: `GlSortDirection.asc(1)`, `GlUserSortField.name('user_name')`, `GlPopFrom.first(-1)`. Each has a `store` field.
7. **Options are fluent classes** (`GLFindUsersOptions().sort(...).limit(1)`).
8. **Resolvers are abstract classes.** A batch resolver returns `Future<Map<K, V?>>`, a single-key one `Future<V?>`. The missing-value rule is the same as Kotlin's.
9. **Composite resolver keys** are classes with `==`, `hashCode` and `Key.of(...)`, which returns `null` when a part is null. Maps compare them by value.
10. **`GraphLinkDataClient(adapter, {required userResolvers, ...})`.** `queries` and `mutations` are `late final` fields, because they need `this`.
11. **Errors:** `GLDbException` for an empty filter, a patch that changes nothing, or more than one match. `GLResolveException` for a missing required resolved value.
12. **Imports are found by a text scan** of each file for the names the client generates, like TypeScript and Python. They are written as `package:` imports from the configured prefix.
13. **Dart 2.19 compatible.** The harness's SDK constraint is `>=2.19.0`, and the generated code compiles under it: no records, no patterns.

## `mongo_dart` quirks the adapter works around

- **`nMatched` counts an upserted document.** `mongo_dart` reads it from the server's `n`, so an upsert that inserted reported `matched: 1`. The adapter subtracts `nUpserted`.
- **BSON longs come back as `Int64`** (`package:fixnum`), not as `int`. The adapter converts them to `int`.
- **`_id` is set by the adapter** (`ObjectId()`) before an insert, so `insertMany` can return the ids in order.
- **Decimals lose their trailing zeros.** `mongo_dart` reads a `Decimal128` back as a `Decimal`, which prints `12.50` as `12.5`. A stored `"12.50"` therefore reads back as `"12.5"`.
  - The value is equal, and a filter on `"12.50"` still matches, because MongoDB compares the decimals numerically.
  - The tests assert `12.5` and say why. The other languages keep the scale.

The adapter needs `mongo_dart`, `decimal` and `fixnum` as direct dependencies of the app.

## Tests

- `test/data_layer/dart_client_test.dart` (6 tests) checks the generated output. All of `test/data_layer` passes (378 tests), and so do `test/dart` (20) and `test/serializers` (279).
- `data_integration_tests/dart` runs the suites against a real MongoDB with `package:test`:

  | Suite | Tests |
  |---|---|
  | `generated_client_test.dart` | 6 |
  | `generated_writes_test.dart` | 10 |
  | `complex_schema_test.dart` | 18 |
  | `columns_test.dart` | 10 |
  | `native_queries_test.dart` | 5 |
  | `resolved_fields_test.dart` | 8 |
  | `store_serialization_test.dart` (existing) | 54 |

  All 111 pass.
  - The suites are ported from the Go ones, which group some of the Python cases.
  - The sort test loops over all 37 sort fields (`GlCustomerSortField.values`).
- The Makefile also writes `lib/clients/<name>.dart`, which exports every file of a client, so a test imports one file. This is harness-only; GraphLink does not generate it.
- Run them with `make -C data_integration_tests dart` (starts and stops MongoDB). `make store-dart` still runs only the store suite, without a database.
- `pubspec.yaml` of the harness gained `mongo_dart`, `decimal` and `fixnum`.
- CI: `.github/workflows/data-layer.yml` runs `make dart` after `make go`. It has not run in CI yet.

## Limits / open points

- **The driver is not official** (see the top). `mongo_dart` 0.10.10 works against MongoDB 7 for everything the suites do, but MongoDB does not support it.
- **One analyzer warning left in the store models, not in the client.** `dart analyze` reports an unnecessary cast in `Booking.fromStore` (`GLStore.columns(...) as Map<String, dynamic>`).
  - The code comes from the existing `DartSerializer` columns read, which this change does not touch.
  - The harness runs `dart analyze --no-fatal-warnings` so this warning does not fail the run.
- **Imports by text scan.** A generated name that appears only in a string literal would get an unused import; the generated files already ignore `unused_import`.
- **Option file names**: `GLFindUsersOptions` becomes `glfind_users_options.dart`, because the existing `toSnakeCase` does not split `GLFind`. TypeScript's kebab names have the same shape.

## Languages

All six languages with a usable MongoDB driver now have a client: Java, Kotlin, TypeScript, Python, Go and Dart (community driver).

- Skipped: Swift, whose official driver is retired.
