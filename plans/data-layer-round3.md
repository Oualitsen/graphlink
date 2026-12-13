# Data layer: round 3 fixes

Findings: `plans/data-layer-release-review.md`, "Round 3". Tests: the last four tests of the `edge-cases` suite
(`tests.json`), the same in all six languages. Fix the generator until they pass. Do not change the tests.

Rules as before: decisions in the IR with an IR test first; runtime templates in `*_data_runtime_constants.dart` and
`store_runtime_constants.dart`; the same behaviour in every language.

---

## R3-1. Slots in expression places: classify by stage, refuse what is not known (most severe)

**Bug.** `_markExpressions` (`gl_grammar_native_extension.dart`) marks a slot as `$literal` only inside the stages of
`_expressionStages` and under `$expr`. Two problems:

1. **Missed places.** An argument is still read as a field path in `$facet` (its sub-pipelines), `$lookup` (`let`, and
   the stages of `pipeline`), `$unionWith` (`pipeline`), `$sortByCount`, `$setWindowFields` (`partitionBy`, `output`),
   `$bucketAuto` (`groupBy`, `output`), `$graphLookup` (`startWith`) and `$fill` (`output.*.value`). With `s = "$status"`
   the test reads `PAID`, `NEW` instead of `$status`; with `"$$ROOT"` it reads the whole document.
2. **Wrong places (regression from R2-1).** `$bucket` is in `_expressionStages`, so every slot under it is wrapped,
   `boundaries` and `default` included. MongoDB needs a plain array there:
   `The $bucket 'boundaries' field must be an array, but found type: object`. A pipeline update with a `$unset` stage
   has the same problem (`$unset` takes field names, not expressions).

**Fix.** Replace the stage set with a table: for each stage, which of its keys are expressions, which are
sub-pipelines, and which are plain values.

| Stage | Expressions | Sub-pipelines | Plain values |
|---|---|---|---|
| `$set`, `$addFields`, `$project`, `$replaceRoot`, `$replaceWith`, `$redact`, `$group`, `$sortByCount` | the whole stage | | |
| `$bucket` | `groupBy`, `output` | | `boundaries`, `default` |
| `$bucketAuto` | `groupBy`, `output` | | `buckets`, `granularity` |
| `$facet` | | every value | |
| `$lookup` | `let` | `pipeline` | `from`, `localField`, `foreignField`, `as` |
| `$unionWith` | | `pipeline` | `coll` |
| `$setWindowFields` | `partitionBy`, `output` | | `sortBy` |
| `$graphLookup` | `startWith` | | the rest |
| `$fill` | `output.*.value` | | the rest |
| `$match` | under `$expr` | | the rest |
| `$sort`, `$limit`, `$skip`, `$sample`, `$count`, `$unwind`, `$unset`, `$densify` | | | the whole stage |

A sub-pipeline is walked with the same table. A pipeline update (`u` as a list) and a `findAndModify` pipeline use it
too, so `$unset` there stops being wrapped.

A slot in a stage that is not in the table is refused at generation time:
`a(s): an argument in $geoNear is not supported, write the value in the command`. Nothing is guessed.

**IR tests first** (`test/data_layer/native_ir_test.dart`, group "expression places"): one case per row of the table,
the unknown-stage refusal, and `$unset` in a pipeline update not being wrapped.

**Docs** (`site/docs-src/data-layer.md`, "Native queries and writes"): replace "(`$set`, `$group`, `$project`, ...)" with
"in any stage", and add the refusal of unknown stages.

**Tests:** "a string argument of any aggregation stage is a literal", "a list argument is the boundaries of a bucket
stage".

## R3-2. A null argument inside an expression list (decided, D6: refuse at generation time)

**Problem.** A slot bound to null removes its key, and inside a list it removes the element. In an expression that moves
the other arguments:

```graphql
labels(sep: String): [Label!]! @glData(native: """
  { "aggregate": "orders", "pipeline": [
      { "$project": { "label": { "$concat": ["$customerId", {"$gl": "sep"}, "$status"] } } } ] }
""")
```

