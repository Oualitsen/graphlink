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
