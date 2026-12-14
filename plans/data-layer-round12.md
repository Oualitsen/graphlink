# Data layer: round 12 fixes (Dart loses a refused `findOneAndUpdate`)

**Status (2026-12-14): ready for implementation. No decision needed.**

Findings: `plans/data-layer-release-review.md`, "Round 12". Run on `main` with round 10 (#674) merged. Checked on a
throwaway MongoDB 7 with the generated Dart and Python clients. Not a driver fault: the generated Dart adapter already
checks the same server response for native `findAndModify`, and forgets it for the two entity operations.

| # | Finding | Severity |
|---|---|---|
| R12-1 | Dart: a `findOneAndUpdate` or `findOneAndDelete` the server refuses returns `null` ("nothing matched") instead of throwing | Medium |

| # | Test gap |
|---|---|
| T1 | `DUPLICATE_KEY` is tested on an insert only, never on an update or a `findOneAndUpdate` |

---

## R12-1. Dart swallows a refused `findOneAndUpdate` / `findOneAndDelete` (Medium)

**Bug.** `mongo_dart`'s `modernFindAndModify` does not throw when the server refuses the command; it returns the
server response with `ok: 0`. The generated Dart adapter reads only `found.value`, which is null, so the operation
returns `null`. Measured, `users` with a unique index on `user_name`:

| Call | Dart | Python (same for the others) |
|---|---|---|
| `renameUser(filter: {name: "ann"}, patch: {name: "bob"})`, bob exists | returns `null` | `DUPLICATE_KEY` |
| `renameUser(filter: {name: "bob"}, patch: {ageUpdate: {inc: 1}})`, `age` stored as a string | returns `null` | `DATABASE` |
| `banUsers` with the same two calls (`updateMany`) | `DUPLICATE_KEY` / `DATABASE` | same |

Nothing is written, so no data is damaged. But the caller reads "no document matched" and the error is lost, e.g. a
rename onto a taken unique e-mail looks like "user not found".

**Where.** `lib/src/serializers/dart/dart_data_runtime_constants.dart:590` (`findOneAndUpdate`) and `:600`
(`findOneAndDelete`). The native path at `:672` already does it right:

```dart
if (found.serverResponse['ok'] != 1.0) {
  throw GLDbException('findAndModify failed: ${found.serverResponse['errmsg']}',
      kind: found.serverResponse['code'] == 11000 ? GLDbErrorKind.duplicateKey : GLDbErrorKind.database);
}
```

**Fix.** Move that check into one helper, `_found(FindAndModifyResult found)`, returning
`{'document': ...}` or throwing, and use it in the three places (`findOneAndUpdate`, `findOneAndDelete`, native
`findAndModify`). Give it the cause too, as `_check` does for writes, so the driver's response is not lost.

## T1. `DUPLICATE_KEY` on updates

`errors` (all six), with a unique index on the stored name in the test's setup:
- "a duplicate key on an update is DUPLICATE_KEY": `banUsers` renaming `ann` to `bob`.
- "a duplicate key on findOneAndUpdate is DUPLICATE_KEY": `renameUser`, same rename. Red in Dart today.
- "a refused findOneAndUpdate throws": `renameUser` with `inc` on a stored string is `DATABASE`. Red in Dart today.

`tests.json`: the three names under `errors`; `make parity` stays green.

## Order of work

1. T1 in the six languages (red in Dart).
2. The Dart helper and its three uses.
3. Run `make -C data_integration_tests` for `errors` in the six languages.
4. `CHANGELOG.md`: "Data layer (Dart): a `findOneAndUpdate` or `findOneAndDelete` refused by the server (duplicate key,
   update error) now throws `GLDbException` instead of returning `null`."
