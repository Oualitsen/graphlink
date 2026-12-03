# `toJson` / `fromJson` bugs

Found 2026-12-03 while building `toStore` / `fromStore` (#589).

## Status

| Item | State |
|---|---|
| Java accepts `null` for required values | fixed: client type constructors check them |
| Java accepts `null` list elements | won't fix |
| TypeScript accepts a fraction for `Long` | fixed in #590 |
| TypeScript accepts a missing enum | fixed |
| Python coerces strings and accepts `null` enum elements | open |
| Swift writes `"unknownValue__"` in `toJson` | by design (API) |
| Unknown enum values in the store form | fixed in #591: rejected in all seven languages |
| Fields of a fragment under `@include` / `@skip` generated as non-null | fixed in #592 |

The open item is in `fromJson`. `toStore` / `fromStore` reject these inputs.

## How they were checked

The bad inputs below were run through `fromJson` (and `fromJson` then `toJson` for the unknown enum) in the classes
generated from `data_integration_tests/schema/store.graphql`, with a `mongodbConfig`-only config (client mode), in all
seven languages. Server-mode output and REST types were **not** tested.

## Results

"Accepted" means the input decodes without an error. The table shows the behaviour when found; see Status.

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

## The bugs

### 1. Java accepts `null` for required values (fixed)

- **Cause:** a Java cast lets `null` through, and `Status.fromJson(null)` returns `null`; only getters checked.
- **Fix:** client type constructors (compact constructors for records) call `Objects.requireNonNull(value, "Type.field")`.
  Server output is unchanged.
- **Needed first:** fields under `@include` / `@skip` on a fragment, and operation root fields with them, were generated
  as non-null, so the check would have rejected valid responses. They are nullable now (all languages, in the IR), as are
  the shared interface fields above them.
- **Won't fix: `null` list elements** (`[String!]`, `[Status!]`, `[Ref!]`). Decided 2026-12-03: no per-element check in
  Java `fromJson`; a bad element fails at runtime where it is used.

### 2. TypeScript accepts a missing enum (fixed)

- **Cause:** a missing or `null` enum reaches `fromJson`, which falls back to `unknownValue__`.
- **Fix:** client `fromJson` requires a string (`expectString`) before the fallback, for fields and list elements.
  Unknown strings are still read as `unknownValue__`. Server output is unchanged.
- **Fixed: fraction for `Long`.** `fromJson` now uses `expectWholeNumber`, which rejects `1.5` and still accepts values
  beyond 2^53 (`fromStore` keeps rejecting those). The table above shows the behaviour before the fix.

### 3. Python coerces strings and accepts `null` enum elements

- **Cause:** built-in numbers and booleans are left to pydantic, which converts `"5"` and `"true"`
  (`plainFromJson` in `lib/src/serializers/python/python_serializer.dart`).
- **Fix:** run the `expect_int` / `expect_float` / `expect_bool` checks outside the store form too. The `null` enum
  element needs its own check.

## Severity

A GraphQL server that follows its schema never sends these inputs; they only show with a faulty server, proxy or cache.

## Suggested order

Python is what is left.

Fix it in a separate PR from the data layer, since it changes behaviour for existing client users. When fixing, add the
cases to a suite that runs `fromJson`: `data_integration_tests/fixtures/store_cases.json` only exercises `fromStore`.

## Known limitation, by design: Swift unknown enum values

Not a bug. It was first listed here as one.

With `strictEnums: false`, `fromJson` reads an undeclared enum value as `unknownValue__`. Writing it back with `toJson`
throws in the other six languages; Swift writes the literal `"unknownValue__"`, because `toJson()` is non-throwing across
the generated code and making it `throws` would force a `try` at every call site. Documented in
`site/docs-src/swift-client.md` ("Unknown enum values"), `site/docs-src/configuration.md` and the CHANGELOG.

- **Gain:** serializing a decoded object never fails, and the result reads back as `unknownValue__`.
- **Cost:** if the value is sent, directly or inside an input built from a response, the request leaves the client and a
  validating GraphQL server rejects it. A server that does not validate enums could store the literal (not tested).
- **Store form:** not affected, see below.

## Unknown enum values in the store form (fixed)

Decided 2026-12-03: unknown values stay tolerant in the API (GraphQL and REST) and fail for databases. Each enum of the
store types now has its own `toStore` / `fromStore`, which accept only the declared values. Before this, six languages
read an unknown stored value as `unknownValue__` and failed only when writing it back. Swift `toStore()` now throws.
