import 'package:graphlink/src/parser_extensions/gl_grammar_store_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_data_projection_extension.dart';
import 'package:graphlink/src/model/gl_fragment.dart';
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
  /// Follows the entity's field when a later pass replaces it.
  GLField field;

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

  GLResolver(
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

  /// Names the stored key [field] of [entity] in the message when its value has the wrong type.
  String keyPathOf(GLField field) => '${entity.token}.${field.name.token}';
}

/// What a generated resolver reads: the rows of [target] whose [matchedField] is one of the keys.
class GLRelation {
  final GLTypeDefinition target;
  final GLField matchedField;

  /// The field is a list.
  final bool many;

  const GLRelation(this.target, this.matchedField, {required this.many});

  /// Names the matched field in the message when a row holds a value of the wrong type.
  String get matchedPath => '${target.token}.${matchedField.name.token}';
}

/// The read a generated resolver makes for one level.
class GLRelationQuery {
  final String collection;

  /// The stored name of the matched field.
  final String matchedPath;

  /// The stored paths to fetch; null for whole documents.
  final List<String>? storedPaths;

  const GLRelationQuery(this.collection, this.matchedPath, this.storedPaths);
}

/// A resolved field of the documents an operation selects, with what is resolved below it.
class GLResolvedCall {
  final GLResolver resolver;

  /// The field as the class at this position declares it.
  final GLField resultField;

  /// The selection under the field: schema path to stored path, null for what is not stored with the target.
  final Map<String, String?> selection;

  final List<GLResolvedCall> children;

  /// Non-null when the resolver is generated.
  final GLRelationQuery? query;

  const GLResolvedCall(this.resolver, this.resultField, this.selection, this.children, [this.query]);

  /// One method per resolved field, whatever is selected under it.
  String get method => resolver.field.codeName;
}

/// One call of an operation in the order it runs: every call of a level before what is below them.
class GLResolutionStep {
  final GLResolvedCall call;

  /// The step whose rows this one fills; null for the documents of the operation.
  final GLResolutionStep? parent;

  GLResolutionStep(this.call, this.parent);

  /// The code names of the fields down to this one: unique within an operation.
  String get name => [if (parent != null) parent!.name, call.resultField.codeName].join('_');

  bool get hasChildren => call.children.isNotEmpty;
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

  /// A pass that replaces a field must say so: its resolver is found by the field.
  void moveResolver(GLField replaced, GLField field) {
    final resolver = resolvers.remove(replaced);
    if (resolver != null) resolvers[field] = resolver..field = field;
  }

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
    final target = types[token];
    if (target != null && target.isExternal) fail("'$token' is $glExternal, which cannot be resolved");
    _specOf(entity, field);
    if (storeSerialization) validateStoreCodec(entity.token, field);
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
      if (entity.fields.any(isResolved)) rowTypes[entity] = _rowClassOf(entity);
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

  /// What a hand-written resolver of an entity returns: the entity itself when it has no resolved field, else its
  /// row class, which has none.
  GLTypeDefinition rowTypeOf(GLTypeDefinition entity) => rowTypes[entity] ?? entity;

  /// What the method of [resolver] returns for one key.
  GLType resolverReturnType(GLResolver resolver) {
    final declared = resolver.field.type;
    final target = types[declared.firstType.token];
    final element = target != null && isEntity(target) ? rowTypeOf(target).tokenInfo : null;
    GLType of(GLType type, bool nullable) {
      if (type is GLListType) return GLListType(of(type.type, type.type.nullable), nullable);
      return GLType(element ?? type.tokenInfo, nullable);
    }

    return of(declared, resolver.onMissing == GLMissingResult.nullValue);
  }

  GLTypeDefinition _rowClassOf(GLTypeDefinition entity) {
    final name = '${entity.token}Row';
    final declared = getTokenByKey(name);
    if (declared != null) {
      throw ParseException("'$name' is the row class of ${entity.token}: rename the type '$name'",
          info: declared.tokenInfo);
    }
    return GLTypeDefinition(
        name: entity.tokenInfo.ofNewName(name),
        nameDeclared: false,
        fields: storedFieldsOf(entity),
        interfaceNames: {},
        directives: [],
        derivedFromType: entity,
        extension: false);
  }

  void registerRowTypes() {
    for (final row in rowTypes.values) {
      projectedTypes[row.token] = row;
      projectedStoreTypes.add(row);
    }
  }

  /// The resolvers to call on the documents of [projection], each with what is resolved below it.
  List<GLResolvedCall> resolvedCallsOf(GLDataProjection projection) {
    final result = projection.resultType;
    final block = projection.element?.block;
    final entity = projection.operation.entity;
    if (result == null || block == null || (result.derivedFromType ?? result).token != entity.token) return const [];
    return _callsOn(entity, result, _selectionOn(entity, block.projections));
  }

  List<GLResolutionStep> resolutionStepsOf(GLDataProjection projection) {
    final steps = [for (final call in resolvedCallsOf(projection)) GLResolutionStep(call, null)];
    for (var i = 0; i < steps.length; i++) {
      steps.addAll(steps[i].call.children.map((child) => GLResolutionStep(child, steps[i])));
    }
    return steps;
  }

