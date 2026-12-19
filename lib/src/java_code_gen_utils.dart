import 'package:graphlink/src/code_gen_utils.dart';
import 'package:graphlink/src/constants.dart';
import 'package:graphlink/src/extensions.dart';
import 'package:graphlink/src/graphql_string_literal.dart';
import 'package:graphlink/src/model/gl_type.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/model/token_info.dart';
import 'package:graphlink/src/serializers/client_serializers/java/java_reactive_flavor.dart';
import 'package:graphlink/src/serializers/code_generation_mode.dart';
import 'package:graphlink/src/utils.dart';


class JavaCodeGenUtils implements CodeGenUtilsBase {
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
  String ifStatement(
      {required String condition, required List<String> ifBlockStatements, List<String>? elseBlockStatements}) {
    var buffer = StringBuffer();
    buffer.write("if ");
    buffer.write(parentheses([condition]));
    buffer.write(" ");
    buffer.write(block(ifBlockStatements));
    if (elseBlockStatements != null) {
      buffer.write(" else ");
      buffer.write(block(elseBlockStatements));
    }
    return buffer.toString();
  }

  @override
  String method(
      {required String returnType,
      required methodName,
      List<String>? arguments,
      required List<String> statements,
      List<String>? throwsTypes}) {
    var buffer = StringBuffer();
    buffer.write(returnType);
    buffer.write(" ");
    buffer.write(methodName);
    buffer.write(parentheses(arguments));
    if (throwsTypes != null && throwsTypes.isNotEmpty) {
      buffer.write(" throws ${throwsTypes.join(", ")}");
    }
    buffer.write(" ");

    buffer.write(block(statements));
    return buffer.toString();
  }

  @override
  String parentheses(List<String>? elements) {
    if (elements == null || elements.isEmpty) {
      return "()";
    }
    var buffer = StringBuffer();
    buffer.write("(");
    for (var e in elements) {
      buffer.write(e);
      if (e != elements.last) {
        buffer.write(", ");
      }
    }
    buffer.write(")");
    return buffer.toString();
  }

