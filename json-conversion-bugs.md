# `toJson` / `fromJson` bugs

Found 2026-12-03 while building `toStore` / `fromStore` (branch `feature/data-layer-store-serialization`). All are open in
`toJson` / `fromJson`. `toStore` / `fromStore` already behave correctly.

## How they were checked

The bad inputs below were run through `fromJson` (and `fromJson` then `toJson` for the unknown enum) in the classes
generated from `data_integration_tests/schema/store.graphql`, with a `mongodbConfig`-only config (client mode), in all
seven languages. Server-mode output and REST types were **not** tested.

## Results

"Accepted" means the input decodes without an error.

| Input to `fromJson` | Java | TypeScript | Python | Swift | Kotlin | Dart | Go |
|---|---|---|---|---|---|---|---|
| `null` in `[String!]` | accepted | | | | | | |
| `null` in `[Status!]` (enum) | accepted | accepted | accepted | | | | |
| `null` in `[Ref!]` (custom scalar) | accepted | | | | | | |
| string for `Boolean`, `Float`, `Long`, optional `Int` | | | accepted | | | | |
| string inside `[[Int!]!]` | | | accepted | | | | |
| fraction for `Long` | | accepted | | | | | |
| missing or `null` required `String` | accepted | | | | | | |
| missing required `Boolean` | accepted | | | | | | |
| missing required enum | accepted | accepted | | | | | |
| missing required field of a nested object | accepted | | | | | | |

An empty cell means rejected.

Rejected in all seven: `null` in `[[Int!]]`, fraction for `Int`, number for `String`, number inside `[String]`, string
for a list or an object, missing required list, number or object.

Unknown enum value, read with `fromJson` and written with `toJson`:

| Swift | The other six |
|---|---|
| writes the literal `"unknownValue__"` | `toJson` throws |

## The bugs

### 1. Swift `toJson` writes `"unknownValue__"`

- **Cause:** the generated enum's `toJson()` returns `rawValue` for every case, the fallback included
  (`doSerializeEnumDefinition` in `lib/src/serializers/swift/swift_serializer.dart`).
- **When:** the server adds an enum value and an older app sends that value back. No faulty server is needed.
- **Effect:** a validating GraphQL server rejects the request with a confusing error. A lenient REST server could store
  the literal.
- **Fix:** `toJson()` cannot throw today. Either change its signature (affects users' code) or check where requests are
  built. The second looks better; not tried.

### 2. Java accepts `null` for required values

- **Cause:** a Java cast lets `null` through. Required-field checks are emitted only for REST-reachable types
  (`_requiredFieldChecks` in `lib/src/serializers/java/java_serializer.dart`), and list elements are not checked.
  Numbers, lists and objects fail anyway, with a `NullPointerException`.
- **Effect:** the `null` surfaces later, far from its cause.
- **Fix:** apply the `fromStore` checks (required fields, `GLStore.element`) to GraphQL types. It adds code to every
  generated class, and apps that silently receive these `null`s today would start getting errors.

### 3. TypeScript accepts a fraction for `Long` and a missing enum

- **Cause:** `Long` is checked with `expectNumber`, only `Int` with `expectInteger` (`_scalarCheck` in
  `lib/src/serializers/typescript/typescript_serializer.dart`). A missing or `null` enum reaches `fromJson`, which falls
  back to `unknownValue__`.
- **Fix:** use `expectInteger` for `Long` as `fromStore` does (it also rejects values beyond 2^53 - 1), and check
  required enums and enum list elements before the fallback.

### 4. Python coerces strings and accepts `null` enum elements

- **Cause:** built-in numbers and booleans are left to pydantic, which converts `"5"` and `"true"`
  (`plainFromJson` in `lib/src/serializers/python/python_serializer.dart`).
- **Fix:** run the `expect_int` / `expect_float` / `expect_bool` checks outside the store form too. The `null` enum
  element needs its own check.

## Severity

A GraphQL server that follows its schema never sends the inputs behind bugs 2 to 4; they only show with a faulty server,
proxy or cache. Java is the worst of them. Bug 1 happens with a correct server.

## Suggested order

1. Swift `toJson`.
2. Java required fields and list nulls.
3. TypeScript and Python.

Fix them in a separate PR from the data layer, since they change behaviour for existing client users. When fixing, add the
cases to a suite that runs `fromJson`: `data_integration_tests/fixtures/store_cases.json` only exercises `fromStore`.
