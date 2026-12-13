# Data layer: round 9 fixes (stored values read outside `fromStore`)

**Status (2026-12-14): ready for implementation. No decision needed.**

Findings: `plans/data-layer-release-review.md`, "Round 9". Round 8 (#672) is merged: every `fromStore` checks the type of
each stored value and refuses a wrong one with `DECODE`, naming the field. Two places read stored values **without**
`fromStore`, so they have none of those checks: the key of a resolved field, and the values of a `distinct`. Measured on
generated clients in a scratch copy (a throwaway MongoDB 7 for the keys, a fake adapter for `distinct`).

Rules as before: decisions in the IR (with an IR test first), rendering through each language's serializer and
`*CodeGenUtils`, runtime templates in `*_constants.dart`, one integration test in all six MongoDB languages with its
name in `tests.json` (`make parity`).

## The rule this round adds

A stored value is read the same way wherever the generated code reads it. The key of a resolved field and the values of
a `distinct` go through the same checked read as `fromStore`: a value of the wrong type, or a `null` where the type is
non-null, is the language's `GLDbException` (`GLDbError` in Go), kind `DECODE`, with the path in the message.

| # | Finding | Severity |
|---|---|---|
| R9-1 | The key of a resolved field stored with the wrong type: no language gives `DECODE` | Medium |
| R9-2 | A `distinct` value of the wrong type or `null`: no language gives `DECODE` for a `[String!]!`, and Python and TypeScript return the wrong values silently | Medium |

---

## R9-1. The key of a resolved field (Medium)

**Bug.** The resolution engine reads the key from the stored document before `fromStore` runs: the `user_id` of an
order for `Order.user`, and the matched field of the rows a generated resolver reads. It casts that key instead of
checking it. With `orderUsers { findOrders { total user { name } } }` and one order whose `user_id` has another type:

| `user_id` stored as | Java, Kotlin | Dart | Go | Python | TypeScript |
|---|---|---|---|---|---|
| a string (right) | read | read | read | read | read |
| `5` | raw `ClassCastException` | raw `TypeError` | plain `error` (no `GLDbError`) | `INVALID_ARGUMENT` | `INVALID_ARGUMENT` |
| an ObjectId | raw `ClassCastException` | raw `TypeError` | plain `error` | raw `TypeError` (unhashable) | `INVALID_ARGUMENT` |
| a document, a list | raw `ClassCastException` | raw `TypeError` | plain `error` | raw `TypeError` (unhashable) | `INVALID_ARGUMENT` |

An ObjectId where the schema says `ID` is the likely case in real data. `INVALID_ARGUMENT` is the wrong kind: the caller
passed nothing wrong.

**Where.** Each language's key read, `_read(GLField field, String map)` and `_key(GLResolver resolver)`:
- `java/java_data_resolver_serializer.dart:105` (`(String) document.get("user_id")`)
- `kotlin/kotlin_data_resolver_serializer.dart:87` (`as String`)
- `dart/dart_data_serializer.dart:851` (`as String`)
- `typescript/typescript_data_serializer.dart:844` (`as string`)
- `python/python_data_serializer.dart:853` (no check)
- `go/go_data_serializer.dart:847` and `:903` (`GLDbKey` / `GLDbKeyPart` return the decoder's plain error), runtime
  `GLDbKey` / `GLDbKeyPart` in the Go resolving template (`go_data_runtime_constants.dart`)

**Fix.**

1. **IR** (`gl_grammar_resolved_extension.dart`): the path of each key read, so the serializers do not build it.
   - `GLResolver.keyPathOf(GLField field)`: `'<entity>.<field>'` (`Order.userId`), for the parent's key fields.
   - `GLRelation.matchedPath`: `'<target>.<matchedField>'`, for the rows of a generated resolver.
   - IR test (`test/data_layer/resolution_engine_ir_test.dart`): for `Order.user @glResolved(by: ["userId"])` the key
     path is `Order.userId`; for `User.orders` (reverse) the matched path is `Order.userId`; a two-field key gives one
     path per field.
2. **Java, Kotlin, Dart.** `_read` wraps its read like `fromStore` does: `GLStore.field("<path>", <value>, () -> <read>)`
   (Kotlin `GLStore.field("<path>", <value>) { <read> }`, Dart `GLStore.field('<path>', <value>, () => <read>)`).
   `GLStore.field` already turns a cast failure into `DECODE` naming the path.
3. **TypeScript, Python.** `_read` uses `serializer.checkedFromJsonExpr(type, value, path)`, the call `fromStore` uses
   (`GraphLinkJson.expectString(value, "Order.userId")`, `graph_link_json.expect_str(value, "Order.userId")`).
4. **Go.** `GLDbKey(name, path, decode)` and `GLDbKeyPart(document, name, path, decode)` take the path and return
   `glDecodeErr(glFieldError(...))` when `decode` fails, as `glStoreFieldError` does in `fromStore`. The two emitters in
   `go_data_serializer.dart` pass the path from the IR.
5. The same `_read` serves the parent's key (`_key`) and the rows of a generated resolver (`groupMany` / `groupOne`), so
   both are fixed by the change above. A key of several fields checks each part.

**Generated code, before and after (Java, `Order.user`):**

```java
// before
document -> document.get("user_id") == null ? null : (String)document.get("user_id")
// after
document -> document.get("user_id") == null ? null : GLStore.field("Order.userId", document.get("user_id"), () -> (String)document.get("user_id"))
```

---

## R9-2. The values of a `distinct` (Medium)

**Bug.** A `distinct` returns `{"values": [...]}`; the generated code reads each value with a cast. With a fake adapter
returning a wrong value:

`usedCustomers: [String!]!` (`{"distinct": "orders", "key": "customerId"}`):

| `values` | Java | Kotlin | Dart | Go | Python, TypeScript |
|---|---|---|---|---|---|
| `["c1", 5]` | raw `ClassCastException` | raw `ClassCastException` | raw `TypeError` | plain `error` | **returns `["c1", 5]`** |
| `[null]` | **returns `[null]`** | raw `NullPointerException` | raw `TypeError` | plain `error` | **returns `[null]`** |
| `[{"a": 1}]` | raw `ClassCastException` | raw `ClassCastException` | raw `TypeError` | plain `error` | **returns `[{"a": 1}]`** |

`usedStatuses: [OrderStatus!]!`: Python, TypeScript and Go give `DECODE` (the enum's `fromStore` refuses the value);
Java, Kotlin and Dart raise the same raw errors as above (Kotlin `NullPointerException` on `null`).

A `distinct` returns a stored `null` when a document holds one, so the `null` row happens with real data.

**Where.** The branch for `!native.returnsDocuments` (the `"values"` read):
- `java/java_data_serializer.dart:727`
- `kotlin/kotlin_data_serializer.dart:693`
- `dart/dart_data_serializer.dart:782`
- `typescript/typescript_data_serializer.dart:790`
- `python/python_data_serializer.dart:794`
- `go/go_data_serializer.dart:814`

**Fix.**

1. **IR**: the path of the values, `GLNativeOperation.valuesPath`: the operation's name (`usedCustomers`). IR test
   in `native_ir_test.dart`: a `distinct` operation has `valuesPath` equal to its name; a `find` has none.
2. **All six**: read `result["values"]` as one stored value of the operation's type (the `[T!]!` list, element context
   as today, `ID` through the entity's id field), through the same checked read `fromStore` uses for a field of that
   type. A wrong element or a `null` in a non-null list is `DECODE` naming the path (`usedCustomers[1]: expected a
   string, got int32`, as Go words a list today).
   - Java, Kotlin, Dart: `GLStore.field("<path>", result.get("values"), () -> <list read>)`, where `<list read>` is
     what `fromStore` writes for a `[T!]!` field (it already refuses a `null` element).
   - TypeScript, Python: `checkedFromJsonExpr(listType, 'result["values"]', path)`.
   - Go: wrap the error of `glList(...)(result["values"])` in a `GLDbError` `DECODE` with the path (the enum case
     already gives `DECODE`; the plain-type case gives a plain error).

---

## Tests (write them first; they fail today)

**Schema** (`data_integration_tests/schema/`):
- `engine_operations.graphql`: `query orderUsers { findOrders { total user { name } } }`.
- `native.graphql`, next to `usedStatuses`: `usedCustomers: [String!]! @glData(native: """ { "distinct": "orders", "key": "customerId" } """)`.

**T1. `resolution-engine` (all six): "a stored key of the wrong type is DECODE".** Insert a user and an order whose
`user_id` is that user's ObjectId (not its text); call `orderUsers`: `GLDbException` / `GLDbError`, kind `DECODE`,
message containing `userId` (`user_id` in Go, which names stored keys in its `fromStore` messages). Then the same with
`user_id: 5`.

**T2. `native-queries` (all six): "a distinct value of the wrong type is DECODE".** Insert an order whose `customerId`
is `5`; `usedCustomers` is `DECODE` naming `usedCustomers`. Insert one whose `customerId` is `null`; `DECODE` again.
Insert one whose `status` is `5`; `usedStatuses` is `DECODE`. Each in its own test data, after the suite's seed.

**`tests.json`**: add the two names under `resolution-engine` and `native-queries`; `make parity` stays green.

## Order of work

1. Schema additions and T1, T2 in the six languages (red).
2. IR getters and their IR tests (`resolution_engine_ir_test.dart`, `native_ir_test.dart`).
3. R9-1: the six key reads, then the Go runtime (`GLDbKey`, `GLDbKeyPart`).
4. R9-2: the six `distinct` reads.
5. Run the IR tests (`fvm dart test test/data_layer/`) and the six `resolution-engine` and `native-queries` suites.
6. `CHANGELOG.md`: "Data layer: the key of a resolved field and the values of a `distinct` are checked like any stored
   value: a wrong type or a `null` is `DECODE` naming the field, in all six languages (some raised raw cast errors,
   Python and TypeScript returned the wrong values of a `distinct`)."

## Done when

- T1 and T2 pass in all six; `make parity` is green.
- No generated key read or `distinct` read casts a stored value without the checked read (grep the generated clients
  for `(String)document.get(`, `as String,`, `as string)` on stored keys: none left).

## Checked, no problem

- Aggregate results (`@glAggregate`, `COLLECT_DISTINCT` included) go through the generated `fromStore`.
- The child rows of a reverse resolved field come from a `$in` on the right type; they go through the same `_read`
  after the fix anyway.
