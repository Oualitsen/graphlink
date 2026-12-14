# Data layer: round 14 fixes (Java integer literals beyond 32 bits)

**Status (2026-12-14): ready for implementation. No decision needed.**

Findings: `plans/data-layer-release-review.md`, "Round 14". Run on `main` with round 13 (#676) merged. A native command
holding tricky literals was generated in all six languages and the output compiled or read.

| # | Finding | Severity |
|---|---|---|
| R14-1 | Java: an integer literal beyond 32 bits in a native command (`3000000000`) is written without `L`; the generated client does not compile | Medium |
| L14-1 | TypeScript: an integer literal beyond 2^53 in a native command is rounded by JavaScript (`9007199254740993` sends `...992`), with no error | Low |

| # | Test gap |
|---|---|
| T1 | No native command in the test schemas holds an integer beyond 32 bits |

---

## R14-1. Java: `integer number too large` (Medium)

**Bug.** `javaLiteral` (`lib/src/serializers/java/java_data_serializer.dart:896`) renders every number with `'$value'`.
Java needs `L` on an integer literal outside the `int` range:

```java
GLDoc.of("long", 3000000000)            // generated: error: integer number too large
GLDoc.of("long", 3000000000L)           // needed
```

Measured: `javac` on the generated client, 2 errors (`3000000000` and `9007199254740993`). The other five compile or run:
Kotlin types a literal beyond `Int` as `Long` itself; Go, Dart, Python and TypeScript have one integer type. A value
beyond 64 bits is already turned into a double by the IR in every language.

Workaround today: `{"$numberLong": "3000000000"}`. But `{ "createdAt": { "$gte": 1700000000000 } }` is a natural
command (milliseconds), and it breaks the Java build.

**Fix.** In `javaLiteral`, an `int` outside `-2147483648..2147483647` gets `L`:

```dart
if (value is int && (value < -2147483648 || value > 2147483647)) return '${value}L';
```

It then reaches the driver as a `Long`, written as int64: the same as MongoDB's own reading of that JSON, and the same
as Kotlin.

## L14-1. TypeScript rounds a literal beyond 2^53 (Low)

`{ "big": 9007199254740993 }` is emitted as is, and JavaScript reads it as `9007199254740992`. This is the documented
TypeScript limit on `Long`, met in a literal instead of a value. Not fixed: one docs line under native commands,
"In TypeScript an integer literal beyond 2^53 is rounded; write it as `{"$numberLong": "..."}`."

## T1. A native command with a 64-bit integer literal

`native-queries` (all six): a native `count` with `{ "amount": { "$lt": 3000000000 } }` (in `native.graphql`), and the
test "a native command holds an integer literal beyond 32 bits": it counts the orders (all of them). In Java it fails
to compile today, which is the red step.

`tests.json`: the name under `native-queries`; `make parity` stays green.

## Order of work

1. T1 in the six languages (Java does not compile).
2. `javaLiteral`.
3. Run the `native-queries` suite in the six languages.
4. Docs line for L14-1 (`site/docs-src/data-layer.md`, native commands).
5. `CHANGELOG.md`: "Data layer (Java): an integer literal beyond 32 bits in a native command is written as a `long`;
   the generated client failed to compile."
