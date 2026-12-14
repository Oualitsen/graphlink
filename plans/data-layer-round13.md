# Data layer: round 13 fixes (Dart counts and distinct hide server errors)

**Status (2026-12-14): ready for implementation. No decision needed.**

Findings: `plans/data-layer-release-review.md`, "Round 13". Run on `main` with round 12 (#675) merged. A follow-on to
R12-1: every operation was sent a filter the server refuses (`regex: "("`, "Regular expression is invalid"), on a
throwaway MongoDB 7. The refusal is MongoDB's; the finding is that Dart turns it into a normal answer.

| # | Finding | Severity |
|---|---|---|
| R13-1 | Dart: a `count` (entity or native) or a native `distinct` the server refuses returns `0` / `[]` instead of throwing | Medium |

| # | Test gap |
|---|---|
| T1 | No test sends a command the server refuses to a read; `DATABASE` is checked on writes only |

---

## R13-1. Dart `count` and `distinct` return `0` and `[]` on a server error (Medium)

**Bug.** `mongo_dart`'s `modernCount` and `modernDistinct` do not throw on `ok: 0`; they return a result whose `count`
is 0 and whose `values` are empty. The generated Dart adapter reads those without checking. Measured:

| Call, filter `name: {regex: "("}` | Dart | Python, TypeScript |
|---|---|---|
| `countUsers` (entity `count`) | `0` | `DATABASE` |
| native `count` | `0` | not run |
| native `distinct` | `[]` | not run |
| `findUsers`, `findUser`, `userNames`, `hasUser`, native `aggregate` | `DATABASE` | `DATABASE` |
| `banUsers`, `deleteUsers`, `renameUser`, `popUser` | `DATABASE` | `DATABASE` |

A wrong answer with no error: "0 users match" when the query never ran.

**Where.** `lib/src/serializers/dart/dart_data_runtime_constants.dart`:
- `:561` entity `count` (`modernCount`).
- `:636` native `distinct` (`modernDistinct`).
- `:643` native `count` (`modernCount`).

These are the only driver calls left unchecked: `find` and `aggregate` throw themselves, writes go through `_check`,
`findAndModify` through the check added in round 12.

**Fix.** `CountResult` and `DistinctResult` carry `success`, `errmsg` and `code` (mongo_dart's `BasicResult`). Add one
helper next to `_check`, used at the three places:

```dart
T _checkCommand<T extends BasicResult>(T result, String name) {
  if (!result.success) {
    throw GLDbException('$name failed: ${result.errmsg}',
        kind: result.code == 11000 ? GLDbErrorKind.duplicateKey : GLDbErrorKind.database);
  }
  return result;
}
```

If round 12's `findAndModify` check can use the same helper, use it there too, so there is one rule.

## T1. A refused read is `DATABASE`

`errors` (all six):
- "a refused count is DATABASE": `countUsers` with `name: {regex: "("}`. Red in Dart today.
- "a refused native distinct is DATABASE": a native `distinct` with a regex slot, given `"("`. Red in Dart today.
- "a refused find is DATABASE": `findUsers` with the same filter (green everywhere, keeps it so).

`tests.json`: the three names under `errors`; `make parity` stays green. The native `distinct` needs an operation with a
query slot in `native.graphql` (e.g. `customersLike(re: String!): [String!]!` with
`{ "distinct": "orders", "key": "customerId", "query": { "customerId": { "$regex": {"$gl": "re"} } } }`).

## Order of work

1. T1 in the six languages (red in Dart).
2. The Dart helper and its three uses.
3. Run the `errors` suite in the six languages.
4. `CHANGELOG.md`: "Data layer (Dart): a count or a native distinct the server refuses now throws `GLDbException`
   instead of returning `0` or an empty list."