  @override
  String switchStatement({
    required String expression,
    required List<CaseStatement> cases,
    List<String>? defaultStatements,
    bool generateBreaks = true,
  }) {
    var buffer = StringBuffer();
    buffer.write("switch");
    buffer.write(parentheses([expression]));
    buffer.write(" ");
    var myCases = [...cases.map((e) {
      if (!generateBreaks && e is JavaCaseStatement) {
        return JavaCaseStatement(caseValue: e.caseValue, statement: e.statement, generateBreak: false).toCaseStatement();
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
  String ternaryOp({required String condition, required String positiveStatement, required String negativeStatement}) {
    var buffer = StringBuffer(condition);
    buffer.write(" ? ");
    buffer.write(positiveStatement);
    buffer.write(" : ");
    buffer.write(negativeStatement);
    return buffer.toString();
  }

  @override
  String createMethod(
      {String? returnType, required String methodName, List<String>? arguments, List<String>? statements}) {
    var buffer = StringBuffer();
    if (returnType != null) {
      buffer.write("${returnType} ");
    }
    buffer.write(methodName);
    buffer.write(parentheses(arguments));
    if (statements != null) {
      buffer.write(" ");
      buffer.write(block(statements));
    }
    return buffer.toString();
  }

  String createRecord(
      {required String recordName,
      required List<String> components,
      List<String>? statements,
      List<String>? interfaces}) {
    var buffer = StringBuffer();
    buffer.write("public record ${recordName}");
    buffer.write("(");
    buffer.write(components.join(", "));
    buffer.write(") ");
    if (interfaces != null && interfaces.isNotEmpty) {
      buffer.write("implements ");
      buffer.write(interfaces.join(", "));
      buffer.write(" ");
    }
    buffer.write(block(statements));
    return buffer.toString();
  }

  String createClass({
    required String className,
    required List<String> statements,
    List<String>? interfaceNames,
    bool staticClass = false,
    bool finalClass = false,
    bool packagePrivate = false,
    String? superClass,
  }) {
    var buffer = StringBuffer();
    if (!packagePrivate) {
      buffer.write("public ");
    }
    if (staticClass) {
      buffer.write("static ");
    }
    if (finalClass) {
      buffer.write("final ");
    }
    buffer.write("class ${className} ");
    if (superClass != null) {
      buffer.write("extends $superClass ");
    }
    if (interfaceNames != null && interfaceNames.isNotEmpty) {
      buffer.write("implements ");
      buffer.write(interfaceNames.join(", "));
      buffer.write(" ");
    }
    buffer.write(block(statements));
    return buffer.toString();
  }

  String createInterface(
      {required String interfaceName, required List<String> statements, List<String>? interfaceNames}) {
    var buffer = StringBuffer();
    buffer.write("public interface ${interfaceName}");
    if (interfaceNames != null && interfaceNames.isNotEmpty) {
      buffer.write(" extends ");
      buffer.write(interfaceNames.join(", "));
    }
    buffer.write(" ");
    buffer.write(block(statements));
    return buffer.toString();
  }

  String createEnum({required String enumName, required List<String> enumValues, List<String>? methods}) {
    var buffer = StringBuffer();
    buffer.write("public enum ${enumName} ");

    buffer.write(block([
      "${enumValues.join(", ")};",
      "",
      if (methods != null) ...methods,
    ]));

    return buffer.toString();
  }

  String stringLiteral(String decoded) =>
      '"${escapeStringBody(decoded, quote: '"', control: (unit) => '\\u${unit.toRadixString(16).padLeft(4, '0')}')}"';

  String literal(Object? value) {
    if (value == null) return 'null';
    if (value is String) return stringLiteral(value);
    if (value is List) return 'Arrays.<Object>asList(${value.map(literal).join(', ')})';
    if (value is Map) {
      return 'GLDoc.of(${[for (final e in value.entries) ...[literal(e.key), literal(e.value)]].join(', ')})';
    }
    if (value is int && (value < -2147483648 || value > 2147483647)) return '${value}L';
    return '$value';
  }

  @override
  String interpolate(List<Object> parts) => concatenation(parts, numbersAdd: true);

  @override
  String constDecl(String name, String value, {String? type}) =>
      'final ${_requiredType(type, "constDecl")} $name = $value;';

  static String _requiredType(String? type, String builder) {
    if (type == null) throw ArgumentError("JavaCodeGenUtils.$builder needs a type: `var` is not Java 8");
    return type;
  }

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
      buffer.write(" catch (Exception $variable) ");
      buffer.write(block(catchStatements));
    }
    if (finallyStatements != null) {
      buffer.write(" finally ");
      buffer.write(block(finallyStatements));
    }
    return buffer.toString();
  }

  String tryCatch({
    required List<String> tryStatements,
    required List<JavaCatch> catches,
    List<String>? finallyStatements,
  }) {
    final buffer = StringBuffer("try ${block(tryStatements)}");
    for (final c in catches) {
      buffer.write(" catch (${c.type} ${c.variable}) ${block(c.statements)}");
    }
    if (finallyStatements != null) {
      buffer.write(" finally ${block(finallyStatements)}");
    }
    return buffer.toString();
  }

  /// [open] is a call that already ends in `-> {` (see `JavaReactiveFlavor.*Open`); the body is indented under it and closed with `});`.
  String lambdaBlock(String open, List<String> statements) =>
      "$open\n${statements.join('\n').ident()}\n});";

  @override
  String forEachLoop({
    required String variable,
    required String iterable,
    required List<String> statements,
    String? type,
  }) {
    var buffer = StringBuffer();
    buffer.write("for (${_requiredType(type, "forEachLoop")} $variable : $iterable) ");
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

   static String safeCall(String variable, String method, bool nullable) {
    if (nullable) {
      return "$variable == null ? null : ${variable}.${method}";
    }
    return "${variable}.${method}";
  }

  /// Emits `receiver.stream().map(param -> body).collect(Collectors.toList())`,
  /// or `receiver.stream().collect(Collectors.toList())` if [param]/[body] are
  /// omitted (element type unchanged). Wrapped in a null-check via [safeCall]
  /// if [nullable].
  static String streamMapCollect({
    required String receiver,
    String? param,
    String? body,
    bool nullable = false,
  }) {
    final method = param == null
        ? 'stream().$javaCollectorsToList'
        : 'stream().map($param -> $body).$javaCollectorsToList';
    return safeCall(receiver, method, nullable);
  }

  /// Returns `condition == null ? null : expr` if [nullable], else [expr] unchanged.
  static String nullSafeExpr(String condition, String expr, bool nullable) =>
      nullable ? '$condition == null ? null : $expr' : expr;

  /// Returns a local variable name that is unlikely to clash with user-defined
  /// method arguments by wrapping it with a fixed prefix and suffix.
  ///
  /// Example: safeLocalVar('operationName') → '__gl_operationName__'
  String safeLocalVar(String name) => '__gl_${name}__';

  /// Boxes [token] (if it names a Java primitive) and wraps it as
  /// `? extends $boxed` if [token] names a GraphQL interface, or if [token]
  /// is itself a generic type whose argument is already wildcarded (e.g.
  /// `List<? extends CarProjection>`) — Java generics are invariant, so a
  /// wildcarded type argument forces every enclosing generic to also be
  /// wildcarded for a covariant override to type-check (e.g.
  /// `Flux<? extends List<? extends CarProjection>>`). Used to build the
  /// element type of `Mono<>`, `Flux<>` and `List<>` so a covariant
  /// implementor (e.g. `User` for `UserProjection`) remains a valid override.
  static String wildcardExtends(GLParser grammar, String token) {
    final boxed = token.toBoxedType;
    // The `? extends` wildcard exists solely so a server implementor (e.g.
    // `User implements UserProjection`) can covariantly override a method
    // returning `List<? extends CarProjection>` — Java generics are invariant,
    // so the wildcard is required there. Client code never overrides these
    // signatures; emitting bare `List<Interface>` keeps return types ergonomic
    // for callers (no wildcard leaking into their variable declarations).
    if (grammar.mode != CodeGenerationMode.server) {
      return boxed;
    }
    if (grammar.isInterface(token) ||
        boxed.contains('? extends') ||
        boxed.startsWith('Map<') ||
        boxed.startsWith('List<')) {
      return "? extends $boxed";
    }
    return boxed;
  }

  /// Returns `List<...>`, wrapping/boxing the element type via [wildcardExtends]
  /// (or just boxing, when [wildcard] is false — e.g. for mapified/JSON types
  /// that have no covariant class hierarchy to protect).
  static String listOf(GLParser grammar, String token, {bool wildcard = true}) =>
      "List<${wildcard ? wildcardExtends(grammar, token) : token.toBoxedType}>";

  /// Builds a [GLType] wrapped in [flavor]'s deferred-single type
  /// (`Mono`/`Single`/`Uni`), or deferred-many type (`Flux`/`Observable`/
  /// `Multi`) when [many] is true — or left unwrapped when [flavor] is
  /// blocking. The caller renders it via `serializer.serializeType(...)`,
  /// which is the single place that knows how to emit `GLType.wrapper`
  /// (mirrors the server-side reactive pattern of setting `field.type.wrapper`
  /// directly on the model instead of string-building the wrapped type here).
  static GLType wrapReactive(TokenInfo tokenInfo, JavaReactiveFlavor flavor,
      {bool many = false}) {
    final wrapper = many ? flavor.many : flavor.single;
    final wrapperImport = many ? flavor.manyImport : flavor.singleImport;
    return GLType(tokenInfo, false, wrapper: wrapper, wrapperImport: wrapperImport);
  }

  /// Returns `Map<K, V>`, boxing the key type and wrapping/boxing the value
  /// type via [wildcardExtends]. The key is left invariant (no wildcard) —
  /// `Map<K, V>` is a valid covariant override of `Map<K, ? extends
  /// VProjection>` when `V <: VProjection`, same reasoning as [listOf].
  /// Pass [wildcard]: false to skip the `? extends` on the value too (e.g.
  /// for mapified/JSON types, which have no covariant hierarchy).
  static String mapOf(GLParser grammar, String keyToken, String valueToken,
          {bool wildcard = true}) =>
      "Map<${keyToken.toBoxedType}, ${wildcard ? wildcardExtends(grammar, valueToken) : valueToken.toBoxedType}>";

}


class JavaCaseStatement extends CaseStatement {
  final bool generateBreak;

  JavaCaseStatement({required super.caseValue, required super.statement, this.generateBreak = true});

  @override
  String toCaseStatement() {
    var buffer = StringBuffer();
    buffer.writeln("case ${caseValue}:");
    buffer.writeln(statement.ident());
    if (generateBreak && !statement.trim().startsWith("return ")) {
      buffer.writeln("break;");
    }
    return buffer.toString();
  }
}
class JavaCatch {
  final String type;
  final String variable;
  final List<String> statements;

  const JavaCatch(this.type, this.variable, this.statements);
}
