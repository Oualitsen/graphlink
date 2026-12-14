import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_token.dart';
import 'package:graphlink/src/model/gl_type.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_source_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_storage_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_store_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_validation_extension.dart';
import 'package:graphlink/src/serializers/gl_serializer.dart';

/// The one place that decides how a value of a GraphQL type is turned into JSON and back.
///
/// The same walk also produces the database form (`toStore` / `fromStore`): see [inStoreForm].
///
/// The walk is the same in every language and respects nullability at every level:
/// list, then scalar codec, then enum, then type/input/interface/union (their own
/// `toJson`/`fromJson`), then the plain scalar. A language only supplies the leaves.
mixin JsonExpressions on GLSerializer {
  bool _carriesSource = false;

  /// True while a server controller builds its conversions: values of a source type then keep the real object
  /// next to their JSON form, and are read back from it.
  bool get carriesSource => _carriesSource;

  String carryingSource(String Function() build) {
    final previous = _carriesSource;
    _carriesSource = true;
    try {
      return build();
    } finally {
      _carriesSource = previous;
    }
  }

  bool carriesSourceFor(GLType type) => _carriesSource && grammar.sourceTypeNames.contains(type.token);

  bool _storing = false;
  GLStoreTag? _tag;

  /// True while the `toStore` / `fromStore` methods of a store type are built.
  bool get storing => _storing;

  /// The tag of the field being converted, null outside the store form or for values stored as their JSON value.
  GLStoreTag? get storeTag => _tag;

  T inStoreForm<T>(T Function() build) {
    final previous = _storing;
    _storing = true;
    try {
      return build();
    } finally {
      _storing = previous;
    }
  }

  /// Wraps the conversion of one field, so its values get the field's tag.
  T forField<T>(GLField field, T Function() build, {GLStoreTag? tag}) {
    final previous = _tag;
    _tag = _storing ? tag ?? grammar.storeTagOf(field) : null;
    try {
      return build();
    } finally {
      _tag = previous;
    }
  }

  /// The key of [field] in the map it is written to. A field stored as columns gets the marker and its prefix, which
  /// [flattenColumns] resolves.
  String wireKeyOf(GLField field) {
    if (!_storing) return field.name.token;
    return grammar.storedKeyOf(field);
  }

  bool storesColumns(GLField field) => _storing && grammar.isColumns(field);

  /// What `fromStore` reads [field] from: its key in [map], or the columns of [map] that [field] owns.
  String storedValueOf(GLField field, String map, String Function(String key) index) {
    if (!storesColumns(field)) return index(wireKeyOf(field));
    return columnsRead(field.type.nullable, map, grammar.columnsPrefixOf(field)!);
  }

  /// The members of [map] whose keys start with [prefix], without it; null when [nullable] and none holds a value.
  String columnsRead(bool nullable, String map, String prefix) =>
      'GLStore.${nullable ? 'columnsOrNull' : 'columns'}($map, "$prefix")';

  /// Wraps the map `toStore` builds when some of its fields are stored as columns.
  String flattenColumns(String map, Iterable<GLField> fields) => '${flatStart(fields)}$map${flatEnd(fields)}';

  String flatStart(Iterable<GLField> fields) => _storing && fields.any(grammar.isColumns) ? 'GLStore.flat(' : '';

  String flatEnd(Iterable<GLField> fields) => flatStart(fields).isEmpty ? '' : ')';

  /// Writes a value with its GraphLink value tag through the generated store runtime.
  String writeTagged(GLStoreTag tag, String value) => 'GLStore.${tag.write}($value)';

  /// Reads a tagged value back to its JSON value through the generated store runtime.
  String readTagged(GLStoreTag tag, String json) => 'GLStore.${tag.read}($json)';

  @override
  String toJsonExpr(GLType type, String value, {int depth = 0, GLImportSink? context}) {
    if (type is GLListType) {
      final element = elementVariable(depth);
      final body = toJsonExpr(type.inlineType, element, depth: depth + 1, context: context);
      return listToJson(type, value, element, body, context);
    }
    final tag = _tag;
    final json = _leafToJson(type, value);
    return tag == null ? json : writeTagged(tag, json);
  }

  String _leafToJson(GLType type, String value) {
    final codec = toJsonCodecOf(type);
    if (codec != null) return scalarToJson(codec, value, nullable: type.nullable);
    if (grammar.isEnum(type.token) || grammar.isProjectableType(type.token)) return modelToJson(type, value);
    return value;
  }

  @override
  String fromJsonExpr(GLType type, String json, {int depth = 0, GLImportSink? context}) {
    if (type is GLListType) {
      final element = elementVariable(depth);
      final body = fromJsonExpr(type.inlineType, element, depth: depth + 1, context: context);
      return listFromJson(type, json, element, body, context);
    }
    final tag = _tag;
    return _leafFromJson(type, tag == null ? json : readTagged(tag, json), context);
  }

  String _leafFromJson(GLType type, String json, GLImportSink? context) {
    final codec = fromJsonCodecOf(type);
    if (codec != null) return scalarFromJson(codec, json, nullable: type.nullable, context: context);
    if (grammar.isEnum(type.token)) return enumFromJson(type, json);
    if (grammar.isProjectableType(type.token)) return modelFromJson(type, json);
    return plainFromJson(type, json, context: context);
  }

  String elementVariable(int depth) => 'e$depth';

  /// [body] is the conversion of one element, written in terms of [element]; it equals
  /// [element] when elements need no conversion.
  String listToJson(GLType list, String value, String element, String body, GLImportSink? context);

  /// [body] is the conversion of one element, written in terms of [element].
  String listFromJson(GLType list, String json, String element, String body, GLImportSink? context);

  /// An enum, or a type/input/interface/union, to its JSON form through its own `toJson`.
  String modelToJson(GLType type, String value);

  String enumFromJson(GLType type, String json);

  /// A type/input/interface/union from its JSON form through its own `fromJson`.
  String modelFromJson(GLType type, String json);

  /// A scalar without a codec: the cast or number coercion the language needs.
  String plainFromJson(GLType type, String json, {GLImportSink? context});
}
