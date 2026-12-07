import 'package:graphlink/src/extensions.dart';
import 'package:graphlink/src/kotlin_code_gen_utils.dart';
import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_type_definition.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_data_projection_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_entity_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_resolved_extension.dart';
import 'package:graphlink/src/serializers/kotlin/kotlin_data_serializer.dart';
import 'package:graphlink/src/serializers/kotlin/kotlin_serializer.dart';

/// The Kotlin of `@glResolved`: the resolver interfaces, their key classes, and the methods of the client that call
/// them on the documents of an operation.
class KotlinDataResolverSerializer {
  final KotlinDataSerializer data;

  KotlinDataResolverSerializer(this.data);

  KotlinSerializer get serializer => data.serializer;

  KotlinCodeGenUtils get _utils => serializer.codeGenUtils;

  String get _package => serializer.importPrefix;

  String variableOf(GLTypeDefinition entity) => serializer.grammar.resolverInterfaceName(entity).firstLow;

  String _keyType(GLResolver resolver) =>
      resolver.keyClassName ?? serializer.serializeType(resolver.keyFields.single.type).replaceAll('?', '');

  String _valueType(GLResolvedCall call) => serializer.serializeType(call.resultField.type);

  /// A resolver for one key returns null when it has no value.
  String _nullable(String type) => type.endsWith('?') ? type : '$type?';

  String _file(List<String> subPackages, String body) => [
        for (final subPackage in subPackages) 'import $_package.$subPackage.*',
        '',
        body,
      ].join('\n');

  String serializeInterface(GLTypeDefinition entity, List<GLResolvedCall> calls, List<String> subPackages) {
    String signature(GLResolvedCall call) {
      final key = _keyType(call.resolver);
      final batch = call.resolver.batch;
      return 'suspend ${_utils.createMethod(
        returnType: batch ? 'Map<$key, ${_valueType(call)}>' : _nullable(_valueType(call)),
        methodName: call.method,
        arguments: ['context: GLDbContext', batch ? 'keys: List<$key>' : 'key: $key'],
      )}';
    }

    return _file([...subPackages, 'client'],
        _utils.kotlinInterface(name: serializer.grammar.resolverInterfaceName(entity), body: calls.map(signature).toList()));
  }

  String serializeKeyClass(GLResolver resolver, List<String> subPackages) {
    final name = resolver.keyClassName!;
    final fields = resolver.keyFields;
    String typeOf(GLField field) => serializer.serializeType(field.type).replaceAll('?', '');
    return _file(
        subPackages,
        _utils.dataClass(name: name, params: [for (final f in fields) 'val ${f.codeName}: ${typeOf(f)}'], body: [
          _utils.companionObject([
            '/** Null when a part of the key is null. */',
            _utils.createMethod(
                returnType: '$name?',
                methodName: 'of',
                arguments: [for (final f in fields) '${f.codeName}: ${typeOf(f)}?'],
                statements: [
                  'return ${_utils.ternaryOp(
                    condition: fields.map((f) => '${f.codeName} == null').join(' || '),
                    positiveStatement: 'null',
                    negativeStatement: '$name(${fields.map((f) => f.codeName).join(', ')})',
                  )}',
                ]),
          ]),
        ]));
  }

  /// The key of one stored document, null when a part of it is.
  String _key(GLResolver resolver) {
    final grammar = serializer.grammar;
    final parts = [
      for (final field in resolver.keyFields)
        _utils.ternaryOp(
            condition: 'document["${grammar.storedNameOf(field)}"] == null',
            positiveStatement: 'null',
            negativeStatement: serializer.inStoreForm(() => serializer.forField(
                field, () => serializer.fromJsonExpr(field.type, 'document["${grammar.storedNameOf(field)}"]')))),
    ];
    return resolver.keyClassName == null ? parts.single : '${resolver.keyClassName}.of(${parts.join(', ')})';
  }

  String _selectionName(GLDataProjection projection, GLResolvedCall call) =>
      'GL_${data.methodName(projection)}_${call.resultField.codeName}';

  String resolveMethodName(GLDataProjection projection) => 'resolve_${data.methodName(projection)}';

  /// The selection constants of one operation, for the companion object of its class.
  List<String> constants(GLDataProjection projection) => [
        for (final call in serializer.grammar.resolvedCallsOf(projection))
          'private val ${_selectionName(projection, call)} = GLSelection(${data.kotlinLiteral(call.selection)})',
      ];

  /// The method that fills the resolved fields of one operation.
  List<String> members(GLDataProjection projection) {
    final calls = serializer.grammar.resolvedCallsOf(projection);
    if (calls.isEmpty) return const [];
    return [
      'private ${_utils.suspendFun(
        name: resolveMethodName(projection),
        arguments: ['documents: List<Map<String, Any?>>'],
        returnType: 'List<Map<String, Any?>>',
        statements: [
          'val resolved = GLResolving.copies(documents)',
          for (final call in calls) _call(projection, call),
          'return resolved',
        ],
      )}',
    ];
  }

  String _call(GLDataProjection projection, GLResolvedCall call) {
    final resolver = call.resolver;
    final path = '${resolver.entity.token}.${resolver.field.name.token}';
    final target = '${variableOf(resolver.entity)}.${call.method}';
    final context = 'GLDbContext(client, ${_selectionName(projection, call)})';
    final invoke = resolver.batch ? '$target($context, keys)' : 'GLResolving.each(keys) { key -> $target($context, key) }';
    final String missing;
    switch (resolver.onMissing) {
      case GLMissingResult.nullValue:
        missing = '{ null }';
        break;
      case GLMissingResult.emptyList:
        missing = '{ emptyList() }';
        break;
      case GLMissingResult.error:
        missing = 'GLResolving.required("$path")';
        break;
    }
    return 'GLResolving.resolve<${_keyType(resolver)}, ${_valueType(call)}>(resolved, "${resolver.field.name.token}",'
        '\n${[
      '{ document -> ${_key(resolver)} }',
      '{ keys -> $invoke }',
      missing,
    ].join(',\n').ident()})';
  }
}