`sep: null` sends `["$customerId", "$status"]`: the label is `c1PAID`, without a word. With `$subtract` or `$cond` the
server refuses the command (`$subtract takes exactly 2 arguments`). Generation accepts it today.

**Rule.** In an expression place (the places of R3-1), a slot that has a list anywhere between it and its stage must be
non-null. "Anywhere" matters: `["a", {"$toUpper": {"$gl": "x"}}]` with `x` null empties the inner object, which the binder
then drops from the list, so the list shifts the same way.

Non-null means the argument's type is non-null, and for a dotted slot (`{"$gl": "input.sep"}`) every step of the path.

Not affected:

- A slot that is the whole value of a field (`"$set": { "x": {"$gl": "x"} }`): null still means "leave `x` alone", as the
  test "leaves what a null argument names" checks.
- Lists outside expression places (`"$in": [ {"$gl": "a"}, {"$gl": "b"} ]` in a filter): null still drops the value.
  Nothing moves there.
- A list argument used whole (`"$in": {"$gl": "statuses"}`): it is not inside a list.

### Steps

1. **IR, in `gl_grammar_native_extension.dart`.** Do it in the walk of R3-1 (after R3-1, it decides what an expression
   place is). The walk carries one more flag, `inList`, set when it enters a list inside an expression place. On a slot
   with `expression && inList`, look up the argument (and the path for a dotted slot) and fail if it is nullable:
   `labels: sep is nullable and sits inside a list of an expression, where null would remove it and move the values
   after it; declare it non-null (String!)`.
   A sub-pipeline (`$facet`, `$lookup.pipeline`, `$unionWith.pipeline`) is a list of stages, not an expression list:
   reset `inList` when the walk starts a stage.
2. **IR tests first**, in `test/data_layer/native_ir_test.dart`, group "null in expression lists":
   - refused: a nullable slot as a direct element (`$concat`), nested in an element (`$toUpper` inside `$concat`), in a
     pipeline update (`u` as a list), in a `$lookup` sub-pipeline, and a dotted slot whose input field is nullable;
   - accepted: the same with `String!`, a nullable slot as the whole value of a `$set` field, a nullable slot in a filter
     `$in` list, a nullable list argument used whole;
   - the message names the operation and the argument.
3. **Runtime: no change.** The binders keep dropping null elements from lists; after this rule, that only happens in
   filters.
4. **Schema fixtures.** Check that no operation in `data_integration_tests/schema/` or `examples/` breaks the new rule
   (generate every config once). Fix the schema if one does, not the rule.
5. **Docs** (`site/docs-src/data-layer.md`, "Native queries and writes"), next to "A slot bound to null removes its
   key": "inside a list of an expression (`$concat`, `$subtract`, `$cond`, ...) that would move the other values, so an
   argument there must be non-null; `glink` refuses a nullable one."

**Tests:** IR only (the refused schema does not generate). No integration test: the existing native suites must stay
green.

## R3-3. A native upsert can insert a document no client can read (decided, D7: same check as declared upserts)

**Problem.** A declared upsert must set every required field through its patch or filter (`_requireInsertable`).
A native upsert has no such check. The suite's own `saveTotals`
(`{"q": {"_id": ...}, "u": [ {"$set": {"total": ...}}, {"$set": {"paidAt": "$$NOW"}} ], "upsert": true}`) inserts an
`Order` without `status`, `items` and `createdAt`, all required. Every later read of that order fails.

**Decided.** Apply the declared rule to native upserts (`update` with `"upsert": true`, `findAndModify` with
`"upsert": true`), at generation time. A required field counts as set when:

- the update writes it with a non-null argument or a value written in the command (`$set`, `$setOnInsert`, `$push`,
  `$addToSet`, `$inc`, `$min`, `$max`, `$mul`, `$currentDate` in a classic update; the keys of `$set` / `$addFields` in a
  pipeline), or
- the query holds an equality on it (`"status": "NEW"` or `"status": {"$gl": "status"}` with a non-null argument).

