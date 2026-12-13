# Data layer codegen report (2026-12-13)

Scope: the generated code of the `data_integration_tests` harnesses (generated today, 13:28-13:30) and the
serializers that produce it. Method: text search over both, not a full read or an AST check.
The `*_constants.dart` runtime templates are not counted against `CodeGenUtils` (they stay templates by decision).
`java_example/` is not in the counts: its output is older.

## 1. Imports vs fully qualified names

**Only Java and Kotlin fail.** 968 generated lines use a fully qualified name instead of an import.

| Language | Result |
|---|---|
| Java | 768 lines in 215 files |
| Kotlin | 200 lines in 80 files, all `java.math.BigDecimal` |
| Dart | OK: plain `import`s, no prefixes |
| TypeScript | OK: the one namespace import (`import * as GraphLinkJson`) is deliberate |
| Python | OK: only `re.compile`, `decimal.Decimal` after `import re` / `import decimal` |
| Go | OK: package qualification is how Go works |

Java, by name (lines): `Arrays` 247, `BigDecimal` 200, `ArrayList` 128, `Objects` 91,
`regex.Pattern` 80, `function.UnaryOperator` 77, `List` 58, `LinkedHashMap` 34, `regex.Matcher` 32, `Set` 28,
`HashSet` 21, `function.Supplier` 8. Worst files: `GraphLinkDataQueries.java`, `GraphLinkDataMutations.java`, `GLStore.java`.

Some files even import a class and still spell it out.

Sources:

| Where | What |
|---|---|
| `serializers/java/java_data_serializer.dart` | Adds `addImport('java.util.List' / 'Arrays' / ...)`, yet writes `java.util.Objects.requireNonNull`, `java.util.ArrayList`, `java.util.LinkedHashMap`, `java.util.function.UnaryOperator`, `java.util.Arrays.<Object>asList` (lines 76, 126, 155, 157, 333, 493, 642, 732, 754, 773, 863, 873) |
| `serializers/java/java_data_resolver_serializer.dart` | Lines 61, 91, 94, 189 |
| `serializers/java/java_serializer.dart` | Decoder expressions, lines 419 and 566-571 (`BigDecimal`, `Objects`) |
| `serializers/kotlin/kotlin_serializer.dart` | `java.math.BigDecimal`, lines 601 and 655 |
| `serializers/store_runtime_constants.dart` | Java `GLStore` (lines 220-351), Kotlin line 484 |
| `serializers/java/java_data_runtime_constants.dart` | `HashSet`, `Set`, `Arrays` (lines 168-230) |

Fix: register the import where the expression is built (`addImport` / `import` lines in the templates) and use the
simple name. The decoder maps in `java_serializer` / `kotlin_serializer` need to report their import along with the
expression. One thing to decide first: a schema type named `List`, `Set`, `Pattern`, etc. would clash with the
import. Qualifying may have been meant as protection; if so, qualify only on an actual clash.

## 2. Strings where `CodeGenUtils` has a builder

The data serializers do use the builders for classes, methods and most `if`s. These are the gaps.

### 2.1 Clear violations (control flow or declarations written by hand)

| File:line | Hand-written | Use |
|---|---|---|
| `java/java_data_serializer.dart:314` | `for (String column : ...) { ... }` | `forEachLoop(type: 'String')` |
| `python/python_data_serializer.dart:92` | `'if TYPE_CHECKING:'` + indented lines | `ifStatement` |
| `python/python_data_serializer.dart:461` | `'if TYPE_CHECKING:\n...'` | `ifStatement` |
| `python/python_data_serializer.dart:807` | `'if TYPE_CHECKING:'` | `ifStatement` |
| `typescript/typescript_data_serializer.dart:380` | `'export enum X ${block(...)}'` | `createEnum` (check it supports `name = value`) |
| `typescript/typescript_data_serializer.dart:447` | `'constructor(...) {}'` | `createMethod` |

### 2.2 Local bindings: `constDecl` is never called by any data serializer

This is the largest gap. Line numbers:

| Serializer | Approx. count | Lines |
|---|---|---|
| Go (`:=`, `var`) | 33 | 102, 114, 212, 246, 260, 367, 583, 586, 595, 627, 629, 644, 670, 672, 677, 697, 701, 703, 715, 740, 741, 753, 772, 780, 781, 845, 863, 870, 872, 897, 899, 901, 944 |
| Kotlin | 23 (+ resolver) | data: 58, 108, 167, 201, 332, 482, 485, 494, 523, 552, 554, 558, 591, 616, 636, 657, 664; resolver: 119, 126, 127, 164, 165, 166 |
| Dart | 25 | 130, 139, 234, 267, 437, 441, 444, 571, 574, 583, 610, 641, 643, 647, 673, 690, 710, 729, 735, 841, 848, 849, 886, 887, 888 |
| TypeScript | 25 | 113, 122, 231, 265, 438, 442, 444, 590, 593, 602, 630, 664, 666, 670, 697, 715, 735, 754, 760, 850, 857, 858, 892, 893, 894 |
| Java | not counted | typed declarations (`Type x = ...;`); `constDecl` would add `final` |
| Python | not counted | plain `name = value`, not detectable by this search |

The store methods of the type/enum serializers have the same pattern: `dart_serializer.dart:121`,
`go_serializer.dart:246` and `513-514`, `kotlin_serializer.dart:181`, `typescript_serializer.dart:476`.

Go's package-level `var x = ...` (go data serializer 393-399) is correct as is: `constDecl` would emit `:=`.

### 2.3 Ternaries written by hand (`ternaryOp` exists)

| Serializer | Lines |
|---|---|
| Java data | 116, 160, 425, 643, 654, 723, 769, 775, 778, 810, 816, 850 |
| TypeScript data | 116, 403, 630, 641, 697, 701, 703, 755 |
| Dart data | 133, 395, 678 |
| Kotlin data (`if ... else`) | 111, 597 |
| Python data (`x if c else y`) | 125, 406 |

Go has no ternary.

### 2.4 Minor

- Kotlin one-line lambdas could use `KotlinCodeGenUtils.lambda`: resolver serializer 156, 164, 203, 207.
- `'private ${_utils.suspendFun(...)}'` / `'private ${_utils.createMethod(...)}'` glue a modifier onto builder output
  (Kotlin resolver 132, 159; TypeScript data 863, 886).
- Field declarations are strings everywhere. Only some languages have a field builder (Kotlin `valField` / `varField`),
  so this is mostly not a violation.

## 3. Suggested order

1. Java/Kotlin imports: visible to users of the generated code.
2. The six items in 2.1: small and local.
3. Ternaries (about 27).
4. `constDecl` (about 100): mechanical, and output should not change except for Java `final`. Do one language at a time
   and diff the regenerated harness to confirm it is identical.

No source file was changed and no test was run.
