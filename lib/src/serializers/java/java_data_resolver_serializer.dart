import 'package:graphlink/src/extensions.dart';
import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_type_definition.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_data_projection_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_entity_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_resolved_extension.dart';
import 'package:graphlink/src/serializers/java/java_data_serializer.dart';
import 'package:graphlink/src/serializers/java/java_serializer.dart';
import 'package:graphlink/src/utils.dart';

const _map = 'Map<String, Object>';

/// The Java of `@glResolved`: the resolver interfaces, their key classes, and the methods of the client that call
/// them on the documents of an operation.
class JavaDataResolverSerializer {
  final JavaDataSerializer data;

  JavaDataResolverSerializer(this.data);

  JavaSerializer get serializer => data.serializer;

  String get _package => serializer.importPrefix;

  String variableOf(GLTypeDefinition entity) => serializer.grammar.resolverInterfaceName(entity).firstLow;

  String _keyType(GLResolver resolver) =>
      resolver.keyClassName ?? serializer.serializeType(resolver.keyFields.single.type).toBoxedType;

  String _valueType(GLResolvedCall call) => serializer.serializeType(call.resultField.type).toBoxedType;

  String _file(List<String> subPackages, String body) => [
        for (final subPackage in subPackages) 'import $_package.$subPackage.*;',
        'import java.util.List;',
        'import java.util.Map;',
        '',
        body,
      ].join('\n');

  String serializeInterface(GLTypeDefinition entity, List<GLResolvedCall> calls, List<String> subPackages) {
    final utils = serializer.codeGenUtils;
    return _file(
        [...subPackages, 'client'],
        utils.createInterface(interfaceName: serializer.grammar.resolverInterfaceName(entity), statements: [
          for (final call in calls)
            '${utils.createMethod(returnType: call.resolver.batch ? 'Map<${_keyType(call.resolver)}, ${_valueType(call)}>' : _valueType(call), methodName: call.method, arguments: [
              'GLDbContext context',
              call.resolver.batch ? 'List<${_keyType(call.resolver)}> keys' : '${_keyType(call.resolver)} key',
            ])};',
        ]));
  }

  String serializeKeyClass(GLResolver resolver, List<String> subPackages) {
    final utils = serializer.codeGenUtils;
    final name = resolver.keyClassName!;
    final fields = resolver.keyFields;
    String typeOf(GLField field) => serializer.serializeType(field.type).toBoxedType;
    final parameters = [for (final f in fields) '${typeOf(f)} ${f.codeName}'];
    final others = fields.map((f) => 'java.util.Objects.equals(this.${f.codeName}, key.${f.codeName})').join(' && ');
    final values = fields.map((f) => 'this.${f.codeName}').join(', ');
    return _file(
        subPackages,
        utils.createClass(className: name, finalClass: true, statements: [
          for (final f in fields) 'private final ${typeOf(f)} ${f.codeName};',
          '',
          utils.createMethod(returnType: 'public', methodName: name, arguments: parameters, statements: [
            for (final f in fields) 'this.${f.codeName} = ${f.codeName};',
          ]),
          '/** Null when a part of the key is null. */',
          utils.createMethod(returnType: 'public static $name', methodName: 'of', arguments: parameters, statements: [
            utils.ifStatement(
                condition: fields.map((f) => '${f.codeName} == null').join(' || '),
                ifBlockStatements: ['return null;']),
            'return new $name(${fields.map((f) => f.codeName).join(', ')});',
          ]),
          for (final f in fields)
            utils.createMethod(
                returnType: 'public ${typeOf(f)}',
                methodName: 'get${f.codeName.firstUp}',
                statements: ['return ${f.codeName};']),
          '@Override',
          utils.createMethod(returnType: 'public boolean', methodName: 'equals', arguments: ['Object other'], statements: [
            utils.ifStatement(condition: '!(other instanceof $name)', ifBlockStatements: ['return false;']),
            '$name key = ($name) other;',
            'return $others;',
          ]),
          '@Override',
          utils.createMethod(
              returnType: 'public int', methodName: 'hashCode', statements: ['return java.util.Objects.hash($values);']),
          '@Override',
          utils.createMethod(returnType: 'public String', methodName: 'toString', statements: [
            'return "$name(" + java.util.Arrays.asList($values) + ")";',
          ]),
        ]));
  }

  /// The key of one stored document, null when a part of it is.
  String _key(GLResolver resolver) {
    final grammar = serializer.grammar;
    final parts = [
      for (final field in resolver.keyFields)
        serializer.codeGenUtils.ternaryOp(
            condition: 'document.get("${grammar.storedNameOf(field)}") == null',
            positiveStatement: 'null',
            negativeStatement: serializer.inStoreForm(() => serializer.forField(
                field, () => serializer.fromJsonExpr(field.type, 'document.get("${grammar.storedNameOf(field)}")'))))
    ];
    return resolver.keyClassName == null ? parts.single : '${resolver.keyClassName}.of(${parts.join(', ')})';
  }

  String _selectionName(GLDataProjection projection, GLResolvedCall call) =>
      'GL_${data.methodName(projection)}_${call.resultField.codeName}';

  String resolveMethodName(GLDataProjection projection) => 'resolve_${data.methodName(projection)}';

  /// The selection constants and the method that fills the resolved fields of one operation.
  List<String> members(GLDataProjection projection) {
    final calls = serializer.grammar.resolvedCallsOf(projection);
    if (calls.isEmpty) return const [];
    return [
      for (final call in calls)
        'private static final GLSelection ${_selectionName(projection, call)} = new GLSelection(${data.javaLiteral(call.selection)});',
      serializer.codeGenUtils.createMethod(
          returnType: 'private List<$_map>',
          methodName: resolveMethodName(projection),
          arguments: ['List<$_map> documents'],
          statements: [
            'List<$_map> resolved = GLResolving.copies(documents);',
            for (final call in calls) _call(projection, call),
            'return resolved;',
          ]),
    ];
  }

  String _call(GLDataProjection projection, GLResolvedCall call) {
    final resolver = call.resolver;
    final path = '${resolver.entity.token}.${resolver.field.name.token}';
    final target = '${variableOf(resolver.entity)}.${call.method}';
    final context = 'new GLDbContext(client, ${_selectionName(projection, call)})';
    final invoke =
        resolver.batch ? '$target($context, keys)' : 'GLResolving.each(keys, key -> $target($context, key))';
    final String missing;
    switch (resolver.onMissing) {
      case GLMissingResult.nullValue:
        missing = 'key -> null';
        break;
      case GLMissingResult.emptyList:
        missing = 'key -> new java.util.ArrayList<>()';
        break;
      case GLMissingResult.error:
        missing = 'GLResolving.required("$path")';
        break;
    }
    return 'GLResolving.<${_keyType(resolver)}, ${_valueType(call)}>resolve(resolved, "${resolver.field.name.token}",'
        '\n${[
      'document -> ${_key(resolver)}',
      'keys -> $invoke',
      missing,
    ].join(',\n').ident()});';
  }
}
