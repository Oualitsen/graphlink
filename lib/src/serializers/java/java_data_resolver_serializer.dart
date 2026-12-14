import 'package:graphlink/src/code_gen_utils.dart';
import 'package:graphlink/src/extensions.dart';
import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_store_dialect.dart';
import 'package:graphlink/src/model/gl_type.dart';
import 'package:graphlink/src/model/gl_type_definition.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_data_projection_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_entity_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_resolved_extension.dart';
import 'package:graphlink/src/serializers/java/java_data_serializer.dart';
import 'package:graphlink/src/serializers/java/java_imports.dart';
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

  String _valueType(GLResolvedCall call) =>
      serializer.serializeType(serializer.grammar.resolverReturnType(call.resolver)).toBoxedType;

  String _file(List<String> subPackages, String body) => [
        for (final subPackage in subPackages) 'import $_package.$subPackage.*;',
        'import ${JavaImports.bigDecimal};',
        'import java.util.Arrays;',
        'import java.util.List;',
        'import java.util.Map;',
        'import java.util.Objects;',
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
    final others = fields.map((f) => 'Objects.equals(this.${f.codeName}, key.${f.codeName})').join(' && ');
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
              returnType: 'public int', methodName: 'hashCode', statements: ['return Objects.hash($values);']),
          '@Override',
          utils.createMethod(returnType: 'public String', methodName: 'toString', statements: [
            'return ${utils.interpolate(['$name(', Interpolation('Arrays.asList($values)'), ')'])};',
          ]),
        ]));
  }

  /// The value of [field] in the stored map [map], decoded; null when it has none.
  String _read(GLField field, String map, String path) {
    final value = '$map.get("${serializer.grammar.storedNameOf(field)}")';
    return serializer.codeGenUtils.ternaryOp(
        condition: '$value == null',
        positiveStatement: 'null',
        negativeStatement: 'GLStore.field("$path", $value, () -> ${serializer.inStoreForm(() => serializer.forField(field, () => serializer.fromJsonExpr(field.type, value)))})');
  }

  /// The key of one stored document, null when a part of it is.
  String _key(GLResolver resolver) {
    final parts = [for (final field in resolver.keyFields) _read(field, 'document', resolver.keyPathOf(field))];
    return resolver.keyClassName == null ? parts.single : '${resolver.keyClassName}.of(${parts.join(', ')})';
  }

  String resolveMethodName(GLDataProjection projection) => 'resolve_${data.methodName(projection)}';

  /// The constants and the methods that fill the resolved fields of one operation.
  List<String> members(GLDataProjection projection) {
    final steps = serializer.grammar.resolutionStepsOf(projection);
    if (steps.isEmpty) return const [];
    final constants = <String>[];
    final methods = <String>[];
    final statements = <String>['List<$_map> resolved = GLResolving.copies(documents);'];
    for (final step in steps) {
      final call = step.call;
      final name = '${data.methodName(projection)}_${step.name}';
      if (call.query == null) {
        constants.add('private static final GLSelection GL_$name = new GLSelection(${data.javaLiteral(call.selection)});');
      } else {
        constants.add(
            'private static final $_map GL_$name = ${data.javaLiteral(serializer.grammar.relationCommandOf(call.query!))};');
        methods.add(_readMethod(call, name));
      }
      final resolve = _call(step, name);
      if (!step.hasChildren) {
        statements.add('$resolve;');
        continue;
      }
      statements.add('GLResolutionPath path_${step.name} = $resolve;');
      statements.add('List<$_map> documents_${step.name} = '
          'GLResolving.documents(${_documentsOf(step)}, "${call.resolver.field.name.token}");');
    }
    statements.add('return resolved;');
    return [
      ...constants,
      serializer.codeGenUtils.createMethod(
          returnType: 'private List<$_map>',
          methodName: resolveMethodName(projection),
          arguments: ['List<$_map> documents'],
          statements: statements),
      ...methods,
    ];
  }

  String _documentsOf(GLResolutionStep step) => step.parent == null ? 'resolved' : 'documents_${step.parent!.name}';

  /// The generated resolver of [call]: one read for all the keys, grouped by the matched field.
  String _readMethod(GLResolvedCall call, String name) {
    final resolver = call.resolver;
    final relation = resolver.relation!;
    final matched = relation.matchedField;
    final encoded = serializer.inStoreForm(() => serializer.forField(
        matched, () => serializer.toJsonExpr(GLType.makeNonNull(matched.type), 'key', context: null)));
    final group = relation.many
        ? 'GLResolving.groupMany(rows, row -> ${_read(matched, 'row', relation.matchedPath)})'
        : 'GLResolving.groupOne(rows, row -> ${_read(matched, 'row', relation.matchedPath)}, "${resolver.entity.token}.${resolver.field.name.token}")';
    return serializer.codeGenUtils.createMethod(
        returnType: 'private Map<${_keyType(resolver)}, Object>',
        methodName: 'read_$name',
        arguments: ['List<${_keyType(resolver)}> keys'],
        statements: [
          'Object stored = keys.stream().map(key -> $encoded).collect(Collectors.toList());',
          '$_map glResult__ = adapter.execute(GLDbBinder.bind(GL_$name, Collections.singletonMap("$glKeysSlot", stored)));',
          'List<$_map> rows = GLResolving.copies(GLDbBinder.documents(glResult__));',
          'return $group;',
        ]);
  }

  String _call(GLResolutionStep step, String name) {
    final call = step.call;
    final resolver = call.resolver;
    final path = '${resolver.entity.token}.${resolver.field.name.token}';
    final String missing;
    switch (resolver.onMissing) {
      case GLMissingResult.nullValue:
        missing = 'key -> null';
        break;
      case GLMissingResult.emptyList:
        missing = 'key -> new ArrayList<>()';
        break;
      case GLMissingResult.error:
        missing = 'GLResolving.required("$path")';
        break;
    }
    return 'GLResolving.<${_keyType(resolver)}>resolve(${_documentsOf(step)}, "${resolver.field.name.token}", "$path", '
        'client.path, ${step.parent == null ? 'client.path' : 'path_${step.parent!.name}'},\n${[
      'document -> ${_key(resolver)}',
      '(keys, below) -> ${call.query != null ? 'read_$name(keys)' : _invoke(call, name)}',
      missing,
    ].join(',\n').ident()})';
  }

  /// The call of a hand-written resolver, its values converted to their stored form.
  String _invoke(GLResolvedCall call, String name) {
    final resolver = call.resolver;
    final target = '${variableOf(resolver.entity)}.${call.method}';
    final context = 'new GLDbContext(client.within(below), client.rows, GL_$name)';
    final found =
        resolver.batch ? '$target($context, keys)' : 'GLResolving.each(keys, key -> $target($context, key))';
    final type = GLType.makeNonNull(serializer.grammar.resolverReturnType(resolver));
    final stored = serializer.inStoreForm(
        () => serializer.forField(resolver.field, () => serializer.toJsonExpr(type, 'value', context: null)));
    return 'GLResolving.stored($found, value -> $stored)';
  }
}
