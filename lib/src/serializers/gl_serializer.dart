import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/model/gl_directive.dart';
import 'package:graphlink/src/model/gl_enum_definition.dart';
import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_input_definition.dart';
import 'package:graphlink/src/model/gl_interface_definition.dart';
import 'package:graphlink/src/model/gl_token.dart';
import 'package:graphlink/src/model/gl_token_with_fields.dart';
import 'package:graphlink/src/model/gl_input_mapping.dart';
import 'package:graphlink/src/model/gl_directives_mixin.dart';
import 'package:graphlink/src/model/gl_type.dart';
import 'package:graphlink/src/model/gl_type_definition.dart';
import 'package:graphlink/src/model/scalar_codec.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_scalar_codec_extension.dart';
import 'package:graphlink/src/utils.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_maps_to_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_json_extension.dart';

import 'package:graphlink/src/serializers/gl_import_rendering.dart';
import 'package:graphlink/src/serializers/gl_mapping_serializer.dart';

abstract class GLSerializer extends GLImportRendering {
  GLSerializer(super.grammar, {super.typeMapOverrides, required super.importPrefix});

  /// Converts a parsed GraphQL default value into a target-language literal
  /// expression. [type] is the field's declared GraphQL type (used to resolve
  /// whether a bare-identifier value is an enum reference or a scalar).
  /// [value] is the raw [GLField.initialValue] as produced by the parser:
  ///   - [int] / [double] / [bool] — emit as-is
  ///   - [String] with surrounding quotes (e.g. `"anonymous"`) — strip quotes,
  ///     format as a language string literal
  ///   - [String] bare identifier (e.g. `USER`) — format as enum reference
  ///     (`EnumType.value`) when [type] resolves to a known enum
  ///   - [List] — format as a language list literal (recursively)
  ///   - `null` — emit null literal
  /// Must be implemented by every language serializer.
  /// When [needsConst] is true (Dart only), the outermost list/map/object
  /// literal is prefixed with `const`.  Inner elements are NOT prefixed
  /// because Dart's const-context propagation makes them implicitly const.
  String serializeDefaultLiteral(GLType type, Object? value, {bool needsConst = false});

  /// A string literal of the target language whose value is [decoded] (a GraphQL
  /// string literal already resolved by [decodeGraphqlString]).
  /// Must be implemented by every language serializer.
  String stringLiteral(String decoded);

  /// The decoder member of an interface whose only implementation is synthetic
  /// ([GLInterfaceDefinition.syntheticImplementation]): it returns that
  /// implementation directly and never reads `__typename`. Called in place of
  /// the dispatching decoder.
  /// Must be implemented by every language serializer.
  String serializeSyntheticInterfaceFromJson(GLInterfaceDefinition interface);

  /// The expression that turns [json], a raw JSON value in the target language
  /// (`dynamic`, `Any?`, `Object`, `unknown`), into the scalar's type using
  /// [codec]. [json] is substituted for `{}` in the codec's `fromJson` template.
  /// When [nullable], a null [json] yields null instead of reaching the template.
  /// Must be implemented by every language serializer.
  String scalarFromJson(GLScalarCodec codec, String json, {required bool nullable, GLImportSink? context});

  /// The expression that turns [value], a value of the scalar's type, into a JSON
  /// value using [codec]. [value] is substituted for `{}` in the codec's `toJson`
  /// template. When [nullable], a null [value] yields null instead of reaching it.
  /// Must be implemented by every language serializer.
  String scalarToJson(GLScalarCodec codec, String value, {required bool nullable});

  /// The expression that turns [value], a code value of [type], into its JSON value:
  /// codec, then the type's own `toJson`, null-safe at every list level.
  /// [context] is the file being written, for languages that add imports.
  /// Must be implemented by every language serializer.
  String toJsonExpr(GLType type, String value, {int depth = 0, GLImportSink? context});

  /// The expression that turns [json], a raw JSON value, into a code value of [type]:
  /// codec, then the type's own `fromJson`, null-safe at every list level.
  /// Must be implemented by every language serializer.
  String fromJsonExpr(GLType type, String json, {int depth = 0, GLImportSink? context});

  /// The codec that decodes values of [type], or null when the scalar is a plain alias.
  GLScalarCodec? fromJsonCodecOf(GLType type) {
    final codec = grammar.scalarCodecOf(type.token);
    return codec != null && codec.canDecode ? codec : null;
  }

  /// The codec that encodes values of [type], or null when the scalar is a plain alias.
  GLScalarCodec? toJsonCodecOf(GLType type) {
    final codec = grammar.scalarCodecOf(type.token);
    return codec != null && codec.canEncode ? codec : null;
  }


  String serializeEnumDefinition(GLEnumDefinition def) {
    if (shouldSkipSerialization(directives: def.getDirectives(), mode: mode)) {
      return "";
    }
    return serializeWithImport(
        def, doSerializeEnumDefinition(def));
  }

  String serialzeEnumValue(GLEnumValue value) {
    if (shouldSkipSerialization(
        directives: value.getDirectives(), mode: mode)) {
      return "";
    }
    return doSerializeEnumValue(value);
  }

