import 'package:graphlink/src/code_gen_utils.dart';
import 'package:graphlink/src/extensions.dart';

class TypeScriptCodeGenUtils implements CodeGenUtilsBase {
  @override
  String block(List<String>? statements) {
    var buffer = StringBuffer();
    buffer.writeln("{");
    if (statements != null) {
      statements.map((e) => e.ident()).forEach(buffer.writeln);
    }
    buffer.write("}");
    return buffer.toString();
  }

  @override
  String ifStatement({
    required String condition,
    required List<String> ifBlockStatements,
    List<String>? elseBlockStatements,
  }) {
    var buffer = StringBuffer();
    buffer.write("if ($condition) ");
    buffer.write(block(ifBlockStatements));
    if (elseBlockStatements != null) {
      buffer.write(" else ");
      buffer.write(block(elseBlockStatements));
    }
    return buffer.toString();
  }

  @override
  String method({
    required String returnType,
    required methodName,
    List<String>? arguments,
    required List<String> statements,
  }) {
    var buffer = StringBuffer();
    buffer.write("$methodName");
    buffer.write(parentheses(arguments));
    buffer.write(": $returnType ");
    buffer.write(block(statements));
    return buffer.toString();
  }

  @override
  String parentheses(List<String>? elements) {
    if (elements == null || elements.isEmpty) return "()";
    return "(${elements.join(", ")})";
  }

  @override
  String switchStatement({
    required String expression,
    required List<CaseStatement> cases,
    List<String>? defaultStatements,
    bool generateBreaks = true,
  }) {
    var buffer = StringBuffer();
    buffer.write("switch ($expression) ");
    var myCases = [...cases.map((e) {
      if (!generateBreaks && e is TypeScriptCaseStatement) {
        return TypeScriptCaseStatement(caseValue: e.caseValue, statement: e.statement, generateBreak: false).toCaseStatement();
      }
      return e.toCaseStatement();
    })];
    if (defaultStatements != null) {
      myCases.add("default:");
      myCases.add(defaultStatements.map((e) => e.ident()).join("\n"));
    }
    buffer.write(block(myCases));
    return buffer.toString();
  }

  @override
  String ternaryOp({
    required String condition,
    required String positiveStatement,
    required String negativeStatement,
  }) {
    return "$condition ? $positiveStatement : $negativeStatement";
  }

  /// `@Name(arg, ...)`
  String decorator(String name, [List<String> args = const []]) => '@$name(${args.join(', ')})';

  /// Generates a plain function or class method.
  /// [async] wraps the return type in `Promise<T>`.
  /// [isGenerator] produces `async function*` with `AsyncGenerator<T>` return type.
  @override
  String createMethod({
    String? returnType,
    required String methodName,
    List<String>? arguments,
    List<String>? statements,
    bool namedArguments = false,
    bool async = false,
    bool isGenerator = false,
    List<String> decorators = const [],
  }) {
    var buffer = StringBuffer();
    for (final d in decorators) {
      buffer.writeln(d);
    }
    if (async || isGenerator) buffer.write("async ");
    if (isGenerator) buffer.write("*");
    buffer.write(methodName);
    buffer.write(parentheses(arguments));
    if (returnType != null) {
      if (isGenerator) {
        buffer.write(": AsyncGenerator<$returnType>");
      } else if (async) {
        buffer.write(": Promise<$returnType>");
      } else {
        buffer.write(": $returnType");
      }
    }
    if (statements != null) {
      buffer.write(" ");
      buffer.write(block(statements));
    } else {
      buffer.write(";");
    }
    return buffer.toString();
  }

  @override
  String interpolate(List<Object> parts) =>
      '`${parts.map((part) => part is Interpolation ? '\${${part.expression}}' : part as String).join()}`';

  @override
  String constDecl(String name, String value, {String? type}) =>
      'const $name${type == null ? '' : ': $type'} = $value;';

  @override
  String callExpression(String name, List<String> args) {
    if (args.isEmpty) return '$name()';
    return '$name(\n${args.join(',\n').ident()}\n)';
  }

  @override
  String tryCatchFinally({
    required List<String> tryStatements,
    String? catchVariable,
    List<String>? catchStatements,
    List<String>? finallyStatements,
  }) {
    var buffer = StringBuffer();
    buffer.write("try ");
    buffer.write(block(tryStatements));
    if (catchStatements != null) {
      final variable = catchVariable ?? "e";
      // TypeScript catch has no type annotation
      buffer.write(" catch ($variable) ");
      buffer.write(block(catchStatements));
    }
    if (finallyStatements != null) {
      buffer.write(" finally ");
      buffer.write(block(finallyStatements));
    }
    return buffer.toString();
  }

  @override
  String forEachLoop({
    required String variable,
    required String iterable,
    required List<String> statements,
    String? type,
  }) {
    var buffer = StringBuffer();
    buffer.write("for (const $variable of $iterable) ");
    buffer.write(block(statements));
    return buffer.toString();
  }

  @override
  String forLoop({
    required String init,
    required String condition,
    required String increment,
    required List<String> statements,
  }) {
    var buffer = StringBuffer();
    buffer.write("for ($init; $condition; $increment) ");
    buffer.write(block(statements));
    return buffer.toString();
  }

  // ── TypeScript-specific constructs ─────────────────────────────────────────

