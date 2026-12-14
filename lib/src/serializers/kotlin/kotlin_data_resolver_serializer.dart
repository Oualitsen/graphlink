import 'package:graphlink/src/extensions.dart';
import 'package:graphlink/src/kotlin_code_gen_utils.dart';
import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_store_dialect.dart';
import 'package:graphlink/src/model/gl_type.dart';
import 'package:graphlink/src/model/gl_type_definition.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_data_projection_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_entity_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_resolved_extension.dart';
import 'package:graphlink/src/serializers/kotlin/kotlin_data_serializer.dart';
import 'package:graphlink/src/serializers/kotlin/kotlin_imports.dart';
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

  String _valueType(GLResolvedCall call) =>
      serializer.serializeType(serializer.grammar.resolverReturnType(call.resolver));

  /// A resolver for one key returns null when it has no value.
  String _nullable(String type) => type.endsWith('?') ? type : '$type?';

  static const _map = 'Map<String, Any?>';

  String _file(List<String> subPackages, String body) => [
        for (final subPackage in subPackages) 'import $_package.$subPackage.*',
        'import ${KotlinImports.bigDecimal}',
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

  /// The value of [field] in the stored map [map], decoded; null when it has none.
  String _read(GLField field, String map, String path) {
    final value = '$map["${serializer.grammar.storedNameOf(field)}"]';
    return _utils.ternaryOp(
        condition: '$value == null',
        positiveStatement: 'null',
        negativeStatement: 'GLStore.field("$path", $value) { ${serializer.inStoreForm(() => serializer.forField(field, () => serializer.fromJsonExpr(field.type, value)))} }');
  }

  /// The key of one stored document, null when a part of it is.
  String _key(GLResolver resolver) {
    final parts = [for (final field in resolver.keyFields) _read(field, 'document', resolver.keyPathOf(field))];
    return resolver.keyClassName == null ? parts.single : '${resolver.keyClassName}.of(${parts.join(', ')})';
  }

  String resolveMethodName(GLDataProjection projection) => 'resolve_${data.methodName(projection)}';

  String _constantName(GLDataProjection projection, GLResolutionStep step) =>
      'GL_${data.methodName(projection)}_${step.name}';

  /// The selections and commands of one operation, for the companion object of its class.
  List<String> constants(GLDataProjection projection) => [
        for (final step in serializer.grammar.resolutionStepsOf(projection))
          if (step.call.query == null)
            'private val ${_constantName(projection, step)} = GLSelection(${data.kotlinLiteral(step.call.selection)})'
          else
            'private val ${_constantName(projection, step)}: $_map = '
                '${data.kotlinLiteral(serializer.grammar.relationCommandOf(step.call.query!))}',
      ];

  /// The methods that fill the resolved fields of one operation.
  List<String> members(GLDataProjection projection) {
    final steps = serializer.grammar.resolutionStepsOf(projection);
    if (steps.isEmpty) return const [];
    final statements = <String>['val resolved = GLResolving.copies(documents)'];
    for (final step in steps) {
      final resolve = _call(projection, step);
      if (!step.hasChildren) {
        statements.add(resolve);
        continue;
      }
      statements.add('val path_${step.name} = $resolve');
      statements.add('val documents_${step.name} = '
          'GLResolving.documents(${_documentsOf(step)}, "${step.call.resolver.field.name.token}")');
    }
    statements.add('return resolved');
    return [
      'private ${_utils.suspendFun(
        name: resolveMethodName(projection),
        arguments: ['documents: List<$_map>'],
        returnType: 'List<$_map>',
        statements: statements,
      )}',
      for (final step in steps)
        if (step.call.query != null) _readMethod(projection, step),
    ];
  }

  String _documentsOf(GLResolutionStep step) => step.parent == null ? 'resolved' : 'documents_${step.parent!.name}';

  String _readName(GLDataProjection projection, GLResolutionStep step) =>
      'read_${data.methodName(projection)}_${step.name}';

  /// A generated resolver: one read for all the keys, grouped by the matched field.
  String _readMethod(GLDataProjection projection, GLResolutionStep step) {
    final resolver = step.call.resolver;
    final relation = resolver.relation!;
    final matched = relation.matchedField;
    final encoded = serializer.inStoreForm(() => serializer.forField(
        matched, () => serializer.toJsonExpr(GLType.makeNonNull(matched.type), 'key', context: null)));
    final group = relation.many
        ? 'GLResolving.groupMany(rows) { row -> ${_read(matched, 'row', relation.matchedPath)} }'
        : 'GLResolving.groupOne(rows, "${resolver.entity.token}.${resolver.field.name.token}") '
            '{ row -> ${_read(matched, 'row', relation.matchedPath)} }';
    return 'private ${_utils.suspendFun(
      name: _readName(projection, step),
      arguments: ['keys: List<${_keyType(resolver)}>'],
      returnType: 'Map<${_keyType(resolver)}?, Any?>',
      statements: [
        _utils.constDecl('stored', 'keys.map { key -> $encoded }'),
        _utils.constDecl('glResult__', 'adapter.execute(GLDbBinder.bind(${_constantName(projection, step)}, mapOf("$glKeysSlot" to stored)))'),
        _utils.constDecl('rows', 'GLResolving.copies(GLDbBinder.documents(glResult__))'),
        'return $group',
      ],
    )}';
  }

  String _call(GLDataProjection projection, GLResolutionStep step) {
    final resolver = step.call.resolver;
    final path = '${resolver.entity.token}.${resolver.field.name.token}';
    final String missing;
    switch (resolver.onMissing) {
      case GLMissingResult.nullValue:
        missing = '{ null }';
        break;
      case GLMissingResult.emptyList:
        missing = '{ emptyList<Any?>() }';
        break;
      case GLMissingResult.error:
        missing = 'GLResolving.required("$path")';
        break;
    }
    final above = step.parent == null ? 'client.path' : 'path_${step.parent!.name}';
    return 'GLResolving.resolve<${_keyType(resolver)}>(${_documentsOf(step)}, "${resolver.field.name.token}", "$path", '
        'client.path, $above,\n${[
      '{ document -> ${_key(resolver)} }',
      step.call.query != null
          ? '{ keys, _ -> ${_readName(projection, step)}(keys) }'
          : '{ keys, below -> ${_invoke(projection, step)} }',
      missing,
    ].join(',\n').ident()})';
  }

  /// The call of a hand-written resolver, its values converted to their stored form.
  String _invoke(GLDataProjection projection, GLResolutionStep step) {
    final resolver = step.call.resolver;
    final target = '${variableOf(resolver.entity)}.${step.call.method}';
    final context = 'GLDbContext(client.within(below), client.rows, ${_constantName(projection, step)})';
    final found = resolver.batch ? '$target($context, keys)' : 'GLResolving.each(keys) { key -> $target($context, key) }';
    final type = GLType.makeNonNull(serializer.grammar.resolverReturnType(resolver));
    final stored = serializer.inStoreForm(
        () => serializer.forField(resolver.field, () => serializer.toJsonExpr(type, 'value', context: null)));
    return 'GLResolving.stored<${_keyType(resolver)}, ${serializer.serializeType(type)}>($found) { value -> $stored }';
  }
}
