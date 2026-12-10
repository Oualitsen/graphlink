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

const _matchableKeys = {'ID', 'String', 'Int', 'Long'};

/// How a `@glResolved` field gets its value.
class GLResolver {
  final GLTypeDefinition entity;
  final GLField field;

  /// The type that holds the fields `by` names: [entity], or the type of [field].
  final GLTypeDefinition byType;

  /// The stored fields of [entity] whose values are the key.
  final List<GLField> keyFields;

  /// Non-null when the resolver is generated.
  final GLRelation? relation;

  /// One call with every key of a level, or one call per key.
  final bool batch;
  final GLMissingResult onMissing;

  /// The class that holds a key of several fields; null when the key is the value of one field.
  final String? keyClassName;

  const GLResolver(
      {required this.entity,
      required this.field,
      required this.byType,
      required this.keyFields,
      this.relation,
      required this.batch,
      required this.onMissing,
      this.keyClassName});

  GLType get keyType => GLType(
      keyClassName == null ? keyFields.single.type.tokenInfo : TokenInfo.ofString(keyClassName!), false);

  /// The resolver is not asked about a parent with a null key.
  bool get hasNullableKey => keyFields.any((f) => f.type.nullable);
}

/// What a generated resolver reads: the rows of [target] whose [matchedField] is one of the keys.
class GLRelation {
  final GLTypeDefinition target;
  final GLField matchedField;

  /// The field is a list.
  final bool many;

  const GLRelation(this.target, this.matchedField, {required this.many});
}

/// The read a generated resolver makes for one level.
class GLRelationQuery {
  final String collection;

  /// The stored name of the matched field.
  final String matchedPath;

  /// The target, or the projected type of it that the field selects.
  final GLTypeDefinition resultType;

  /// The stored paths to fetch; null for whole documents.
  final List<String>? storedPaths;

  /// The resolved fields of the rows.
  final List<GLResolvedCall> calls;

  const GLRelationQuery(this.collection, this.matchedPath, this.resultType, this.storedPaths, this.calls);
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

  /// Non-null when the resolver is generated.
  final GLRelationQuery? query;

  const GLResolvedCall(this.resolver, this.resultField, this.method, this.selection, [this.query]);
}

class _ResolverSpec {
  final GLTypeDefinition byType;
  final List<GLField> keyFields;
  final GLRelation? relation;
  final bool batch;

