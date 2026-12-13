
abstract class CodeGenUtilsBase {
  String block(List<String>? statements);

  String ifStatement(
      {required String condition, required List<String> ifBlockStatements, List<String>? elseBlockStatements});

  String method(
      {required String returnType, required methodName, List<String>? arguments, required List<String> statements});

  String parentheses(List<String>? elements);

  String switchStatement({
    required String expression,
    required List<CaseStatement> cases,
    List<String>? defaultStatements,
    bool generateBreaks = true,
  });
  String ternaryOp({required String condition, required String positiveStatement, required String negativeStatement});

  String createMethod({String? returnType, required String methodName, List<String>? arguments});

  /// An immutable local binding: `const` (TypeScript), `final` (Dart, Java), `val` (Kotlin),
  /// `let` (Swift). [type] is optional where the language infers it (`var` in Java).
  String constDecl(String name, String value, {String? type});

  /// `name(arg1, arg2)` with one argument per line. [name] may carry a receiver and
  /// type arguments (`this.run<T>`); an empty [args] emits `name()`.
  String callExpression(String name, List<String> args);

  String tryCatchFinally({
    required List<String> tryStatements,
    String? catchVariable,
    List<String>? catchStatements,
    List<String>? finallyStatements,
  });

  /// [type] is the element type; Java requires it (no `var` before Java 10).
  String forEachLoop({
    required String variable,
    required String iterable,
    required List<String> statements,
    String? type,
  });

  /// A string made of [parts]: a [String] is literal text, already escaped for the language, and an [Interpolation] is an
  /// expression whose value goes in its place. Languages without interpolation concatenate.
  String interpolate(List<Object> parts);

  String forLoop({
    required String init,
    required String condition,
    required String increment,
    required List<String> statements,
  });
}

class Interpolation {
  final String expression;

  /// [isText] says the expression is already a string, so a concatenation that starts with it needs no leading `""`.
  final bool isText;

  const Interpolation(this.expression, {this.isText = false});
}

bool _isIdentifier(String expression) => RegExp(r'^[A-Za-z_]\w*$').hasMatch(expression);

/// [parts] as a string where each expression is `$name` when it is an identifier that the following text does not continue,
/// and `${expression}` otherwise: the syntax of Dart and Kotlin.
String dollarInterpolation(List<Object> parts, String quote) {
  final body = StringBuffer();
  for (var i = 0; i < parts.length; i++) {
    final part = parts[i];
    if (part is! Interpolation) {
      body.write(part);
      continue;
    }
    final next = i + 1 < parts.length ? parts[i + 1] : null;
    final bare = _isIdentifier(part.expression) && (next == null || (next is String && !RegExp(r'^\w').hasMatch(next)));
    body.write(bare ? '\$${part.expression}' : '\${${part.expression}}');
  }
  return '$quote$body$quote';
}

/// [parts] joined with `+`, for the languages without interpolation. [numbersAdd] puts a leading `""` so that an expression
/// first does not add numbers (Java).
String concatenation(List<Object> parts, {bool numbersAdd = false}) {
  final pieces = [
    for (final part in parts)
      if (part is Interpolation) part.expression else if ((part as String).isNotEmpty) '"$part"',
  ];
  if (pieces.isEmpty) return '""';
  if (numbersAdd && parts.first is Interpolation && !(parts.first as Interpolation).isText && pieces.length > 1) pieces.insert(0, '""');
  return pieces.join(' + ');
}

abstract class CaseStatement {
  final String caseValue;
  final String statement;

  CaseStatement({required this.caseValue, required this.statement});

  String toCaseStatement();
}

