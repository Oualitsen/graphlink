# Data layer: round 7 fixes (hardening and cross-language unification)

**Status (2026-12-13): findings ready. Open decision: D17 (R7-1, D15, D16, D19 decided). Not ready for implementation until they are taken.**

Findings: `plans/data-layer-release-review.md`, "Round 7". Round 6 (#669) is merged. This round looks for two things:
places where the same input behaves differently from one language to another, and bugs missed or created by the
earlier rounds.

Rules as before: decisions in the IR, runtime templates in `*_data_runtime_constants.dart` and
`store_runtime_constants.dart`, IR tests first, then one integration test in all six MongoDB languages with its name in
`tests.json` (`make parity` stays green). A stored-document rule goes in `fixtures/store_cases.json`, which all seven
languages (Swift included) run. And the rule from round 6: **when one language needs a check or a form, every
language gets it** (Swift included), even when its driver or its types would not need it.

| # | Finding | Severity |
|---|---|---|
| R7-1 | A literal `null` in a native command is dropped by the binder: filters match more, `$set: null` does nothing, a `$match` stage disappears (all six). Decided: keep it | High |
| R7-2 | A decimal that Decimal128 cannot hold: Dart stores `0` or a wrong number, Python raises a raw `decimal.Inexact`, the others `INVALID_ARGUMENT` | Medium |
| R7-3 | Dates: the store, the native literal check and the six adapters accept different texts; `{"$date": {"$numberLong": ...}}` passes generation and then fails in all six | Medium |
| R7-4 | Java, Kotlin, TypeScript and Python adapters let some failures escape without a kind; Go and Dart wrap every one | Medium |
| R7-5 | Reads differ: an `Int` beyond 32 bits (read by 5 of 7), a decimal stored as a double (Go and Swift refuse it, against D5), a `Long` beyond 64 bits (Python reads it), NaN (Swift reads it) | Medium |
| R7-6 | Swift's store got the round-6 tags but none of the checks: it writes `{"$numberInt": "3000000000"}`, `{"$numberDouble": "nan"}`, unchecked ids and dates | Medium |
| R7-7 | TypeScript cannot read a `Long` beyond 2^53 that the other languages write | Low |
| R7-8 | A `Birthday` stored at another time of day reads as its UTC date, the day before for anything east of UTC (all seven, no error) | Low |
| R7-9 | `make store-typescript` runs the shell's `npm`, not `NODE_BIN`'s, on macOS make 3.81 (rewrote `package-lock.json` to v1 here) | Low |

---

## R7-1. A literal null in a native command is dropped (High)

**Bug.** `GLDbBinder.bind` drops every key whose value is `null`, and a map or list that becomes empty that way. That is
right for a slot (`{"$gl": "x"}` bound to null removes its key: documented), but the binder cannot tell a slot from a null
written in the command itself, so it drops those too. Run with the generated Python and TypeScript clients on MongoDB 7
(4 documents: `a1` A live, `a2` A deleted, `b1` B live, `b2` B deleted):

| Native command (no slot) | Expected | Got |
|---|---|---|
| `find` `{"deletedAt": null}` | a1, b1 | a1, a2, b1, b2 |
| `find` `{"status": "A", "deletedAt": null}` | a1 | a1, a2 |
| `find` `{"deletedAt": {"$eq": null}}` | a1, b1 | all four |
| `aggregate` `[{"$match": {"deletedAt": null}}]` | a1, b1 | the stage and then `pipeline` are dropped: raw `KeyError` (Python), raw `TypeError` (TypeScript) |
| `update` `{"$set": {"nick": null, "status": "B"}}` | nick cleared | `nick` unchanged, no error |
| `delete` `{"status": "A", "deletedAt": null}`, limit 0 | deletes a1 | deleted a2, a document already marked deleted |

`{"$in": ["A", null]}` loses its `null` the same way. Java, Kotlin, Go and Dart have the same `bind` (same code read),
so the bug is in all six. `glink` accepts all of these at generation.

**Decided (2026-12-13): (a) a `null` written in a native command is kept and sent to MongoDB, with MongoDB's meaning.**
No `$glIsNull`: in a filter, `{"f": null}` is MongoDB's own "null or missing", `{"$ne": null}` "has a value",
`{"$exists": false}` "missing only", `{"$type": "null"}` "explicitly null only". In an update, `{"$set": {"f": null}}`
stores `null` (`$unset` stays the other choice; D9 still refuses `null` on a required field). Considered and dropped:
refusing `null` in native filters and adding a `$glIsNull` marker.

**Fix (all six binders).** Keep what the command writes; drop only what a slot removes:

- A slot bound to null removes its key (as today), or its element in a filter list (as today: "a filter list (`$in`)
  still drops a null value").
- A map or a list left empty **because a slot removed its content** is removed (as today).
- A `null` written in the command is kept, wherever it is (filter, update, pipeline stage, list).

A way to do it: `resolve` returns a private "absent" marker for a slot bound to null, and `bind` / the list branch drop
only that marker; a literal `null` resolves to itself. Built commands are not affected: their templates hold only slots.

**Tests.**
- Command contract (`cases/binder_cases.json`, all six, U1): a native case whose plan holds a literal `null` in the
  filter and in `$set`, next to a slot bound to null: the bound command keeps the literal and drops the slot.
- `native-queries` (all six): "a literal null in a native filter is kept" (the `find` and the `$match` above).
- `native-writes` (all six): "a literal null in a native set clears the field", "a native delete with a literal null
  deletes only the matching documents".
- Schema: add the operations to `schema/native.graphql` and `schema/native_writes.graphql`.
- Docs (`site/docs-src/data-layer.md`, native commands): next to "A slot bound to null removes its key", say that a
  `null` written in the command is kept and keeps its MongoDB meaning, with the four filter forms above.

---

## R7-2. A decimal Decimal128 cannot hold (Medium)

**Bug.** `GLStore.decimal` accepts any decimal text. Decimal128 holds 34 significant digits and an exponent from -6176
to 6111. Each driver reacts on its own (measured on each library; Python and TypeScript also end to end):

| Input | Java, Kotlin | TypeScript | Go | Python | Dart |
|---|---|---|---|---|---|
| `1.0000000000000000000000000000000000001` (35 digits) | INVALID_ARGUMENT | INVALID_ARGUMENT | INVALID_ARGUMENT | raw `decimal.Inexact` | **stores `0`** |
| `12345678901234567890123456789012345` | INVALID_ARGUMENT | INVALID_ARGUMENT | INVALID_ARGUMENT | raw `decimal.Inexact` | **stores `0`** |
| `1e7000` | INVALID_ARGUMENT | INVALID_ARGUMENT | INVALID_ARGUMENT | raw `decimal.Overflow` | **stores `0`** |
| `1e-7000` | INVALID_ARGUMENT | INVALID_ARGUMENT | INVALID_ARGUMENT | raw `decimal.Inexact` | **stores a 340,000-digit negative number** |

Dart's `bson` 5.0.8 (`BsonDecimal128.convertDecimalToBinary`) turns any significand above 10^34 - 1 into zero and does
not check the exponent. No error is raised.

**Fix.** One rule in `GLStore.decimal` of all seven runtimes, before any driver: after removing leading zeros, at most 34
significant digits, and the exponent of the last digit between -6176 and 6111. Otherwise `INVALID_ARGUMENT`
(`"<text>" does not fit a 128-bit decimal (34 digits)`). The IR check of a native `$numberDecimal` literal uses the same
rule (`_checkTagContent` in `gl_grammar_native_extension.dart`). Trailing zeros count as digits: `1.000...0` with 35
digits is refused too, as every driver but Dart refuses it.

**Tests.** `errors` (all six): "a decimal beyond 34 digits is refused" (`INVALID_ARGUMENT`, nothing written). IR: a
native `$numberDecimal` literal with 35 digits is refused. Store fixture: the value goes in a new `unwritable` case.

**D15 decided (2026-12-13): (a), Dart keeps the scale.** Dart loses the scale of a decimal today. `12.50` is written as `12.5` and a `12.50` written by Java reads as
`12.5` in Dart (the `decimal` package keeps no scale; the README lists it as the one exception). The rule of round 6
says every language keeps the same store form.
- (a) **Recommended.** The Dart adapter encodes and decodes Decimal128 itself from the text (34-digit significand +
  exponent, about 60 lines in the runtime), so `12.50` stays `12.50` both ways, like the other five. The R7-2 check
  then also lives in that encoder. The README exception and the `1.25`-only cases go away.
- (b) Keep the exception, documented.

---

## R7-3. Dates: one input, several outcomes (Medium)

**Bug 1, lowercase `t` and `z`.** `GLStore.date` accepts `[Tt]` and `[Zz]` (RFC 3339 allows them). The adapters do not
agree:

| Text | Java, Kotlin, TypeScript | Go | Dart | Python |
|---|---|---|---|---|
| `2026-01-01T10:00:00z` | stored | INVALID_ARGUMENT | stored | raw `ValueError` (measured) |
| `2026-01-01t10:00:00Z` | stored | INVALID_ARGUMENT | INVALID_ARGUMENT | stored (measured) |

**Bug 2, the native literal check is looser than `GLStore.date`.** `_checkTagContent` accepts any fraction length, lower
case, and uses `DateTime.tryParse`, which accepts `2026-02-30` and rolls it to March 2. Measured with a native `find`
`{"at": {"$gte": {"$date": "2026-02-30T00:00:00Z"}}}`: TypeScript runs it as March 2 (and Dart parses it the same way);
Python raises a raw `ValueError`; Java and Kotlin raise a raw `DateTimeParseException` and Go `INVALID_ARGUMENT` (code
read).

**Bug 3, `{"$date": {"$numberLong": "<ms>"}}`.** Round 6 (R6-5) allows this form in a native command and the docs say
so. Every adapter reads the content of `$date` as a string, so it never runs: TypeScript `INVALID_ARGUMENT ... got
"[object Object]"` (measured), Python raw `AttributeError` (measured), Java and Kotlin raw `ClassCastException`, Dart
`DATABASE` (a `TypeError` caught by its catch-all), Go `INVALID_ARGUMENT` (code read).

**Fix.**
- One date rule, the same text in all seven `GLStore.date` and in the IR check: `^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{1,3})?(Z|[+-]\d{2}:\d{2})$`,
  the calendar and clock checks of today, milliseconds at most. See D16 for the case.
- The IR rewrites `{"$date": {"$numberLong": "<ms>"}}` into `{"$date": "<the same instant as RFC 3339 UTC>"}` at
  generation (next to `tagNumberLiterals`), so an adapter only ever sees the text form. The range is the one a date
  text can write: years 0000 to 9999.
- Each adapter's `$date` conversion stays as it is; with the rule above every parser accepts what reaches it.

**D16 decided (2026-12-13): (a), refuse them.**
- (a) **Recommended.** Refuse them (`INVALID_ARGUMENT`, the message says "use T and Z"). MongoDB itself never returns
  them, and every parser accepts the upper case.
- (b) Accept them and upper-case the text in `GLStore.date` before tagging.

**Tests.** `errors` (all six): "a date with a lowercase t or z is refused". IR (`native_ir_test.dart`): a native `$date`
literal of February 30, in lower case, or with 4 fraction digits is refused; a `{"$numberLong": "86400000"}` date is
rewritten to `1970-01-02T00:00:00Z`. `native-queries` (all six): "a native date literal in milliseconds runs".

---

## R7-4. Not every adapter failure has a kind (Medium)

**Bug.** README, "Errors": every refusal and failure is one type with a kind. Go wraps every error
(`glMongoError`), Dart too (`catch (e)` gives `DATABASE`). The others wrap only some types:

| Language | Wrapped | Escapes raw (seen in this round) |
|---|---|---|
| Java, Kotlin | `MongoException`, `IllegalArgumentException` | `DateTimeParseException`, `ClassCastException` |
| TypeScript | `MongoError`, `BSONError` | `TypeError` (R7-1 aggregate) |
| Python | `PyMongoError`, `InvalidId` | `ValueError`, `AttributeError`, `KeyError`, `decimal.Inexact` |

R7-1 to R7-3 remove today's triggers, but the contract should not depend on that.

**Fix.** Each adapter's `execute` ends with a catch-all, like Go:
- a failure while converting the command (a tag it cannot read, a conversion error of the language) is `INVALID_ARGUMENT`;
- anything else is `DATABASE`;
- the original error is the `cause`.

Python: also catch `ArithmeticError` (the `decimal` errors) as `INVALID_ARGUMENT`. Java and Kotlin: `DateTimeException`
and `ClassCastException` raised during conversion as `INVALID_ARGUMENT`.

**Test.** `errors` (all six): "a malformed tag sent to the adapter is an invalid argument". It calls the generated
`GLMongoAdapter.execute` directly with `{"find": "x", "filter": {"at": {"$date": {"x": 1}}}}` and expects
`INVALID_ARGUMENT`.

---

## R7-5. Reads that differ from one language to another (Medium)

Run through each language's `fromStore` with a probe fixture (no database), 50 documents:

| Stored value | Java, Kotlin | TypeScript | Python | Go | Dart | Swift | Should be |
|---|---|---|---|---|---|---|---|
| `age: 3000000000` (`Int`) | DECODE | read | read | read | read | read | DECODE |
| `balance: 12.5` (decimal stored as a double) | read | read | read | **refused** | read | **refused** | read (D5) |
| `visits: {"$numberLong": "9223372036854775808"}` | DECODE | DECODE | **read** | DECODE | DECODE | DECODE | DECODE |
| `score: {"$numberDouble": "NaN"}` | DECODE | DECODE | DECODE | DECODE | DECODE | **read** | DECODE |

- The `Int` row contradicts the docs ("Every read error names the entity and the field, ... an `Int` beyond 32 bits
  included").
- The decimal row contradicts D5 ("all six read it") and the docs. Go's `GLStoreReadDecimal` only accepts the tag. The test
  "a decimal stored as a double reads or names the field" accepts both outcomes, so it stayed green; D5 said to tighten it.

**Fix.**
- `readWhole` checks -2^31..2^31-1 in all seven; `readWide` checks 64 bits in Python.
- Go's `GLStoreReadDecimal` reads a double and an integer as the others do (shortest text, `2.0` reads `2`).
- Swift's `readReal` refuses NaN and the infinities; Swift's `readDecimal` reads a double (as D5, now seven).

**Tests.**
- Store fixture `invalid` (all seven at once): "an Int beyond 32 bits", "a Long beyond 64 bits", "a NaN Float".
- Store fixture `cases`: "a decimal stored as a double reads as its shortest text" (`store: 12.5`, `toStore: {"$numberDecimal": "12.5"}`).
- Tighten `edge-cases` "a decimal stored as a double reads or names the field" to require `1.5` in all six, as D5 said.

---

## R7-6. Swift's store has the tags but none of the checks (Medium)

**Bug.** Round 6 said `GLStore.whole` "checks the range in Java, Kotlin, TypeScript, Python, Go, Dart and Swift" and
that non-finite values stay refused. In Swift, `GLStore.swift`:

```swift
public static func real(_ value: Any??) -> Any? { tag("$numberDouble", glPresent(value).map { "\($0)" }) }
public static func whole(_ value: Any??) -> Any? { tag("$numberInt", glPresent(value).map { "\($0)" }) }
public static func oid(_ value: Any??) -> [String: Any?]? { tag("$oid", value) }
```

`whole(3000000000)` writes `{"$numberInt": "3000000000"}`, `real(.nan)` writes `{"$numberDouble": "nan"}`, and `oid`,
`date`, `decimal` and `day` check nothing. The six others refuse all of these with `INVALID_ARGUMENT`. The docs were
changed to list Swift as an exception instead.

**D17 (open): how Swift refuses.** Swift's store throws `GraphLinkDecodeError` on a read and has no error type for a write.
- (a) **Recommended.** Swift gets `GLDbException` with `GLDbErrorKind` (`INVALID_ARGUMENT`, `DECODE`), like the six:
  `toStore` becomes `throws`, a read throws `DECODE`. One error model in all seven.
- (b) `toStore` throws `GraphLinkDecodeError` too, with no kind.

**Fix.** Port the six checks to Swift: `oid`, `date` (R7-3 rule), `decimal` (R7-2 rule), `day`, `real` (finite),
`whole` (32 bits), `wide` (64 bits).

**Tests.** Store fixture `unwritable`: an `Int` beyond 32 bits, a NaN `Float`, an id that is not 24 hex digits, a date
that is not in the calendar. `toStore` must fail; that runs in all seven.

---

## R7-7. TypeScript cannot read a Long beyond 2^53 (Low)

A `Long` is a `number` in TypeScript. A value beyond 2^53 written by Java, Kotlin, Go, Python or Dart reads in TypeScript
as `DECODE` ("beyond 2^53 and cannot be read exactly"), and TypeScript cannot write one. This is documented. It is the
one case where a language's types decide what data it can read.

**D19 decided (2026-12-13): (b) keep `number`, document the limit.** Unification is about the generator: the
same rules, the same checks and the same stored form in every language. What a language's own types can hold is not
the generator's problem. No code change. In `site/docs-src/data-layer.md` ("Numbers"), make the note say why and what
happens: a JavaScript `number` is exact only up to 2^53; TypeScript refuses (`DECODE`, the field named) a stored `Long`
beyond that, written by another language, rather than round it, and refuses to write one (`INVALID_ARGUMENT`).

---

## R7-8. A Birthday stored at another time reads as its UTC date (Low)

`readDay` keeps the first 10 characters of the stored date. A birthday written by another program at local midnight in
Paris (`1984-02-28T23:00:00Z`) reads as `1984-02-28`, a day early. The same happens in all seven, with no error.
Proposed: refuse a stored `Birthday` that is not at 00:00:00Z (`DECODE`, the field named), as for any value that does
not fit its type. Store fixture `invalid`: "a birthday not at midnight". No decision needed unless you prefer to keep
reading it.

---

## R7-9. The TypeScript make targets run the wrong npm (Low)

`typescript/Makefile` sets `export PATH := $(NODE_BIN):$(PATH)`. On macOS make 3.81, a recipe without shell syntax
(`npm install --silent`) is run with make's own PATH, not the exported one, so it ran Node 10's `npm` here and rewrote
`package-lock.json` to lockfile v1 (restored). Fix: call `$(NODE_BIN)/npm` and `$(NODE_BIN)/npx` in the recipes, or
prefix them with `PATH="$(NODE_BIN):$$PATH"`.

---

## Checked, no problem

- The command templates (`GL_*` constants) are the same in all six languages for all seven test clients: the IR renders
  them once.
- The date text a read gives is the same in all six (`Z`, milliseconds only when there are some).
- `matchesAll`, `requireFilter`, `requireUpdate`, the read options and `limit(0)` (empty list, no database call) are the
  same in all six.
- In all seven, a read refuses null in a non-null list, an unknown enum value, the wrong JSON type, a missing required
  field or object, and a bad `$numberInt` text.
- D12 refuses `$min`, `$max`, `$currentDate`, `$push`, `$addToSet` and `stats.list.$[]` through a nullable parent. The
  upsert, `$replaceWith`, `$unset`/`$rename` of a required field and `$set: null` on a required field are refused as decided.
- Inserts never store a `null` key (the binder drops them), in every language.

## Order of work

1. R7-1 (binder, all six) with its contract case and tests.
2. R7-4 (adapter catch-all) with its `errors` test.
3. R7-2 and R7-3 together (one `GLStore` rule each for decimals and dates, the IR literal check, the `$date`
   milliseconds rewrite, the Dart Decimal128 encoder of D15).
4. R7-5 and R7-6 (readers, Swift checks) with the store fixture cases, after D17.
5. R7-7 (docs only); R7-8; R7-9.
6. Docs (`site/docs-src/data-layer.md`: native null rule, the date and decimal rules, the Swift exception removed, D5
   wording) and `CHANGELOG.md`.
