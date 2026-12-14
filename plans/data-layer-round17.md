# Data layer: round 17 (one naming rule for generated code)

**Status (2026-12-14): rewritten as a structural fix. No decision needed.**

Findings: `plans/data-layer-release-review.md`, "Round 17". Rounds 15, 16 and 17 found one root cause three times:
the data serializers name their own locals ad hoc, in scopes that also hold names from the schema. Each plan patched
the names its probe hit (`variables`/`result`, then `document`/`found`/`decoded`/`e0`, then Go's composite-key parts).
This plan replaces the per-name patches with the rule the GraphQL clients already follow.

| # | Finding | Severity |
|---|---|---|
| R17-1 | Go: a composite resolution key whose field is named `document`, `found` or `err` does not build: `_key` names its locals after the key fields | Medium |
| R17-2 | The cause of R15-1, R16-1 and R17-1: the data serializers write reserved names as string literals (Java 107 uses of 15 names, Kotlin 76/12, Dart 78/12, Python 79/12, TypeScript 79/12, Go 144/19), none from `*_client_vars.dart`, and the check only lists names already hit | Medium |

Work already in the tree (uncommitted, 2026-12-14): Go `_key` with `glDocument__`, `glKey${i}__`, `glFound__`,
`glErr__`; a Go composite-key case in `test/data_layer/reserved_locals_test.dart`; `resolved_fields` tests in the six
languages. Keep it; it becomes step 3 below.

---

## The rule

Inside a generated method, closure or loop of the data layer, every identifier the generator introduces is one of:

1. **A reserved name** from the language's vars constants (`gl_variables__`, `glResult__`, `glDocument__`, ...).
2. **A user name used as a parameter**, through `codeName` (keywords and `self` already handled, round 15).
3. **A user name reached through qualified access**: `this.x`, `self.x`, `obj.x`, `Struct{Field: ...}`, `v.Field`.

A local, lambda parameter or loop variable is never derived from a schema name, and never a plain word.

This is the GraphQL clients' rule (`client_serializers/<lang>/<lang>_client_vars.dart` + `codeName`), applied to the
data layer. Add it to `CLAUDE.md` under "Code-gen string building", so it covers any later serializer too.

## Steps

### 1. One source of reserved names per language

Move the reserved names of the data serializers (`java_data_serializer.dart`, `java_data_resolver_serializer.dart`,
`kotlin_data_serializer.dart`, `kotlin_data_resolver_serializer.dart`, `dart_data_serializer.dart`,
`python_data_serializer.dart`, `typescript_data_serializer.dart`, `go_data_serializer.dart`) to constants in the
language's `*_client_vars.dart`, reusing the existing ones (`svVariables`, `svResult`, `svAdapter`, ...) and adding the
data ones (`svDocument`, `svDocuments`, `svFound`, `svDecoded`, `svBound`, `svKey`, ...). For a positional name (Go key
parts, element identifiers) a function: `svKeyPart(int i)`. The serializers then write `svDocument`, never the string.

### 2. Enforce the rule, not a list

`test/data_layer/reserved_locals_test.dart` today checks a list of 19 plain names (`_plainLocals`): it catches only
names already hit, the same per-name approach. Replace it with a positive check:
- Generate the data test schemas (all of `data_integration_tests/schema/`, including `resolved`, `engine`, `aggregate`,
  `complex`) plus one **hostile schema** whose fields, key fields, arguments and enum values use the names that broke
  before (`document`, `found`, `err`, `variables`, `result`, `decoded`, `e0`, `this`, `self`, `c`, `ctx`).
- For every declaration of a local, lambda parameter or loop variable in the generated operation files (the per-language
  patterns of today's `_declaration`), the name must match the reserved pattern (`^gl[A-Z_]\w*__$` / `^gl_\w+__$`) or be
  a parameter of the enclosing method.

A new local with a plain name then fails the test whatever it is called.

### 3. Go `_key`

Already in the tree: positional reserved locals. Switch its literals to the step 1 constants.

### 4. Build the hostile schema

The unit test checks names; building proves it. In `data_integration_tests`, the hostile schema is generated and built
in all six with the existing per-language builds (a `hostile` config next to `native`, compiled by the suites' normal
build). No new runtime test needed beyond the `resolved_fields` ones already in the tree.

## Order of work

1. Steps 1 and 3 (mechanical: literals to constants).
2. Step 2: the positive check and the hostile schema; red if any plain local is left.
3. Step 4: the hostile config built in the six languages.
4. The `CLAUDE.md` rule.
5. `CHANGELOG.md`: "Data layer: generated code no longer clashes with schema names (composite keys in Go named
   `document`, `found` or `err`)."

## After this round

No more name probing: round 18 goes back to data behaviour.
