# Data layer: round 8 fixes (what the tests missed)

**Status (2026-12-13): findings ready. No decision needed (each fix below is the recommended one; say so if you prefer
another).**

Findings: `plans/data-layer-release-review.md`, "Round 8". Round 7 (#671) is merged. This round looked at the tests
themselves: what they check, what they let through, and what a rule of round 7 left untested. Every finding below was
measured on the generated code (store output of all seven languages regenerated in a scratch copy, the store fixture run
through harnesses that print the error type and kind). Nothing comes from a driver or from MongoDB.

Rules as before: decisions in the IR, runtime templates in `*_data_runtime_constants.dart` and
`store_runtime_constants.dart`, one test in all six MongoDB languages with its name in `tests.json` (`make parity`), a
stored-document rule in `fixtures/store_cases.json` (all seven).

| # | Finding | Severity |
|---|---|---|
| R8-1 | A stored value of the wrong JSON type gives a raw error in TypeScript (any non-list where a list goes: `TypeError`) and Python (string, ID and string-list fields: pydantic `ValidationError`), also through the client; the other five give `DECODE` | Medium |
| R8-2 | Kotlin: storing an unknown enum value raises a raw `IllegalArgumentException`; the other six give `INVALID_ARGUMENT` | Medium |
| R8-3 | A date in year 0000, or whose offset moves it out of 0001 to 9999 in UTC, passes the rule (all seven) and the IR, then fails in the Python adapter only | Low |

Test gaps (no bug of their own, they let the findings above through):

| # | Gap |
|---|---|
| T1 | The store runners of all seven languages accept any exception for `invalid` and `unwritable`, so a raw error passes |
| T2 | The wrong-type cases cover one list (`tags`); no enum, date, object or nested list, no ID |
| T3 | Two edge-case tests still accept either outcome after round 7 made the outcome fixed |
| T4 | Each round-7 rule is tested with one or two values; the edges (34 digits, exponent limits, leap days, offsets) are not locked |
| T5 | Swift's `GLStore.real` (NaN, infinities) and `wide` (an unsigned value beyond 64 bits) have no test: the JSON fixture cannot carry these values |

---

## R8-1. Wrong JSON type in a stored document: raw errors in TypeScript and Python (Medium)

**Bug.** Round 7 says every refusal is a `GLDbException` with a kind. 33 wrong-type documents (each list field given a
string or a document, a nested list given a string, a string field given a list, a document or a number, an ID given a
number, ...) through `fromStore` of all seven:

| Language | Result |
|---|---|
| Java, Kotlin, Go, Dart, Swift | `DECODE`, all 33 |
| TypeScript | raw `TypeError` for all 21 list cases (`(json["tags"] as unknown[]).map(...)` has no check) |
| Python | raw pydantic `ValidationError` for 9: a `String` or `ID` field (no check, pydantic validates) and a `[String]` list (passed as is) |

The generated queries call `fromStore` without a wrapper (`GLDbBinder.documents(result).map((d) => User.fromStore(d))`,
`[User.from_store(d) for d in ...]`), so a `find` raises the same raw error.

**Fix.**
- TypeScript (`typescript_serializer.dart`, `listFromJson`): in store reads, check the value is an array before `map`
  (a `GraphLinkJson.expectList(value, path)` like `expectString`), `DECODE` naming the field.
- Python (`python_serializer.dart`): add `str` to `_plainTypeChecks` (`expect_str`), and check the list itself
  (`expect_list`) in store reads, also for a list of plain values.
- Both only in store reads (`storing`), as the other checks there.

**Tests.** T1 and T2.

---

## R8-2. Kotlin: an unknown enum value is stored with a raw exception (Medium)

**Bug.** Kotlin's generated enum has `fun toStore(): String = toJson()`, and `toJson()` throws
`IllegalArgumentException("Status.unknownValue__ cannot be serialized")`. Java's `toStore()` throws
`GLDbException` (`INVALID_ARGUMENT`); TypeScript, Python, Go, Dart and Swift too. Measured: the three `unwritable` enum
cases raise `IllegalArgumentException` in Kotlin. A create, an update or a filter with that value raises it through the
client.

**Fix.** `kotlin_serializer.dart`: `toStore()` throws `GLDbException` (`INVALID_ARGUMENT`) on the fallback value, like
Java. `toJson()` stays as it is (API side).

**Tests.** T1 (the three `unwritable` enum cases then check the kind).

---

## R8-3. Dates outside 0001 to 9999 in UTC (Low)

`GLStore.date` and `GLStore.day` of all seven accept `0000-01-01T00:00:00Z` and `0001-01-01T00:00:00+01:00` (which is
year 0000 in UTC). The IR rewrites `{"$date": {"$numberLong": "-62167219200000"}}` to `0000-01-01T00:00:00Z` (an IR
test expects it). The Python adapter cannot convert these (`datetime` starts at year 1): measured `ValueError` for year
0000 and `OverflowError` for an offset past either end, both reported as `INVALID_ARGUMENT` by its catch-all. Java,
Kotlin, TypeScript, Go and Dart write them. So the generator accepts a value that one of its own adapters cannot write.

**Fix.** One range for the instant in UTC, offset applied: `0001-01-01T00:00:00Z` to `9999-12-31T23:59:59.999Z`, in all
seven `GLStore.date` / `GLStore.day` and in the IR (`_firstMillisecond` becomes `-62135596800000`).

**Tests.** Store fixture `unwritable`: "a date in year 0000", "a date whose offset moves it past 9999". IR
(`native_ir_test.dart`): `-62135596800001` refused, `-62135596800000` rewritten to `0001-01-01T00:00:00Z` (replaces
the `0000` expectation).

---

## T1. The store runners accept any exception (all seven)

`StoreSerializationTest.java` / `.kt` (`assertThrows(RuntimeException/Exception)`), `store-serialization.test.ts`
(`toThrow()`), `test_store_serialization.py` (`assertRaises(Exception)`), `store_serialization_test.dart`
(`throwsA(anything)`), `store_serialization_test.go` (`err == nil`), Swift `StoreTests/main.swift` (`catch { return }`).
This is how R8-1 and R8-2 passed.

**Fix.** `invalid`: `fromStore` must raise the language's `GLDbException` (`GLDbError` in Go) with kind `DECODE`.
`unwritable`: `toStore` must raise it with kind `INVALID_ARGUMENT`. `fromJsonMayRefuse` keeps accepting any error from
`fromJson` (API side). README, "Fixtures": say so.

## T2. Wrong-type cases for every kind of field

Add to `invalid` (all seven): a string where an enum list, a date list, an object list (`previous`) and a nested list
(`matrix`) go; a document where a string list goes; a string where a nested list's inner list goes; a number where an
`ID` goes; a list where a string goes; a string where a `children` list of an embedded type goes. With T1 these catch
R8-1.

## T3. Edge-case tests that still accept two outcomes

- "an int beyond 32 bits reads exactly or names the field" accepts a read; since R7-5 it must be `DECODE` naming
  `stock` in all six. Rename: "an int beyond 32 bits in the store is DECODE".
- "a long beyond the double precision reads exactly or names the field" accepts an error in every language; it must
  read `9007199254740993` exactly in Java, Kotlin, Python, Go and Dart, and be `DECODE` naming `hits` in TypeScript
  (D19). Rename: "a long beyond the double precision reads exactly".
- "a decimal stored as a double reads or names the field" now requires the read: rename "a decimal stored as a double
  reads as its text".

`tests.json` and the six files together (`make parity`).

## T4. The edges of the round-7 rules

Measured today in all seven: 31 valid edge values written and 37 invalid ones refused, the same in every language, and
the IR literal check agrees with the runtime on all of them. Nothing locks it. Add a `writable` section to the store
fixture (`fromJson(json)` then `toStore` must succeed; README) and put the edges in it and in `unwritable`:
- decimals: 34 digits (`1234567890123456789012345678901234` and negative), leading zeros
  (`0000000000000000000000000000000000000012.5`), `1E+6111`, `1E-6176`, `0E-6176` written; `1E+6112`, `1E-6177`, 35
  digits with trailing zeros refused;
- dates: `2024-02-29`, `2000-02-29`, offsets `+14:00`, `-12:00`, `+00:00`, one and two fraction digits written;
  `2100-02-29`, `1900-02-29`, `2026-04-31`, hour `24`, minute `60`, second `60`, offset `+24:00` and `+05:60`, a space
  for `T`, no seconds, `+0500` refused;
- days (`Birthday`): `2024-02-29` written; `2100-02-29`, `2026-1-01`, a full date-time, `20260101` refused.

## T5. Swift's number checks

Swift has no adapter suite, and the fixture cannot carry NaN or a number beyond 64 bits. Add to `StoreTests/main.swift`
direct checks: `GLStore.real(Double.nan)`, `.infinity`, `-.infinity`, `GLStore.wide(UInt64.max)` and
`GLStore.whole(1.5)` throw `GLDbException` `INVALID_ARGUMENT`.

---

## Checked, no problem

- The six binders, with literal nulls (R7-1): the contract cases run in all six and the new native tests check the
  stored `null` (key present, value null), not a missing key.
- Number tags in native commands: the IR accepts `"05"`, `"-0"`, `"+5"`, `".5"`, `"5."`, `"+.5e-3"` and refuses `NaN`,
  `Infinity`, `1e400`; every adapter parses what the IR accepts.
- The kinds of every other `invalid` and `unwritable` fixture case: Java, Go, Dart and Swift give the right kind for all
  of them (Java's `fromJson` refusal of an `Int` beyond 32 bits is the allowed `fromJsonMayRefuse`).
- R7-9 (TypeScript make targets) is fixed. No test is skipped or disabled in any of the six.

## Order of work

1. T1 and T2 first (they fail today), then R8-1 and R8-2 make them pass.
2. R8-3 with its fixture and IR cases, then T4 and T5.
3. T3 (renames and tightening, `tests.json`).
4. Docs (`site/docs-src/data-layer.md`: the date range 0001 to 9999) and `CHANGELOG.md`.