  String doSerializeEnumDefinition(GLEnumDefinition def);

  String doSerializeEnumValue(GLEnumValue value);

  String serializeField(GLField def, bool immutable, bool isTypeField,
      {bool isOverride = false}) {
    if (shouldSkipSerialization(directives: def.getDirectives(), mode: mode)) {
      return "";
    }
    return '${serializeFieldDeprecation(def)}${doSerializeField(def, immutable, isTypeField, isOverride: isOverride)}';
  }

  String doSerializeField(GLField def, bool immutable, bool isTypeField,
      {bool isOverride = false});
  String serializeType(GLType def);

  /// Returns the language-specific deprecation marker for [field] (e.g. an
  /// annotation or JSDoc comment), or an empty string if the field is not
  /// marked `@deprecated`.
  String serializeFieldDeprecation(GLField field);

  /// Returns the language-specific deprecation marker for [value] (e.g. an
  /// annotation or JSDoc comment), or an empty string if the enum value is not
  /// marked `@deprecated`.
  String serializeEnumValueDeprecation(GLEnumValue value);

  String serializeInputDefinition(GLInputDefinition def) {
    if (shouldSkipSerialization(directives: def.getDirectives(), mode: mode)) {
      return "";
    }
    return serializeWithImport(
        def, doSerializeInputDefinition(def));
  }

  String doSerializeInputDefinition(GLInputDefinition def);

  String serializeTypeDefinition(GLTypeDefinition def) {
    if (shouldSkipSerialization(directives: def.getDirectives(), mode: mode)) {
      return "";
    }
    return serializeWithImport(
        def, doSerializeTypeDefinition(def));
  }

  String doSerializeTypeDefinition(GLTypeDefinition def);

  bool emitsToJson(GLTokenWithFields def) => !(def is GLTypeDefinition && def.skipJsonMethods) && grammar.jsonMethodsOf(def).to;

  bool emitsFromJson(GLTokenWithFields def) => !(def is GLTypeDefinition && def.skipJsonMethods) && grammar.jsonMethodsOf(def).from;

  String serializeDecorators(List<GLDirectiveValue> list,
      {String joiner = "\n"}) {
    var decorators = GLGrammarExtension.extractDecorators(
        directives: list, mode: grammar.mode);
    if (decorators.isEmpty) {
      return "";
    }
    return "${serializeListText(decorators, withParenthesis: false, join: joiner)}$joiner";
  }

  /// The `@glMapsTo` mapping generator of the language, or null when it has none.
  GLMappingSerializer? get mapping => null;

  /// The `to<Target>()` methods of [def], one per `@glMapsTo` it declares.
  List<String> generateMappingMethods(GLTokenWithFields def) {
    final serializer = mapping;
    if (serializer == null || grammar.mapsInMapperClass(def)) return [];
    return [
      for (final resolved in grammar.resolveMappings(def, mode))
        if (resolved.plan.derivesAnythingFromSource) serializer.toMethod(def, resolved.target, resolved.plan),
    ].where((s) => s.isNotEmpty).toList();
  }

  /// The mapper class file of [def], or null when [def] maps through inline methods or maps to nothing.
  String? serializeMapperClass(GLTokenWithFields def) {
    final serializer = mapping;
    if (serializer == null || !grammar.mapsInMapperClass(def)) return null;
    final methods = [
      for (final resolved in grammar.resolveMappings(def, mode))
        if (resolved.plan.derivesAnythingFromSource) serializer.mapperMethod(def, resolved.target, resolved.plan),
    ];
    if (methods.isEmpty) return null;
    return serializer.mapperFile(def, methods, mapperImportLines(def));
  }

  /// The name of [def] in generated code: the `@glExternal` class when it has one.
  String mappingTypeName(GLTokenWithFields def) => getTypeNameFromGQExternal(def.token) ?? def.mappingCodeName;

  String getMapperFileName(GLTokenWithFields def) => mapping!.mapperFileName(def);

  List<String> mapperImportLines(GLTokenWithFields def) {
    final lines = <String>{};
    for (final token in grammar.mapperDependencies(def)) {
      final directives = token is GLDirectivesMixin ? token as GLDirectivesMixin : null;
      final line = directives != null && directives.isExternal
          ? (directives.externalImport == null ? '' : serializeImport(directives.externalImport!))
          : serializeImportToken(token);
      if (line.trim().isNotEmpty) lines.add(line);
    }
    for (final nested in grammar.nestedMapperSources(def)) {
      lines.add(mapping!.mapperImport(nested));
    }
    return lines.toList();
  }

  String serializeToken(GLToken token) {
    if (token is GLEnumDefinition) {
      return serializeEnumDefinition(token);
    }
    if (token is GLTypeDefinition) {
      return serializeTypeDefinition(token);
    }
    if (token is GLInputDefinition) {
      return serializeInputDefinition(token);
    }

    throw "${token} is not an enum/type/input definition";
  }
}
