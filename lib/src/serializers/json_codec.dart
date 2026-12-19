import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_token.dart';
import 'package:graphlink/src/model/gl_input_definition.dart';
import 'package:graphlink/src/model/scalar_codec.dart';
import 'package:graphlink/src/model/gl_token_with_fields.dart';
import 'package:graphlink/src/model/gl_type.dart';
import 'package:graphlink/src/model/gl_type_definition.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_geo_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_patch_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_source_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_storage_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_store_extension.dart';
import 'package:graphlink/src/serializers/gl_serializer.dart';

/// The conversion members of a declaration whose language splits them: the ones of an instance, and the static ones
/// (a companion object, for example).
class GLConversionMembers {
  final List<String> instance;
  final List<String> companion;

  const GLConversionMembers({this.instance = const [], this.companion = const []});
}

/// What a conversion is for. The wire form is the JSON of the API; the store form is what the database holds.
class GLCodecScope {
  final bool storing;

  /// The value tag of the field being converted, null outside the store form or for values stored as their JSON value.
  final GLStoreTag? tag;

  /// True while a server controller builds its conversions: values of a source type then keep the real object next to
  /// their JSON form, and are read back from it.
  final bool carriesSource;

  /// Names the value in the message of a list element a client refuses to decode.
  final String? checkPath;

  const GLCodecScope({this.storing = false, this.tag, this.carriesSource = false, this.checkPath});

  const GLCodecScope.store({this.tag})
      : storing = true,
        carriesSource = false,
        checkPath = null;

  GLCodecScope withTag(GLStoreTag? tag) =>
      GLCodecScope(storing: storing, tag: tag, carriesSource: carriesSource, checkPath: checkPath);

  GLCodecScope carrying() => GLCodecScope(storing: storing, tag: tag, carriesSource: true, checkPath: checkPath);

  GLCodecScope checking(String path) =>
      GLCodecScope(storing: storing, tag: tag, carriesSource: carriesSource, checkPath: path);
}

/// The one place that decides how a value of a GraphQL type is turned into JSON and back, and which conversion methods
/// (`toJson` / `fromJson`, `toStore` / `fromStore`) a type, input, enum or interface carries.
///
/// The walk is the same in every language and respects nullability at every level: list, then scalar codec, then enum,
/// then type/input/interface/union (their own conversion methods), then the plain scalar. A language only supplies the
/// leaves and the shape of its methods.
abstract class GLJsonCodec {
  final GLSerializer owner;

  GLJsonCodec(this.owner);

  GLParser get grammar => owner.grammar;

  /// The conversion of one [field]: its value tag in the store form, none in the wire form.
  GLCodecScope forField(GLCodecScope scope, GLField field, {GLStoreTag? tag}) =>
      scope.withTag(scope.storing ? tag ?? grammar.storeTagOf(field) : null);

  /// The scope of [field] in the store form.
  GLCodecScope storeScopeOf(GLField field, {GLStoreTag? tag}) => forField(const GLCodecScope.store(), field, tag: tag);

  bool carriesSourceFor(GLCodecScope scope, GLType type) => scope.carriesSource && grammar.sourceTypeNames.contains(type.token);

  /// The key of [field] in the map it is written to. A field stored as columns gets the marker and its prefix, which
  /// [flattenColumns] resolves.
  String wireKeyOf(GLCodecScope scope, GLField field) {
    if (!scope.storing) return field.name.token;
    return grammar.storedKeyOf(field);
  }

  bool storesColumns(GLCodecScope scope, GLField field) => scope.storing && grammar.isColumns(field);

  /// What `fromStore` reads [field] from: its key in [map], or the columns of [map] that [field] owns.
  String storedValueOf(GLCodecScope scope, GLField field, String map, String Function(String key) index) {
    if (!storesColumns(scope, field)) return index(wireKeyOf(scope, field));
    return columnsRead(field.type.nullable, map, grammar.columnsPrefixOf(field)!);
  }

  /// The members of [map] whose keys start with [prefix], without it; null when [nullable] and none holds a value.
  String columnsRead(bool nullable, String map, String prefix) =>
      'GLStore.${nullable ? 'columnsOrNull' : 'columns'}($map, "$prefix")';

  /// Wraps the map `toStore` builds when some of its fields are stored as columns.
  String flattenColumns(GLCodecScope scope, String map, Iterable<GLField> fields) =>
      '${flatStart(scope, fields)}$map${flatEnd(scope, fields)}';