  /// The entities whose hand-written resolvers [operations] call, at any level, in the order the schema declares them so
  /// that a new operation does not reorder what a client takes.
  List<GLTypeDefinition> handWrittenEntitiesOf(Iterable<GLDataProjection> operations) {
    final used = {
      for (final operation in operations)
        for (final step in resolutionStepsOf(operation))
          if (step.call.query == null) step.call.resolver.entity
    };
    return entityTypes.where(used.contains).toList();
  }

  /// The command of a generated resolver, in the words of the store.
  Map<String, Object> relationCommandOf(GLRelationQuery query) => store.dialect.relationCommand(query);

  // What is resolved follows the selection, not the fields of [result]: a class can have a field the selection leaves
  // out, such as the back-edge an all-fields fragment drops to end a cycle.
  List<GLResolvedCall> _callsOn(GLTypeDefinition entity, GLTypeDefinition result, Map<String, GLProjection> selected) {
    final calls = <GLResolvedCall>[];
    for (final field in result.fields) {
      final projection = selected[field.name.token];
      final source = entity.getFieldByName(field.name.token);
      final resolver = source == null ? null : resolvers[source];
      if (projection != null && resolver != null) calls.add(_callOf(resolver, field, projection));
    }
    return calls;
  }

  /// The fields selected on [type], fragments expanded, with the keys of the resolved ones.
  Map<String, GLProjection> _selectionOn(GLTypeDefinition type, Map<String, GLProjection> block) {
    final selected = collectProjection(block, type.token);
    addResolverKeys(type, selected);
    return selected;
  }

  /// The selection under [projection] of the field [source]; empty for a scalar.
  Map<String, GLProjection> _selectionUnder(GLField source, GLProjection projection) {
    final type = types[source.type.firstType.token];
    final block = projection.block;
    if (type == null || block == null) return {};
    final selected = _selectionOn(type, block.projections);
    final matched = resolvers[source]?.relation?.matchedField;
    if (matched != null) selected.putIfAbsent(matched.name.token, () => plainProjection(matched));
    return selected;
  }

  GLResolvedCall _callOf(GLResolver resolver, GLField resultField, GLProjection projection) {
    final declared = resolver.field.type.firstType.token;
    final selectedName = resultField.type.firstType.token;
    final type = _typeNamed(selectedName);
    final selected = _selectionUnder(resolver.field, projection);
    final selection = <String, String?>{};
    if (type != null) _addSelection(selection, type, selected, '', '');
    final target = types[declared];
    final children =
        type != null && target != null && isEntity(target) ? _callsOn(target, type, selected) : <GLResolvedCall>[];
    final relation = resolver.relation;
    final query = relation == null
        ? null
        : GLRelationQuery(collectionNameOf(relation.target), storedNameOf(relation.matchedField),
            selectedName == declared ? null : storedPathsOf(type!));
    return GLResolvedCall(resolver, resultField, selection, children, query);
  }

  GLTypeDefinition? _typeNamed(String token) => projectedTypes[token] ?? types[token];

  void _addSelection(Map<String, String?> paths, GLTypeDefinition type, Map<String, GLProjection> selected, String path,
      String? storePath) {
    final origin = type.derivedFromType ?? type;
    for (final field in type.fields) {
      final projection = selected[field.name.token];
      if (projection == null) continue;
      final original = origin.getFieldByName(field.name.token) ?? field;
      final stored = storePath == null || isResolved(original) ? null : '$storePath${storedNameOf(original)}';
      final child = _typeNamed(field.type.firstType.token);
      final name = '$path${field.name.token}';
      if (child == null) {
        paths[name] = stored;
      } else {
        _addSelection(paths, child, _selectionUnder(original, projection), '$name.', stored == null ? null : '$stored.');
      }
    }
  }

  /// The hand-written resolved fields the generated operations select, by entity.
  Map<GLTypeDefinition, List<GLResolvedCall>> get resolverInterfaces {
    final methods = <GLTypeDefinition, Map<GLResolver, GLResolvedCall>>{};
    void add(GLResolvedCall call) {
      if (call.query == null) {
        methods.putIfAbsent(call.resolver.entity, () => {}).putIfAbsent(call.resolver, () => call);
      }
      call.children.forEach(add);
    }

    for (final projection in generatedDataOperations) {
      resolvedCallsOf(projection).forEach(add);
    }
    return {
      for (final entity in entityTypes)
        if (methods[entity] != null) entity: methods[entity]!.values.toList()
    };
  }

  /// The plain types resolved fields reach: their values are written into stored documents before decoding.
  Set<GLTypeDefinition> get resolvedPlainTypes {
    final found = <GLTypeDefinition>{};
    final pending = <GLField>[for (final entity in entityTypes) ...entity.fields.where(isResolved)];
    while (pending.isNotEmpty) {
      final type = types[pending.removeLast().type.firstType.token];
      if (type != null && !isEntity(type) && found.add(type)) pending.addAll(type.fields);
    }
    return found;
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
