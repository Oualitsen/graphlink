# Data layer: Python client (report)

Status: built and tested against MongoDB 7, same scope as Java, Kotlin and TypeScript. Branch `feature/data-layer-python-client`.

## What was built

A `mongodbConfig` with `python` now generates the whole database client, not only the store models:

| Piece | File(s) |
|---|---|
| Filters, comparison filters | `inputs/<name>_filter.py`, `inputs/gl_<type>_filter.py` |
| Patches, update types, replace inputs | `inputs/<name>_patch.py`, `inputs/gl_<type>_update.py` |
| Insert inputs (`to_store`) | `inputs/<name>_input.py` |
| Sort / pop enums, options | `enums/gl_<entity>_sort_field.py`, `gl_sort_direction.py`, `gl_pop_from.py`, `inputs/gl_<op>_options.py` |
| Operations | `client/graph_link_data_queries.py`, `graph_link_data_mutations.py`, `graph_link_data_client.py` |
| Runtime | `client/graph_link_data.py` (`GLDbAdapter`, `GLDbBinder`, `GLQuery`, `GLUpdate`) |
| `@glResolved` | `resolvers/<entity>_resolvers.py`, key classes, `client/graph_link_resolving.py` |
| Adapter (optional) | `adapters/gl_mongo_adapter.py`, on `pymongo` |

Native operations (find, aggregate, distinct, count) work too.

Code:

- `lib/src/serializers/python/python_data_serializer.dart`: a port of the TypeScript data serializer.
- `python_data_runtime_constants.dart`: the runtime, the resolver runtime and the adapter.
- `database_generator.dart`: `_pythonClient`. It also adds every new module to the package barrel (`__init__.py`), so `model_rebuild()` resolves the forward references of the new pydantic models.
- `PythonSerializer`:
  - Insert inputs get `to_store`.
  - `@glResolved` fields are left out of `to_store`, and `from_store` reads them as-is.
  - Projected store types are now generated for Python too.

No IR change.

## Decisions I took without asking (please review)

1. **Synchronous, on `pymongo`.** Client methods and resolvers are plain `def`.
   - pymongo also has an async API (`AsyncMongoClient`). An `async` flavour would be a config switch later; the generated code shape would stay the same, with `async def` / `await`.
2. **Filters, patches and update types are pydantic models** (`GraphLinkModel`), with `to_store` / `write_to` methods.
   - You can build them with snake_case keywords, `UserFilter(name="ann", age_filter=GlFloatFilter(gte=18))`.
   - Or from a GraphQL-shaped dict, `CustomerFilter.model_validate({"profile": {"last": "Lee"}})`, because the base model has `populate_by_name`.
   - Keywords get a trailing underscore: `and_`, `or_`, `not_`, `in_`, `class_`. The `GLQuery` methods are `and_` / `or_` / `not_` for the same reason.
3. **Method and parameter names are snake_case** (`find_users`, `customer_id`). The slot names in the command templates keep the schema names.
4. **Store enums are plain `Enum`s holding the store value**: `GlSortDirection.ASC = 1`, `GlUserSortField.NAME = "user_name"`, `GlPopFrom.FIRST = -1`.
   - Pass the enum member, not its name: `pop=GlPopFrom.FIRST`, because `"FIRST"` does not validate.
5. **Options are fluent classes** (`GLFindUsersOptions().sort(...).limit(1)`).
6. **Composite resolver keys are `NamedTuple`s**, so they are hashable and compared by value. `Key.of(...)` returns `None` when a part is `None`.
7. **Resolver interfaces are `typing.Protocol`s.** Any class with the right methods works; the harness uses one class for both `UserResolvers` and `OrderResolvers`.
8. **Resolved values are stored on the decoded model as the resolver returns them.** Pydantic accepts model instances as they are, so no copy is made.
9. **The adapter is not exported from the barrel.** `import clients.users` works without pymongo installed; import `adapters.gl_mongo_adapter` explicitly.
10. **Dates:** the adapter reads naive UTC datetimes from pymongo. It writes them back as `...Z`, with milliseconds only when they are non-zero, the same as the TypeScript adapter.
11. **Errors are `ValueError`** (an empty filter, a patch that changes nothing, more than one match). `GLResolveException` is used for a missing required resolved value.

## Tests

- `test/data_layer/python_client_test.dart` (6 tests) checks the generated output. All of `test/data_layer` passes (366 tests), and so does `test/python_serializer_tests`.
- `data_integration_tests/python` runs the Java suites ported to `unittest` against a real MongoDB:

  | Suite | Tests |
  |---|---|
  | `test_generated_client.py` | 9 |
  | `test_generated_writes.py` | 12 |
  | `test_complex_schema.py` | 18 |
  | `test_columns.py` | 10 |
  | `test_native_queries.py` | 9 |
  | `test_resolved_fields.py` | 8 |
  | `test_store_serialization.py` (existing) | 3 |

  All 69 tests pass. The store suite counts its fixtures as subtests, which is why it shows only 3.
- Run them with `make -C data_integration_tests python`.
- `make store-python` still runs only the store suite, without a database. It now generates the clients too, and `requirements.txt` gained `pymongo`.
- CI: `.github/workflows/data-layer.yml` runs `make python` after `make typescript`. It has not run in CI yet.

## Limits / open points

- **No static type check in the harness.** Nothing runs mypy or pyright on the generated code. The Protocol signatures are checked only by the tests that call them.
- **Imports by text scan**, as in TypeScript: a generated name mentioned only inside a string literal would get an unused import. That is harmless in Python.
- **Filters are mutable pydantic models.** They do not use the `frozen=True` config of the other inputs. They are never hashed, so this was simpler.
- **A slow first failure when MongoDB is down.** pymongo waits about 30 s per call to find a server. The harness does not lower `serverSelectionTimeoutMS`.

## Languages

- Next: Go (`mongo-go-driver`), in its own PR.
- Skipped: Dart (no official driver, only `mongo_dart`) and Swift (the official driver is retired).
