import 'package:graphlink/src/parser_extensions/gl_grammar_store_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_data_projection_extension.dart';
import 'package:graphlink/src/model/gl_enum_definition.dart';
import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/extensions.dart';
import 'package:graphlink/src/model/built_in_dirctive_definitions.dart';
import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_type.dart';
import 'package:graphlink/src/model/gl_type_definition.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/model/token_info.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_entity_extension.dart';

/// What a resolved field gets when its resolver returns nothing for a key.
enum GLMissingResult { nullValue, emptyList, error }

/// How a `@glResolved` field gets its value.
class GLResolver {
  final GLTypeDefinition entity;
  final GLField field;

  /// The stored fields whose values are the key, in the order `by` names them.
  final List<GLField> keyFields;

  /// One call with every key of a level, or one call per key.
  final bool batch;
  final GLMissingResult onMissing;

  /// The class that holds a key of several fields; null when the key is the value of one field.
  final String? keyClassName;

  const GLResolver(
      {required this.entity,
      required this.field,
      required this.keyFields,
      required this.batch,
      required this.onMissing,
      this.keyClassName});

  GLType get keyType => GLType(
      keyClassName == null ? keyFields.single.type.tokenInfo : TokenInfo.ofString(keyClassName!), false);

  /// The resolver is not asked about a parent with a null key.
  bool get hasNullableKey => keyFields.any((f) => f.type.nullable);
}

/// A resolved field of the documents an operation returns: the resolver method that fills it.
class GLResolvedCall {
  final GLResolver resolver;

  /// The field as the result type declares it: its type is what the resolver returns.
  final GLField resultField;

  /// One method per shape of the field: `orders` for the whole target, `orders_IdTotal` for a selection of it.
  final String method;

  /// The selection under the field: schema path to stored path, null for what is not stored with the target.
  final Map<String, String?> selection;

  const GLResolvedCall(this.resolver, this.resultField, this.method, this.selection);
}

extension GLGrammarResolvedExtension on GLParser {
  bool isResolved(GLField field) => field.hasDirective(glResolved);

  List<GLField> storedFieldsOf(GLTypeDefinition type) => type.fields.where((f) => !isResolved(f)).toList();

  GLResolver? resolverOf(GLField field) => resolvers[field];

  List<GLResolver> resolversOf(GLTypeDefinition entity) =>
      [for (final field in entity.fields) if (resolvers[field] != null) resolvers[field]!];

  String resolverInterfaceName(GLTypeDefinition entity) => '${entity.token}Resolvers';

  void validateResolvedField(GLTypeDefinition entity, GLField field) {
    final path = '${entity.token}.${field.name.token}';
    Never fail(String message) => throw ParseException('$path: $message', info: field.name);

    if (field.hasDirective(glId)) fail('the $glId field cannot be $glResolved');
    if (field.hasDirective(glField)) fail('a $glResolved field is not stored, so $glField does not apply');
    final token = field.type.firstType.token;
    if (interfaces.containsKey(token) || unions.containsKey(token)) {
      fail("'$token' is an interface or union, which cannot be resolved yet");
    }
    _keyFieldsOf(entity, field);
  }

  List<GLField> _keyFieldsOf(GLTypeDefinition entity, GLField field) {
    final path = '${entity.token}.${field.name.token}';
    Never fail(String message) => throw ParseException('$path: $message', info: field.name);

    final by = field.getDirectiveByName(glResolved)!.getArgValue(glResolvedByArg) as List?;
    if (by == null) return [entity.fields.firstWhere((f) => f.hasDirective(glId))];
    final names = by.map((e) => e.toString().removeQuotes()).toList();
    if (names.isEmpty) fail("'$glResolvedByArg' must name at least one field");
    if (names.toSet().length != names.length) fail("'$glResolvedByArg' names a field twice");
    return names.map((name) {
      final key = entity.getFieldByName(name) ?? fail("'$name' is not a field of ${entity.token}");
      if (isResolved(key)) fail("'$name' is resolved itself, so it cannot be a key");
      if (key.type.isList || types.containsKey(key.type.token)) fail("'$name' cannot be a key: use a scalar or an enum");
      return key;
    }).toList();
  }

