# Data layer: round 18 fixes (numbers are read by value, whatever their tag)

**Status (2026-12-14): ready for implementation. Decided with the user: no wrapper type, no strict read mode, limits
from the declared GraphQL type (not the target language's own int).**

Findings: `plans/data-layer-release-review.md`, "Round 18". Run on `main` with round 17 (#680) merged.

| # | Finding | Severity |
|---|---|---|
| R18-1 | TypeScript `fromStore` refuses its own `toStore` output for every `Long`: `{"$numberLong": "5"}` fails with `5 is beyond 2^53 and cannot be read exactly in TypeScript` | Medium |
| L18-1 | `fromStore` refuses a number tagged with another number type (`{"$numberLong": "42"}` for an `Int`), while the same value untagged, or read through an adapter, is accepted. All seven languages | Low |
| L18-2 | The error for text in a number field does not show it is text: `Expected an integer, got 42` for `"42"` (seen in Dart) | Low |

| # | Test gap |
|---|---|
| T1 | The TypeScript store runner passes every `toStore` result through `wire()`, which turns number tags into plain numbers before `fromStore`, and the fixture's `tagged numbers are read` case leaves its `Long` (`visits`) untagged. Nothing calls `fromStore` on a tagged `Long` |

Clean in this round (no change): `isNull` in element edits, objects stored as columns on upsert and replace, and 16
BSON number and date variants read through the real adapter in all six (see the review).

---

## The rule

**Writes stay as they are.** `toStore` writes the declared type: `Int` as `$numberInt`, `Long` as `$numberLong`, `Float`
as `$numberDouble`, `BigDecimal` as `$numberDecimal`. Every document the data layer saves is in that form, so a store
moved onto GraphLink gets the clean form as its documents are rewritten.

**Reads take the value, not the form.** A number field reads the same value from any of these:

- plain `42` (what the adapters pass, and relaxed Extended JSON)
- `{"$numberInt": "42"}`, `{"$numberLong": "42"}`, `{"$numberDouble": "42.0"}` (canonical Extended JSON:
  `toStore` itself, `mongoexport`, other drivers, Swift callers, which have no adapter)

The checks that already run on a plain value then decide. The limits come from the **declared GraphQL type**, the same
in every language, so a document is valid or not whatever language reads it:

| Field | Accepted | Refused (unchanged) |
|---|---|---|
| `Int` | whole number in 32 bits (also in Dart and Python, whose `int` is wider) | a fraction, beyond 32 bits |
| `Long` | whole number in 64 bits | a fraction, beyond 64 bits; TypeScript: beyond 2^53 (its own limit, documented) |
| `Float` | finite number | NaN, infinities |
| `BigDecimal` | any of the three tags, as today for plain numbers (`2.5`, a whole `5.0` reads `5`) | |

Still refused everywhere, as through the adapters today: `$numberDecimal` in an `Int`, `Long` or `Float` field, text,
epoch milliseconds for a date, `1` for a boolean.

Not doing: a `GLNumberLong` (or similar) wrapper type. The tag is a storage detail; a wrapper would change the entity
API in every language and would still have to accept plain numbers. Not doing a strict read mode either: it would block
reading existing stores, and writes already bring them to the clean form.

## R18-1. TypeScript cannot read its own `Long` (Medium)

```graphql
type Num @glEntity(name: "nums") {
  id: ID! @glId
  l: Long!
}
```

```ts
const stored = Num.toStore(n);   // { _id: ..., l: { $numberLong: '5' } }
Num.fromStore(stored);           // DECODE: Num.l: 5 is beyond 2^53 and cannot be read exactly in TypeScript
```

**Where.** `store_runtime_constants.dart:1035`, TypeScript `readWide`:

```ts
readWide: (value, path) => {
  const long = value !== null && typeof value === 'object' ? value['$numberLong'] : undefined;
  if (typeof long === 'string') {
    throw GLDbException.decode(`${path ? path + ': ' : ''}${long} is beyond 2^53 ...`);   // any $numberLong
  }
  return readInteger('$numberLong', value, path);
},
```

It treats every `$numberLong` as unsafe. That holds for what the TypeScript adapter passes (it tags only a driver
`Long`, `typescript_data_runtime_constants.dart:776`, which the driver returns only beyond 2^53), not for `toStore`, an
export or another driver. Through the adapter a `Long` reads fine, which is why the live probes passed.

**Fix.** Part of L18-1's unwrap: parse the tagged text, refuse only when it is not a safe integer
(`Number.isSafeInteger`), with the same message as today. `{"$numberLong": "9007199254740993"}` stays refused.

## L18-1. Another number tag (Low)

```graphql
type Person @glEntity(name: "people") {
  id: ID! @glId
  age: Int!
}
```

The generated Dart `fromStore` reads `age` with `GLStore.integer(GLStore.readWhole(json['age']))`. `readWhole` passes
`$numberInt` to `_untagged`, which unwraps only that key; `{"$numberLong": "42"}` goes on as a Map and `_integral` throws
`Expected an integer, got {$numberLong: 42}`.

| Stored `age` | Today | After |
|---|---|---|
| `42`, `42.0`, `{"$numberInt":"42"}` | 42 | 42 |
| `{"$numberLong":"42"}` | refused | 42 |
| `{"$numberDouble":"42.0"}` | refused | 42 |
| `{"$numberLong":"3000000000"}` | refused | refused: not in 32 bits |
| `{"$numberDouble":"42.5"}`, `42.5` | refused | refused: a fraction |
| `{"$numberDecimal":"42"}` | refused | refused |

GraphLink never writes such a value (it writes the declared type). It comes from another program: a Java `long`, a
`NumberLong(...)` in mongosh, a field that was a `Long` before. Through an adapter it reads (the driver gives a plain
number); passed as canonical Extended JSON to `fromStore` it is refused.

Run in Python, Go, TypeScript, Dart and Swift through the store fixture (12 cross-tag cases, all refused today). Java
and Kotlin were read, not run: the same single-tag `untag` (`store_runtime_constants.dart:510`, `:771`).

**Where.** `lib/src/serializers/store_runtime_constants.dart`, the read helpers of each language:

| Language | Helpers |
|---|---|
| Dart | `_untagged`, `readReal`, `readWhole`, `readWide`, `_readIntegral`, `readDecimal` (`:193`-`:246`) |
| Java | `untag`, `readReal`, `readWhole`, `readWide`, `readIntegral`, `readDecimal` (`:510`-`:573`) |
| Kotlin | `untag`, `readReal`, `readWhole`, `readWide` (`:771`-`:795`), `readDecimal` (`:810`) |
| TypeScript | `unwrapNumber` (`:921`), `readInteger` (`:934`), `readWide` (`:1036`), `readReal` (`:1043`), `readDecimal` (`:1059`) |
| Python | `_untag` (`:1262`), `read_real`, `read_whole`, `read_wide`, `_read_integral` (`:1271`-`:1289`), `read_decimal` (`:1311`) |
| Swift | `readNumber`, `readReal`, `readWhole`, `readWide` (`:1531`-`:1547`), `readDecimal` (`:1564`) |
| Go | `glUntagNumber` (`:1915`), `GLStoreReadReal`, `glReadIntegral`, `GLStoreReadWhole`, `GLStoreReadWide` (`:1935`-`:1967`), `GLStoreReadDecimal` (`:1973`) |

**Fix.** One unwrap per language: a one-key map whose key is `$numberInt`, `$numberLong` or `$numberDouble` gives its
number (`$numberDouble` parsed as a double, the two others as an integer), whatever the field's type. Everything after the
unwrap stays as it is: whole-number check, 32 or 64 bits, finite, TypeScript's 2^53. `readDecimal` uses the same unwrap
before its plain-number branches, then `$numberDecimal` as today.

## L18-2. Text shown as text (Low)

`"42"` in an `Int` field is refused (correct), but the message is `Expected an integer, got 42`. Quote a string in
these messages (`got "42"`), as Dart's `wide` already does for its own text input. Check the six other languages'
messages at the same time; only Dart was seen.

## Tests

In `data_integration_tests/fixtures/store_cases.json` (all seven runners read it), following the `tagged numbers are
read` case (`store` tagged, `toStore` the plain values the runners compare):

- `cases`:
  - `a Long tagged as written is read`: `visits` `{"$numberLong": "5"}`. Red in TypeScript today (R18-1).
  - `a number tagged with another number type is read`: `age` `{"$numberLong": "42"}`, `visits` `{"$numberInt": "5"}`,
    `score` `{"$numberLong": "3"}`, `balance` `{"$numberInt": "5"}`. Red in all seven today (L18-1).
  - `a whole double tag is read as an integer`: `age` `{"$numberDouble": "42.0"}`, `visits` `{"$numberDouble": "5.0"}`.
    Red in all seven today.
- `invalid`: `age` `{"$numberLong": "3000000000"}`, `age` `{"$numberDouble": "42.5"}`, `age` `{"$numberDecimal": "42"}`,
  `visits` `{"$numberDecimal": "5"}`, `score` `{"$numberDecimal": "1.5"}`. Green today and after.
- TypeScript's 2^53 limit is already covered by `edge-cases.test.ts` "a long beyond the double precision reads exactly"
  (and its twins in the other languages); it must stay green. No new language-only test.

T1: the round trip in every runner also calls `fromStore` on the `toStore` result **as returned**, without `wire()`
(TypeScript `store-serialization.test.ts:73` today wires it first). Red in TypeScript for every case with a `Long`.

## Docs

`site/docs-src/data-layer.md`, "Stored values": a number is read by its value, plain or with any of `$numberInt`,
`$numberLong`, `$numberDouble`; the declared GraphQL type decides what is accepted (an `Int` is 32 bits in every
language). Writes always use the declared type.

## Order of work

1. The fixture cases and T1 (red: TypeScript for R18-1, all seven for L18-1).
2. The unwrap in the seven runtimes (fixes R18-1 and L18-1); L18-2 messages.
3. `make -C data_integration_tests store`.
4. Docs, and `CHANGELOG.md`: "Data layer: TypeScript `fromStore` reads a `Long` written by `toStore`; every language
   reads a number tagged with another number type (`{"$numberLong": "42"}` for an `Int`) when the value fits, as it
   does untagged."