A pipeline stage the IR cannot read (`$replaceWith`, `$replaceRoot`, `$project`, `$unset`) makes the check fail with
"cannot tell what an upsert inserts; use `$set`". Then fix the test fixture: `saveTotals` sets `status`, `items` and
`createdAt` with `$setOnInsert` (classic update) or `$ifNull` in the pipeline.

Other option: document that a native upsert is unchecked. Simpler, but it is the same hole the declared upsert closed.

**Tests:** IR tests for each counted source and the refusal; the existing "runs a pipeline and upserts" test stays and
reads the inserted order back (add `orderById(missing)` to it in all six languages).

## R3-4. An Int with a fraction (TypeScript) and a float read as an int (Go)

**Bug.** TypeScript's `number` accepts `1.5` for an `Int`. `createCustomer({ score: 1.5 })`, `matrix: [[1, 2.5]]` and the
patch `{ score: 2.5 }` are stored as doubles, and then every read fails (`Customer.score: expected integer, got number`).
The other languages refuse it through their types or their JSON readers.

**Fix (TypeScript).** The entity and input `toStore` check an `Int` with `Number.isInteger` (and `Long` with
`Number.isSafeInteger`), and throw `CustomerInput.score: expected an integer, got 1.5`.

**Bug (Go, found on the way).** `glInt64` in the Go JSON runtime turns any `float64` into an `int64`: `1.5` becomes `1`,
`-0.5` becomes `0`, `1e300` becomes the largest `int64`. `CustomerInputFromJson` with a map from `json.Unmarshal`
(without `UseNumber`) gets `float64` values, so a fraction is cut without a word. The fault suite does not see it because
the generated client decodes with `UseNumber`.

**Fix (Go).** `case float64:` accepts only a whole value inside the `int64` range (`n == math.Trunc(n)` and in range),
else `expected an integer, got 1.5`. Same for `glInt` and the 32-bit check where the decision says so (none today).
This is the API runtime (`go_serializer` side), so rerun `make -C integration_tests go-rest go-rest-real` too.

**Test:** "an Int with a fraction is refused before the database".

## R3-5. NaN and infinities (decided, D8: refuse)

**Problem.** All six languages store `NaN`, `Infinity` and `-Infinity` in a `Float` field through `create` (the test
stops there, so the patch half has not run yet). GraphQL's `Float` has no such values and JSON cannot carry them.
TypeScript then fails to read them, with a message that contradicts itself (`Customer.ratio: expected number, got
number`); the other languages' reads were not checked.

**Decided.** Refuse them before the database, in every language, on writes and in filters:
`CustomerInput.ratio: NaN is not a Float`. On read, a stored `NaN` or infinity fails naming the field
(`Customer.ratio: NaN is not a Float`), like any other value of the wrong kind.

Other option: allow them everywhere and read them back as the language's NaN. Then TypeScript's reader must accept them
and the API layer must decide how to send them as JSON. Refusing is simpler and matches GraphQL.

**Test:** "NaN and infinities are refused before the database".

## R3-6. Date message (nit, all six)

`2026-02-30T10:00:00Z` and `2026-04-01T24:00:00Z` are refused with "A date holds milliseconds at most": the message is
chosen by "looks like a date-time", not by the reason. Say `"2026-02-30T10:00:00Z" is not a date in the calendar` when
the fraction has at most three digits, and keep the milliseconds message for the others. Same text in all six
(`store_runtime_constants.dart`, lines with "milliseconds at most").

**Test:** add a message check to "impossible calendar dates are refused" in all six (`contains("calendar")`).

---

## Order of work

1. R3-1 (IR table, IR tests, then the two native tests go green).
2. R3-4 and R3-5 (one runtime change per language for the number checks).
3. R3-6 with them (same runtime file).
4. R3-2 and R3-3 (generation-time rules, IR tests first). D6, D7 and D8 are decided.
5. Docs: native arguments in any stage, unknown stages refused, null in expression lists, native upserts, NaN.

Done when every suite is green in all six languages and `make parity` lists the new tests.