  /// Adds the resolver of every `@glResolved` field, for database output.
  void generateResolvers() {
    if (!storeSerialization) return;
    final generated = <String>{};
    for (final entity in entityTypes) {
      for (final field in entity.fields.where(isResolved)) {
        if (generated.add(resolverInterfaceName(entity))) _rejectDeclaredName(resolverInterfaceName(entity));
        final keyFields = _keyFieldsOf(entity, field);
        String? keyClassName;
        if (keyFields.length > 1) {
          keyClassName = '${entity.token}${field.name.token.firstUp}Key';
          _rejectDeclaredName(keyClassName);
          if (!generated.add(keyClassName)) {
            throw ParseException("Two resolved fields need the generated name '$keyClassName'", info: field.name);
          }
        }
        resolvers[field] = GLResolver(
            entity: entity,
            field: field,
            keyFields: keyFields,
            batch: field.getDirectiveByName(glResolved)!.getArgValue(glBatch) as bool? ?? true,
            onMissing: _missingResultOf(field),
            keyClassName: keyClassName);
      }
    }
  }

  /// The resolvers to call on the documents of [projection]. Resolved fields below them are theirs to fill.
  List<GLResolvedCall> resolvedCallsOf(GLDataProjection projection) {
    final result = projection.resultType;
    if (result == null) return const [];
    return [
      for (final field in result.fields)
        if (resolvers[projection.operation.entity.getFieldByName(field.name.token)] != null) _callOf(projection, field)
    ];
  }

  GLResolvedCall _callOf(GLDataProjection projection, GLField resultField) {
    final source = projection.operation.entity.getFieldByName(resultField.name.token)!;
    final declared = source.type.firstType.token;
    final selected = resultField.type.firstType.token;
    var method = source.codeName;
    if (selected != declared) {
      method += selected.startsWith('${declared}_') ? selected.substring(declared.length) : '_$selected';
    }
    final selection = <String, String?>{};
    final target = _typeNamed(selected);
    if (target != null) _addSelection(selection, target, '', '', {});
    return GLResolvedCall(resolvers[source]!, resultField, method, selection);
  }

  GLTypeDefinition? _typeNamed(String token) => projectedTypes[token] ?? types[token];

  void _addSelection(Map<String, String?> paths, GLTypeDefinition type, String path, String? storePath,
      Set<GLTypeDefinition> visiting) {
    visiting.add(type);
    final origin = type.derivedFromType ?? type;
    for (final field in type.fields) {
      final original = origin.getFieldByName(field.name.token) ?? field;
      final stored = storePath == null || isResolved(original) ? null : '$storePath${storedNameOf(original)}';
      final child = _typeNamed(field.type.firstType.token);
      final name = '$path${field.name.token}';
      if (child == null || visiting.contains(child)) {
        paths[name] = stored;
      } else {
        _addSelection(paths, child, '$name.', stored == null ? null : '$stored.', visiting);
      }
    }
    visiting.remove(type);
  }

  /// The resolver interface of each entity whose resolved fields the generated operations return, with its methods.
  Map<GLTypeDefinition, List<GLResolvedCall>> get resolverInterfaces {
    final methods = <GLTypeDefinition, Map<String, GLResolvedCall>>{};
    for (final projection in generatedDataOperations) {
      for (final call in resolvedCallsOf(projection)) {
        methods.putIfAbsent(call.resolver.entity, () => {}).putIfAbsent(call.method, () => call);
      }
    }
    return {
      for (final entity in entityTypes)
        if (methods[entity] != null) entity: methods[entity]!.values.toList()
    };
  }

  /// The types only resolved fields reach: they are not stored, but the classes of the results need them.
  Set<GLTypeDefinition> get resolvedOnlyTypes {
    final found = <GLTypeDefinition>{};
    final pending = [...storeTypes, ...projectedStoreTypes];
    while (pending.isNotEmpty) {
      for (final field in pending.removeLast().fields) {
        final type = _typeNamed(field.type.firstType.token);
        if (type != null && !isStoreType(type) && found.add(type)) pending.add(type);
      }
    }
    return found;
  }

  Set<GLEnumDefinition> get resolvedOnlyEnums {
    final stored = storeEnums;
    return {
      for (final type in [...storeTypes, ...projectedStoreTypes, ...resolvedOnlyTypes])
        for (final field in type.fields)
          if (enums.containsKey(field.type.firstType.token) && !stored.contains(enums[field.type.firstType.token]))
            enums[field.type.firstType.token]!
    };
  }

  GLMissingResult _missingResultOf(GLField field) {
    if (field.type.isList) return GLMissingResult.emptyList;
    return field.type.nullable ? GLMissingResult.nullValue : GLMissingResult.error;
  }

  void _rejectDeclaredName(String name) {
    final declared = getTokenByKey(name);
    if (declared != null) {
      throw ParseException("'$name' is the name of a generated type", info: declared.tokenInfo);
    }
  }
}