  /// Generates a TypeScript `interface`.
  ///
  /// ```typescript
  /// export interface Vehicle {
  ///   readonly id: string;
  ///   brand: string;
  /// }
  /// ```
  String createInterface({
    required String interfaceName,
    required List<String> fields,
    List<String>? extendsNames,
    bool exported = true,
  }) {
    var buffer = StringBuffer();
    if (exported) buffer.write("export ");
    buffer.write("interface $interfaceName");
    if (extendsNames != null && extendsNames.isNotEmpty) {
      buffer.write(" extends ${extendsNames.join(", ")}");
    }
    buffer.write(" ");
    buffer.write(block(fields));
    return buffer.toString();
  }

  /// Generates a TypeScript `type` alias.
  ///
  /// ```typescript
  /// export type Animal = Dog | Cat;
  /// ```
  String createTypeAlias({
    required String name,
    required String value,
    bool exported = true,
  }) {
    final prefix = exported ? "export " : "";
    return "${prefix}type $name = $value;";
  }

  /// Generates a TypeScript string `enum`.
  ///
  /// ```typescript
  /// export enum FuelType {
  ///   GASOLINE = 'GASOLINE',
  ///   DIESEL = 'DIESEL',
  /// }
  /// ```
  String createEnum({
    required String enumName,
    required List<String> enumValues,
    Map<String, String>? literals,
    bool exported = true,
  }) {
    final prefix = exported ? "export " : "";
    final entries = enumValues.map((v) => "$v = ${literals?[v] ?? "'$v'"},").toList();
    var buffer = StringBuffer();
    buffer.write("${prefix}enum $enumName ");
    buffer.write(block(entries));
    return buffer.toString();
  }

  /// Generates a TypeScript `class`.
  String createClass({
    required String className,
    required List<String> statements,
    List<String>? implementsNames,
    String? extendsName,
    bool exported = true,
    bool isAbstract = false,
    List<String> decorators = const [],
  }) {
    var buffer = StringBuffer();
    for (final d in decorators) {
      buffer.writeln(d);
    }
    if (exported) buffer.write("export ");
    if (isAbstract) buffer.write("abstract ");
    buffer.write("class $className");
    if (extendsName != null) buffer.write(" extends $extendsName");
    if (implementsNames != null && implementsNames.isNotEmpty) {
      buffer.write(" implements ${implementsNames.join(", ")}");
    }
    buffer.write(" ");
    buffer.write(block(statements));
    return buffer.toString();
  }

  /// Generates a standalone TypeScript `function` (top-level, not a class method).
  ///
  /// ```typescript
  /// export async function main(): Promise<void> { ... }
  /// ```
  String createFunction({
    required String functionName,
    List<String>? arguments,
    String? returnType,
    List<String>? statements,
    bool async = false,
    bool exported = false,
  }) {
    final buf = StringBuffer();
    if (exported) buf.write('export ');
    if (async) buf.write('async ');
    buf.write('function $functionName');
    buf.write(parentheses(arguments));
    if (returnType != null) {
      buf.write(async ? ': Promise<$returnType>' : ': $returnType');
    }
    if (statements != null) {
      buf.write(' ');
      buf.write(block(statements));
    } else {
      buf.write(';');
    }
    return buf.toString();
  }

  /// Generates a TypeScript `namespace` block.
  ///
  /// ```typescript
  /// export namespace Foo {
  ///   export function bar(): string { ... }
  /// }
  /// ```
  String createNamespace({
    required String namespaceName,
    required List<String> statements,
    bool exported = true,
  }) {
    final buf = StringBuffer();
    if (exported) buf.write('export ');
    buf.write('namespace $namespaceName ');
    buf.write(block(statements));
    return buf.toString();
  }

  /// Generates an `export const name = value;` statement.
  String exportConst(String name, String value) => "export const $name = $value;";

  /// Generates a multi-line array literal, one element per line with trailing
  /// commas (mirrors [block], but wraps in `[ ]` instead of `{ }`). Multi-line
  /// elements are indented as a whole.
  ///
  /// ```typescript
  /// [
  ///   a,
  ///   b,
  /// ]
  /// ```
  String arrayLiteral(List<String> elements) {
    var buffer = StringBuffer();
    buffer.writeln("[");
    for (final e in elements) {
      buffer.writeln('$e,'.ident());
    }
    buffer.write("]");
    return buffer.toString();
  }

  /// Wraps [statements] in an immediately-invoked function expression:
  /// `(async () => { ...statements })();` (or non-async if `async: false`).
  String iife(List<String> statements, {bool async = true}) =>
      '(${async ? 'async ' : ''}() => ${block(statements)})();';

  /// Generates `new Observable<T>(subscriber => { ...statements })`.
  String observableExpr(String returnType, List<String> statements) =>
      'new Observable<$returnType>(subscriber => ${block(statements)})';

  /// `for await (const variable of iterable) { ...statements }`
  String forAwaitLoop({
    required String variable,
    required String iterable,
    required List<String> statements,
  }) =>
      'for await (const $variable of $iterable) ${block(statements)}';

  /// Returns a local variable name that is unlikely to clash with user-defined
  /// method arguments.
  ///
  /// Example: safeLocalVar('operationName') → '__gl_operationName__'
  String safeLocalVar(String name) => '__gl_${name}__';
}

class TypeScriptCaseStatement extends CaseStatement {
  final bool generateBreak;

  TypeScriptCaseStatement({required super.caseValue, required super.statement, this.generateBreak = true});

  @override
  String toCaseStatement() {
    var buffer = StringBuffer();
    buffer.writeln("case $caseValue:");
    buffer.writeln(statement.ident());
    if (generateBreak && !statement.trim().startsWith("return ")) {
      buffer.writeln("break;".ident());
    }
    return buffer.toString();
  }
}
