# Data layer: TypeScript client (report)

Status: built and tested against MongoDB 7, same scope as Java and Kotlin. Branch `feature/data-layer-typescript-client`.

## What was built

A `mongodbConfig` with `typescript` now generates the whole database client, not only the store models:

| Piece | File(s) |
|---|---|
| Filters, comparison filters | `inputs/<name>-filter.ts`, `inputs/gl-<type>-filter.ts` |
| Patches, update types, replace inputs | `inputs/<name>-patch.ts`, `inputs/gl-<type>-update.ts` |
| Insert inputs (`toStore`) | `inputs/<name>-input.ts` |
| Sort / pop enums, options | `enums/gl-<entity>-sort-field.ts`, `gl-sort-direction.ts`, `gl-pop-from.ts`, `inputs/gl<op>-options.ts` |
| Operations | `client/graph-link-data-queries.ts`, `graph-link-data-mutations.ts`, `graph-link-data-client.ts` |
| Runtime | `client/graph-link-data.ts` (`GLDbAdapter`, `GLDbBinder`, `GLQuery`, `GLUpdate`) |
| `@glResolved` | `resolvers/<entity>-resolvers.ts`, key types, `client/graph-link-resolving.ts` (`GLDbContext`, `GLSelection`, `GLResolving`, `GLResolveException`) |
| Adapter (optional) | `adapters/gl-mongo-adapter.ts`, on the official `mongodb` driver |

Native operations (find, aggregate, distinct, count) work too.

Code:

- `lib/src/serializers/typescript/typescript_data_serializer.dart`: filters, patches, options, operations and resolvers, in one file. It is smaller than the Java one, so I did not split the resolver part out.
- `typescript_data_runtime_constants.dart`: the runtime, the resolver runtime and the adapter.
- `database_generator.dart`: `_typeScriptClient`, on the same `_dataRoots` / `_warnSkipped` helpers as Java and Kotlin.
- `TypeScriptSerializer`: insert inputs get `toStore` (`documentMethods`), and `@glResolved` fields are left out of `toStore` and read as-is in `fromStore`, like Java and Kotlin.

No IR change.

## Decisions I took without asking (please review)

1. **`async` / `Promise` everywhere.** Client methods, `GLDbAdapter.execute` and resolver methods all return promises.
2. **Inputs are plain objects.** Filters, patches and update types are an `interface` plus a `namespace` of functions (`toStore`, `writeTo`), the same shape as the models. You write `{ name: 'ann', ageFilter: { gte: 18 } }`, not a builder.
   - Members are optional (`name?: string | null`), as for the other generated inputs.
   - `in`, `class`, `default`, `new` need no escaping: they are valid property names in TypeScript.
3. **Optional parameters only at the end.** A nullable parameter is `x?: T | null` only if no required parameter follows it; otherwise it stays `x: T | null` (e.g. `updateAllCustomers(filter: CustomerFilter | null, patch)`).
4. **Single results return `T | null`.**
5. **Store enums are TypeScript enums holding the store value**: `GlSortDirection.Asc = 1`, `GlUserSortField.Name = "user_name"`, `GlPopFrom.First = -1`. They are composed by hand around `block()` because `createEnum` forces string values.
6. **Options are fluent classes** (`new GLFindUsersOptions().sort(...).limit(1)`), like Java and Kotlin.
7. **A single-key resolver returns `Promise<V | null>`**, batch resolvers `Promise<Map<K, V | null>>`. Same missing-value rule as Kotlin.
8. **Composite resolver keys are compared by `JSON.stringify`**, because `Map` compares objects by identity. A key type is an interface plus `Key.of(...)`, which returns `null` when a part is null.
9. **Imports of an operation file are found by scanning its body** for the names the client generates (word-boundary match), then mapped to `../types|inputs|enums|resolvers/<kebab>.js`. Simple, but it is a text scan, not IR data. See open points.
10. **Command templates are module-level `const`s** (`jsonEncode` of `grammar.commandOf`), not class members.
11. **IDs, dates, decimals:** the adapter converts the store tags to BSON (`ObjectId`, `Date`, `Decimal128`) and back. Dates come back as ISO strings without milliseconds when they are zero (`2026-01-01T10:00:00Z`), so they compare equal to what was written.
12. **`findOneAnd*` uses `includeResultMetadata: false`**, so it works on driver 6.x (its default changed between 5 and 6).

## Tests

- `test/data_layer/typescript_client_test.dart` (6 tests) checks the generated output. All of `test/data_layer` passes (360 tests).
- `data_integration_tests/typescript` runs the Java suites ported to vitest against a real MongoDB:

  | Suite | Tests |
  |---|---|
  | `generated-client.test.ts` | 9 |
  | `generated-writes.test.ts` | 12 |
  | `complex-schema.test.ts` | 18 |
  | `columns.test.ts` | 10 |
  | `native-queries.test.ts` | 9 |
  | `resolved-fields.test.ts` | 8 |
  | `store-serialization.test.ts` (existing) | 54 |

  120 tests, all passing; `tsc --noEmit` over the four generated clients is clean.
- Run them with `make -C data_integration_tests typescript`. `make store-typescript` still runs only the store suite without a database (it now also generates the clients, so `tsc` can check the test files).
- CI: `.github/workflows/data-layer.yml` runs `make typescript` after `make kotlin`. Not run in CI yet.

## Limits / open points

- **Imports by text scan** (decision 9). A generated name that appears only inside a string literal would get a useless import (harmless, but `noUnusedLocals` would flag it). An IR list of referenced types per file would be cleaner.
- **Resolver keys by `JSON.stringify`**: fine for strings, numbers and enums; a key part that is a `Date` or bigint would not round-trip.
- **`Long` is `number`** in the harness config. Values above 2^53 lose precision; a `bigint` mapping is not wired into the store codecs.
- **The adapter returns driver numbers for counts**; `countDocuments` above 2^53 is not a real case.
- `package-lock.json` in the harness changed a lot because `mongodb` was added.

## Languages

- Next: Python (`pymongo`), then Go (`mongo-go-driver`), each in its own PR.
- Skipped: Dart (no official driver, only `mongo_dart`) and Swift (the official driver is retired).
