# Data layer: round 15 fixes (argument names clash with generated names)

**Status (2026-12-14): ready for implementation. No decision needed.**

Findings: `plans/data-layer-release-review.md`, "Round 15". Run on `main` with round 14 (#677) merged. Generated in all
six and compiled (`javac`, `go build`, `tsc`, `dart analyze`) or run (Python, with a recording adapter). Kotlin was read,
not compiled.

| # | Finding | Severity |
|---|---|---|
| R15-1 | An operation argument named like a local the generator writes (`variables`, `result`, `c`, `ctx`, `err`, `documents`, `adapter`, `found`) or like a keyword (`this`, Python `self`) breaks the client: no build in Go, Java, TypeScript and Dart; in Python, Dart and Kotlin `variables` builds and sends the wrong value | Medium |
| L15-1 | Kotlin: the literal `-9223372036854775808` (the smallest `Long`) in a native command does not compile (`value out of range`) | Low |

| # | Test gap |
|---|---|
| T1 | No test schema names an argument like a generated local or a keyword |

---

## R15-1. Argument names clash with generated names (Medium)

**Bug.** A data operation's method uses the GraphQL argument name as its parameter, and writes its own locals with fixed
names in the same scope. Measured with one native operation per name (`arg_x(x: String!)`) and entity operations
(`entity_x(x: OrderFilter)`):

| Name | Go | Java | Kotlin (read) | TypeScript | Dart | Python |
|---|---|---|---|---|---|---|
| `variables` | no build | no build | **sends the map** | no build | **sends the map** | **sends the map** |
| `result` | no build | no build | ok (shadowed after use) | no build | no build | ok |
| `documents` | no build | ok | ok | ok | ok | ok |
| `c` (Go receiver) | no build | ok | ok | ok | ok | ok |
| `ctx`, `err` | no build | ok | ok | ok | ok | ok |
| `adapter` | ok | no build | no build | ok | ok | ok |
| `found` | ok | no build | ok | ok | ok | ok |
| `this` | ok | no build | no build | no build (`this` parameter) | no build | ok |
| `self` | ok | ok | ok | ok | ok | no build (`duplicate argument 'self'`) |

"Sends the map": `final variables = {}; variables['variables'] = variables;` binds the slot to the map itself, so the
command holds a map that contains itself instead of the argument. Entity operations with `variables`, `result`,
`documents`, `where` or `adapter` as the filter's name were fine in Python and TypeScript.

`result`, `found`, `documents`, `c` and `adapter` are plausible argument names.

**Where.** The six `*_data_serializer.dart` (operation methods). The GraphQL clients already solve this: their locals
come from `client_serializers/<lang>/<lang>_client_vars.dart` (`gl_variables__`, `gl_result__`, `gl_adapter__`, ...),
and arguments are renamed through `GLArgumentDefinition.codeName` when they hit a keyword.

**Fix.**
1. Every local, loop variable and the Go receiver in the generated data operations use reserved names, as the GraphQL
   clients do. Reuse the `*_client_vars.dart` constants where one exists (`svVariables`, `svResult`, `svAdapter`, ...);
   add the missing ones (`documents`, `found`, `decoded`, `ctx`, `err`, Go's receiver).
2. Parameters use the argument's `codeName`, and the keyword pass covers data-only configs too: today a `mongodbConfig`
   output gets `String this` and `this: string`, so the reserved words are not applied there (check
   `_reservedWordsFor` in `grammar_factory.dart`, which reads the client or server config). Python's reserved words
   for parameters need `self`.
3. The slot name in the template stays the GraphQL name (`{"$gl": "variables"}`); only the code identifiers change.

## L15-1. Kotlin and the smallest `Long` (Low)

Kotlin reads `-9223372036854775808` as the minus of a literal out of range. Java (`...808L`), Go and Dart accept it.
Fix in `kotlinLiteral`: render that one value as `Long.MIN_VALUE`. One line; can wait.

## T1. Names that clash

`native-queries` (all six): one native operation with an argument named `variables` and one named `result`, in
`native.graphql`, e.g. `ordersOfCustomer(variables: String!)` and `countOfCustomer(result: String!)`, and the test
"arguments named like generated code are passed as given". Today Go, Java, TypeScript and Dart do not build, and Python
and Kotlin send the wrong command.

`tests.json`: the name under `native-queries`; `make parity` stays green.

## Order of work

1. T1 in the six languages (red).
2. Reserved locals in the six data serializers.
3. Keyword pass for data-only configs, `self` for Python.
4. Run `fvm dart test test/data_layer/` and the `native-queries` suite in the six languages.
5. `CHANGELOG.md`: "Data layer: an operation argument named like generated code (`variables`, `result`, `adapter`,
   `this`, ...) no longer breaks the client or sends the wrong value."