  const _ResolverSpec(this.byType, this.keyFields, this.relation, this.batch);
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
    _specOf(entity, field);
  }

  /// Reads `@glResolved` with every default filled in. Nothing else reads its arguments.
  _ResolverSpec _specOf(GLTypeDefinition entity, GLField field) {
    final path = '${entity.token}.${field.name.token}';
    Never fail(String message) => throw ParseException('$path: $message', info: field.name);

    final directive = field.getDirectiveByName(glResolved)!;
    final targetName = field.type.firstType.token;
    final target = types[targetName];
    final infer = directive.getArgValue(glResolvedInferArg) as bool? ?? true;
    final generated = infer && target != null && isEntity(target);
    final batch = directive.getArgValue(glBatch) as bool?;

    final byTypeName = directive.getArgValueAsString(glResolvedByTypeArg);
    if (byTypeName != null && byTypeName != entity.token && byTypeName != targetName) {
      fail("'$glResolvedByTypeArg' must be ${entity.token} or $targetName");
    }
    final byType = byTypeName == null || byTypeName == entity.token ? entity : target;
    if (byType == null || (byType != entity && !generated)) {
      fail("'$glResolvedByTypeArg' is for generated resolvers: name fields of ${entity.token} in '$glResolvedByArg'");
    }

    final by = directive.getArgValue(glResolvedByArg);
    final names = by == null
        ? [idFieldOf(byType).name.token]
        : (by as List).map((e) => e.toString().removeQuotes()).toList();
    if (names.isEmpty) fail("'$glResolvedByArg' must name at least one field");
    if (names.toSet().length != names.length) fail("'$glResolvedByArg' names a field twice");
    if (generated && names.length > 1) fail('a generated resolver takes one field: name one, or set infer: false');
    if (generated && batch != null) {
      fail("'$glBatch' is for hand-written resolvers: add infer: false or remove it");
    }
    final byFields = names.map((name) {
      final key = byType.getFieldByName(name);
      if (key == null) {
        final forgotten = generated && byTypeName == null && target.getFieldByName(name) != null;
        fail("'$name' is not a field of ${byType.token}${forgotten ? ': add byType: "$targetName"' : ''}");
      }
      if (isResolved(key)) fail("'$name' is resolved itself, so it cannot be a key");
      if (generated) {
        final token = key.type.token;
        if (key.type.isList || !(_matchableKeys.contains(token) || enums.containsKey(token))) {
          fail("'$name' cannot be matched: use ${_matchableKeys.join(', ')} or an enum, or set infer: false");
        }
      } else if (key.type.isList || types.containsKey(key.type.token)) {
        fail("'$name' cannot be a key: use a scalar or an enum");
      }
      return key;
    }).toList();

    if (!generated) return _ResolverSpec(byType, byFields, null, batch ?? true);

    final type = field.type;
    if (type is GLListType && type.type.isList) {
      fail('a generated resolver fills one list, not a list of lists: set infer: false');
    }
    // On a self-reference byType cannot tell the sides apart, so the field does.
    final onTarget = target == entity ? field.type.isList : byType == target;
    if (!onTarget && field.type.isList) {
      fail('the id of $targetName matches one row: make the field single, or set byType: "$targetName"');
    }
    final matched = onTarget ? byFields.single : idFieldOf(target);
    final key = onTarget ? idFieldOf(entity) : byFields.single;
    if (matched.type.token != key.type.token) {
      fail('$targetName.${matched.name.token} is ${matched.type.token} and ${entity.token}.${key.name.token} is '
          '${key.type.token}: the two sides of a key need the same type');
    }
    return _ResolverSpec(byType, [key], GLRelation(target, matched, many: field.type.isList), true);
  }

  /// Adds the resolver of every `@glResolved` field, for database output.
  void generateResolvers() {
    if (!storeSerialization) return;
    final generated = <String>{};
    for (final entity in entityTypes) {
      for (final field in entity.fields.where(isResolved)) {
        final spec = _specOf(entity, field);
        final handWritten = spec.relation == null;
        if (handWritten && generated.add(resolverInterfaceName(entity))) {
          _rejectDeclaredName(resolverInterfaceName(entity));
        }
        String? keyClassName;
        if (spec.keyFields.length > 1) {
          keyClassName = '${entity.token}${field.name.token.firstUp}Key';
          _rejectDeclaredName(keyClassName);
          if (!generated.add(keyClassName)) {
            throw ParseException("Two resolved fields need the generated name '$keyClassName'", info: field.name);
          }
        }
        resolvers[field] = GLResolver(
            entity: entity,
            field: field,
            byType: spec.byType,
            keyFields: spec.keyFields,
            relation: spec.relation,
            batch: spec.batch,
            onMissing: _missingResultOf(field),
            keyClassName: keyClassName);
      }
    }
  }

  /// The resolvers to call on the documents of [projection]. What is below a generated one is listed in its query;
  /// what is below a hand-written one is its own to fill.
  List<GLResolvedCall> resolvedCallsOf(GLDataProjection projection) {
    final result = projection.resultType;
    if (result == null) return const [];
    return _callsOn(projection.operation.entity, result, const {});
  }

  /// The command of a generated resolver, in the words of the store.
  Map<String, Object> relationCommandOf(GLRelationQuery query) => store.dialect.relationCommand(query);

  List<GLResolvedCall> _callsOn(GLTypeDefinition entity, GLTypeDefinition result, Set<String> followed) {
    final calls = <GLResolvedCall>[];
    for (final field in result.fields) {
      final source = entity.getFieldByName(field.name.token);
      final resolver = source == null ? null : resolvers[source];
      if (resolver == null) continue;
      // Only a whole type can hold itself, and following it again would never end.
      final step = '${entity.token}.${field.name.token}:${field.type.firstType.token}';
      if (resolver.relation != null && followed.contains(step)) continue;
      calls.add(_callOf(resolver, field, {...followed, step}));
    }
    return calls;
  }

  GLResolvedCall _callOf(GLResolver resolver, GLField resultField, Set<String> followed) {
    final source = resolver.field;
    final declared = source.type.firstType.token;
    final selected = resultField.type.firstType.token;
    var method = source.codeName;
    if (selected != declared) {
      method += selected.startsWith('${declared}_') ? selected.substring(declared.length) : '_$selected';
    }
    final selection = <String, String?>{};
    final type = _typeNamed(selected);
    if (type != null) _addSelection(selection, type, '', '', {});
    final relation = resolver.relation;
    final query = relation == null
        ? null
        : GLRelationQuery(
            collectionNameOf(relation.target),
            storedNameOf(relation.matchedField),
            type!,
            selected == declared ? null : storedPathsOf(type),
            _callsOn(relation.target, type, followed));
    return GLResolvedCall(resolver, resultField, method, selection, query);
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

  /// The resolver interface of each entity with hand-written resolved fields the generated operations return.
  Map<GLTypeDefinition, List<GLResolvedCall>> get resolverInterfaces {
    final methods = <GLTypeDefinition, Map<String, GLResolvedCall>>{};
    void add(GLResolvedCall call) {
      final query = call.query;
      if (query != null) return query.calls.forEach(add);
      methods.putIfAbsent(call.resolver.entity, () => {}).putIfAbsent(call.method, () => call);
    }

    for (final projection in generatedDataOperations) {
      resolvedCallsOf(projection).forEach(add);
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