  String flatStart(GLCodecScope scope, Iterable<GLField> fields) =>
      scope.storing && fields.any(grammar.isColumns) ? 'GLStore.flat(' : '';

  String flatEnd(GLCodecScope scope, Iterable<GLField> fields) => flatStart(scope, fields).isEmpty ? '' : ')';

  /// Writes a value with its GraphLink value tag through the generated store runtime.
  String writeTagged(GLStoreTag tag, String value) => 'GLStore.${tag.write}($value)';

  /// Reads a tagged value back to its JSON value through the generated store runtime.
  String readTagged(GLStoreTag tag, String json, {String? checkPath}) => 'GLStore.${tag.read}($json)';

  /// The expression that turns [value], a code value of [type], into its JSON value: scalar codec, then the type's own
  /// conversion method, null-safe at every list level. [context] is the file being written, for its imports.
  String toExpr(GLType type, String value,
      {GLCodecScope scope = const GLCodecScope(), int depth = 0, GLImportSink? context}) {
    if (type is GLListType) {
      final element = elementVariable(depth);
      final body = toExpr(type.inlineType, element, scope: scope, depth: depth + 1, context: context);
      return listToJson(type, value, element, body, context);
    }
    final json = _leafToJson(scope, type, value);
    final tag = scope.tag;
    return tag == null ? json : writeTagged(tag, json);
  }

  String _leafToJson(GLCodecScope scope, GLType type, String value) {
    final codec = owner.toJsonCodecOf(type);
    if (codec != null) return scalarToJson(codec, value, nullable: type.nullable);
    if (grammar.isEnum(type.token) || grammar.isProjectableType(type.token)) return modelToJson(scope, type, value);
    return value;
  }

  /// The expression that turns [json], a raw JSON value, into a code value of [type].
  String fromExpr(GLType type, String json,
      {GLCodecScope scope = const GLCodecScope(), int depth = 0, GLImportSink? context}) {
    if (type is GLListType) {
      final element = elementVariable(depth);
      final body = fromExpr(type.inlineType, element, scope: scope, depth: depth + 1, context: context);
      return listFromJson(scope, type, json, element, body, context);
    }
    final tag = scope.tag;
    return _leafFromJson(scope, type, tag == null ? json : readTagged(tag, json, checkPath: scope.checkPath), context);
  }

  String _leafFromJson(GLCodecScope scope, GLType type, String json, GLImportSink? context) {
    final codec = owner.fromJsonCodecOf(type);
    if (codec != null) return scalarFromJson(scope, codec, json, nullable: type.nullable, context: context);
    if (grammar.isEnum(type.token)) return enumFromJson(scope, type, json, context: context);
    if (grammar.isProjectableType(type.token)) return modelFromJson(scope, type, json, context: context);
    return plainFromJson(scope, type, json, context: context);
  }

  String elementVariable(int depth) => 'e$depth';

  /// [body] is the conversion of one element, written in terms of [element]; it equals [element] when elements need no
  /// conversion.
  String listToJson(GLType list, String value, String element, String body, GLImportSink? context);

  /// [body] is the conversion of one element, written in terms of [element].
  String listFromJson(GLCodecScope scope, GLType list, String json, String element, String body, GLImportSink? context);

  /// An enum, or a type/input/interface/union, to its JSON form through its own conversion method.
  String modelToJson(GLCodecScope scope, GLType type, String value);

  String enumFromJson(GLCodecScope scope, GLType type, String json, {GLImportSink? context});

  /// A type/input/interface/union from its JSON form through its own conversion method.
  String modelFromJson(GLCodecScope scope, GLType type, String json, {GLImportSink? context});

  /// A scalar without a codec: the cast or number coercion the language needs.
  String plainFromJson(GLCodecScope scope, GLType type, String json, {GLImportSink? context});

  String scalarFromJson(GLCodecScope scope, GLScalarCodec codec, String json, {required bool nullable, GLImportSink? context});

  String scalarToJson(GLScalarCodec codec, String value, {required bool nullable});

  /// What the store holds of [def] beyond its wire methods.
  GLStoreKind storeKindOf(GLTokenWithFields def) {
    if (def is GLInputDefinition) return grammar.dataInputKindOf(def) == null && grammar.documentShapes[def] != null ? GLStoreKind.document : GLStoreKind.none;
    if (def is! GLTypeDefinition) return GLStoreKind.none;
    if (grammar.isGeoType(def)) return GLStoreKind.geo;
    if (grammar.isStoreType(def)) return GLStoreKind.entity;
    return GLStoreKind.none;
  }
}

enum GLStoreKind { none, entity, geo, document }
