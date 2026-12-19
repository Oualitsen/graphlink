import 'package:graphlink/src/code_gen_utils.dart';
import 'package:graphlink/src/extensions.dart';
import 'package:graphlink/src/graphql_string_literal.dart';

class KotlinCodeGenUtils implements CodeGenUtilsBase {
  @override
  String block(List<String>? statements) {
    final buffer = StringBuffer();
    buffer.writeln('{');
    if (statements != null) {
      statements.map((e) => e.ident()).forEach(buffer.writeln);
    }
    buffer.write('}');
    return buffer.toString();
  }

  @override
  String ifStatement({
    required String condition,
    required List<String> ifBlockStatements,
    List<String>? elseBlockStatements,
  }) {
    final buffer = StringBuffer();
    buffer.write('if ($condition) ');
    buffer.write(block(ifBlockStatements));
    if (elseBlockStatements != null) {
      buffer.write(' else ');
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
    final buffer = StringBuffer();
    buffer.write('fun $methodName');
    buffer.write(parentheses(arguments));
    buffer.write(': $returnType ');
    buffer.write(block(statements));
    return buffer.toString();
  }

  @override
  String parentheses(List<String>? elements) {
    if (elements == null || elements.isEmpty) return '()';
    return '(${elements.join(', ')})';
  }

  /// Maps to a Kotlin `when` expression.
  @override
  String switchStatement({
    required String expression,
    required List<CaseStatement> cases,
    List<String>? defaultStatements,
    bool generateBreaks = true,
  }) {
    final buffer = StringBuffer();
    buffer.write('when ($expression) ');
    final branches = [
      ...cases.map((e) => e.toCaseStatement()),
      if (defaultStatements != null)
        'else -> ${block(defaultStatements)}',
    ];
    buffer.write(block(branches));
    return buffer.toString();
  }

  @override
  String ternaryOp({
    required String condition,
    required String positiveStatement,
    required String negativeStatement,
  }) =>
      'if ($condition) $positiveStatement else $negativeStatement';

  @override
  String createMethod({
    String? returnType,
    required String methodName,
    List<String>? arguments,
    List<String>? statements,
  }) {
    final buffer = StringBuffer();
    buffer.write('fun $methodName');
    buffer.write(parentheses(arguments));
    if (returnType != null) buffer.write(': $returnType');
    if (statements != null) {
      buffer.write(' ');
      buffer.write(block(statements));
    }
    return buffer.toString();
  }

  String stringLiteral(String decoded) =>
      '"${escapeStringBody(decoded, quote: '"', dollar: true, control: (unit) => '\\u${unit.toRadixString(16).padLeft(4, '0')}')}"';

  String literal(Object? value) {
    if (value == null) return 'null';
    if (value is String) return stringLiteral(value);
    if (value == -9223372036854775808) return 'Long.MIN_VALUE';
    if (value is List) return 'listOf<Any?>(${value.map(literal).join(', ')})';
    if (value is Map) {
      return 'mapOf<String, Any?>(${[for (final e in value.entries) '${literal(e.key)} to ${literal(e.value)}'].join(', ')})';
    }
    return '$value';
  }

  @override
  String interpolate(List<Object> parts) => dollarInterpolation(parts, '"');

  @override
  String constDecl(String name, String value, {String? type}) =>
      'val $name${type == null ? '' : ': $type'} = $value';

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
    final buffer = StringBuffer();
    buffer.write('try ');
    buffer.write(block(tryStatements));
    if (catchStatements != null) {
      final variable = catchVariable ?? 'e';
      buffer.write(' catch ($variable: Exception) ');
      buffer.write(block(catchStatements));
    }
    if (finallyStatements != null) {
      buffer.write(' finally ');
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
    final buffer = StringBuffer();
    buffer.write('for ($variable in $iterable) ');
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
    final buffer = StringBuffer();
    buffer.write('for ($init; $condition; $increment) ');
    buffer.write(block(statements));
    return buffer.toString();
  }

  // ── Kotlin-specific helpers ─────────────────────────────────────────────────

  String suspendFun({
    required String name,
    String? typeParams,
    List<String>? arguments,
    required String returnType,
    required List<String> statements,
  }) {
    final buffer = StringBuffer();
    buffer.write('suspend fun ');
    if (typeParams != null) buffer.write('<$typeParams> ');
    buffer.write(name);
    buffer.write(parentheses(arguments));
    buffer.write(': $returnType ');
    buffer.write(block(statements));
    return buffer.toString();
  }

  /// Emits a primary-constructor parameter list, one param per line:
  /// ```
  /// (
  ///    param1,
  ///    param2,
  /// )
  /// ```
  /// or `()` when [params] is empty.
  String _constructorParams(List<String> params) {
    if (params.isEmpty) return '()';
    final paramsStr = params.map((p) => '$p,').join('\n').ident();
    return '(\n$paramsStr\n)';
  }

  String dataClass({
    required String name,
    required List<String> params,
    List<String>? body,
    List<String>? interfaces,
  }) {
    final buffer = StringBuffer();
    buffer.write('data class $name${_constructorParams(params)}');
    if (interfaces != null && interfaces.isNotEmpty) {
      buffer.write(' : ${interfaces.join(', ')}');
    }
    if (body != null && body.isNotEmpty) {
      buffer.write(' ');
      buffer.write(block(body));
    }
    return buffer.toString();
  }

  /// Emits a plain (non-`open`, non-`data`) class, e.g. `@Controller class Foo(...) { ... }`.
  String kotlinClass({
    required String name,
    List<String>? params,
    List<String>? body,
    List<String>? interfaces,
  }) {
    final buffer = StringBuffer();
    buffer.write('class $name');
    if (params != null && params.isNotEmpty) {
      buffer.write(_constructorParams(params));
    }
    if (interfaces != null && interfaces.isNotEmpty) {
      buffer.write(' : ${interfaces.join(', ')}');
    }
    if (body != null && body.isNotEmpty) {
      buffer.write(' ');
      buffer.write(block(body));
    }
    return buffer.toString();
  }

  String openClass({
    required String name,
    required List<String> params,
    List<String>? body,
    List<String>? interfaces,
  }) {
    final buffer = StringBuffer();
    buffer.write('open class $name${_constructorParams(params)}');
    if (interfaces != null && interfaces.isNotEmpty) {
      buffer.write(' : ${interfaces.join(', ')}');
    }
    if (body != null && body.isNotEmpty) {
      buffer.write(' ');
      buffer.write(block(body));
    }
    return buffer.toString();
  }

  String objectDecl(String name, List<String> body) => 'object $name ${block(body)}';

  String companionObject(List<String> body) {
    final buffer = StringBuffer();
    buffer.write('companion object ');
    buffer.write(block(body));
    return buffer.toString();
  }

  String kotlinInterface({
    required String name,
    List<String>? body,
    List<String>? superInterfaces,
  }) {
    final buffer = StringBuffer();
    buffer.write('interface $name');
    if (superInterfaces != null && superInterfaces.isNotEmpty) {
      buffer.write(' : ${superInterfaces.join(', ')}');
    }
    buffer.write(' ');
    buffer.write(block(body));
    return buffer.toString();
  }

  String enumClass({
    required String name,
    required List<String> values,
    List<String>? body,
    List<String>? params,
  }) {
    final buffer = StringBuffer();
    buffer.write('enum class $name${params == null ? '' : parentheses(params)} ');
    final entries = [
      '${values.join(', ')};',
      '',
      if (body != null) ...body,
    ];
    buffer.write(block(entries));
    return buffer.toString();
  }

  /// Emits `variable?.method` or `variable.method` based on [nullable].
  static String safeCall(String variable, String method, bool nullable) =>
      nullable ? '$variable?.$method' : '$variable.$method';

  /// Emits a lambda body: `{ body }`, or `{ param -> body }` if [param] is given.
  static String lambda(String body, {String? param}) =>
      param == null ? '{ $body }' : '{ $param -> $body }';

  /// Emits `receiver.map { param -> body }`, or `receiver?.map { ... }` if [nullable].
  static String mapCall({
    required String receiver,
    required String body,
    String? param,
    bool nullable = false,
  }) =>
      safeCall(receiver, 'map ${lambda(body, param: param)}', nullable);

  /// Emits `receiver?.let { body }` (or `receiver.let { ... }` if not [nullable]),
  /// referring to the receiver as `it` unless [param] is given.
  static String letCall({
    required String receiver,
    required String body,
    String? param,
    bool nullable = true,
  }) =>
      safeCall(receiver, 'let ${lambda(body, param: param)}', nullable);

  /// Returns a local variable name that won't clash with user-defined
  /// parameters — same convention as `JavaCodeGenUtils.safeLocalVar`.
  String safeLocalVar(String name) => '__gl_${name}__';

  String valField(String name, String type) => 'val $name: $type';

  String varField(String name, String type) => 'var $name: $type';

  /// Emits a constructor/function call with one argument per line:
  /// ```
  /// ClassName(
  ///     arg1,
  ///     arg2,
  /// )
  /// ```
  String constructorCall(String name, List<String> args) => '$name${_constructorParams(args)}';

  /// Emits a `run { ... }` block, useful for scoping temporary variables.
  String runBlock(List<String> statements) {
    final buffer = StringBuffer();
    buffer.write('run ');
    buffer.write(block(statements));
    return buffer.toString();
  }
}

class KotlinWhenBranch extends CaseStatement {
  KotlinWhenBranch({required super.caseValue, required super.statement});

  @override
  String toCaseStatement() => '$caseValue -> $statement';
}
