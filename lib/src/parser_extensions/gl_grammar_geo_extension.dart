import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/model/built_in_dirctive_definitions.dart';
import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_type.dart';
import 'package:graphlink/src/model/gl_type_definition.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_entity_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_resolved_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_store_extension.dart';

/// A GeoJSON geometry, the value of `@glGeo(type:)`. `coordinates` nesting differs from the legacy
/// pair nesting: GeoJSON wraps the value, so a polygon is 3 list levels here but 2 in a bare pair.
enum GLGeometryKind {
  point,
  lineString,
  polygon,
  multiPoint,
  multiLineString,
  multiPolygon;

  static GLGeometryKind? fromName(String? name) {
    switch (name) {
      case 'POINT':
        return GLGeometryKind.point;
      case 'LINESTRING':
        return GLGeometryKind.lineString;
      case 'POLYGON':
        return GLGeometryKind.polygon;
      case 'MULTIPOINT':
        return GLGeometryKind.multiPoint;
      case 'MULTILINESTRING':
        return GLGeometryKind.multiLineString;
      case 'MULTIPOLYGON':
        return GLGeometryKind.multiPolygon;
      default:
        return null;
    }
  }

  /// List nesting of the legacy coordinate pair (`[N!]!` is 1).
  int get pairDepth {
    if (this == GLGeometryKind.point) return 1;
    if (this == GLGeometryKind.lineString || this == GLGeometryKind.polygon || this == GLGeometryKind.multiPoint) return 2;
    if (this == GLGeometryKind.multiLineString) return 3;
    return 4; // multiPolygon
  }

  /// List nesting of the GeoJSON `coordinates` value.
  int get coordinatesDepth {
    if (this == GLGeometryKind.point) return 1;
    if (this == GLGeometryKind.lineString || this == GLGeometryKind.multiPoint) return 2;
    if (this == GLGeometryKind.polygon || this == GLGeometryKind.multiLineString) return 3;
    return 4; // multiPolygon
  }
}

extension GLGrammarGeoExtension on GLParser {
  bool isGeoType(GLTypeDefinition type) => type.hasDirective(glGeo);

  bool isGeoField(GLField field) => field.hasDirective(glGeo);

  /// The geometry a `@glGeo` type holds (GeoJSON form): its declared `type`.
  GLGeometryKind? geoKindOfType(GLTypeDefinition type) =>
      GLGeometryKind.fromName(type.getDirectiveByName(glGeo)?.getArgValueAsString(glGeoTypeArg));

  /// The geometry a `@glGeo` field holds (legacy form): the declared `type`, else inferred from the
  /// list nesting. Null for a depth-2 field with no `type` (ambiguous — validation rejects it).
  GLGeometryKind? geoKindOfField(GLField field) {
    final kind = GLGeometryKind.fromName(field.getDirectiveByName(glGeo)?.getArgValueAsString(glGeoTypeArg));
    if (kind != null) return kind;
    switch (listDepthOf(field.type)) {
      case 1:
        return GLGeometryKind.point;
      case 3:
        return GLGeometryKind.multiLineString;
      case 4:
        return GLGeometryKind.multiPolygon;
      default:
        return null;
    }
  }

  /// Whether [field]'s type is a `@glGeo` geometry type (GeoJSON form).
  bool isGeoFieldType(GLField field) {
    final type = types[field.type.firstType.token];
    return type != null && isGeoType(type);
  }

  /// The geometry a field of a `@glGeo` type holds (GeoJSON form).
  GLGeometryKind? geoKindOfFieldType(GLField field) {
    final type = types[field.type.firstType.token];
    return type == null ? null : geoKindOfType(type);
  }

  /// Whether [field] holds geospatial data in either form: a legacy `@glGeo` field, or a field of a `@glGeo` type.
  bool isGeoValueField(GLField field) => isGeoField(field) || isGeoFieldType(field);

  /// The geometry [field] holds, whatever its form.
  GLGeometryKind? geoKindOfValueField(GLField field) =>
      isGeoField(field) ? geoKindOfField(field) : geoKindOfFieldType(field);

  /// The GeoJSON `type` member a geometry of [kind] is written with (`Point`, `LineString`, …).
  String geoJsonTypeName(GLGeometryKind kind) => '${kind.name[0].toUpperCase()}${kind.name.substring(1)}';

  /// Number of nested list levels of a type: `[N!]!` is 1, `[[N!]!]!` is 2.
  int listDepthOf(GLType type) {
    var depth = 0;
    var current = type;
    while (current is GLListType) {
      depth++;
      current = current.type;
    }
    return depth;
  }

  void validateGeo() {
    for (final type in types.values) {
      if (type.hasDirective(glGeo)) _validateGeoType(type);
    }
    final embedded = embeddedTypes;
    for (final type in types.values) {
      if (!isEntity(type) && !embedded.contains(type)) continue;
      for (final field in type.fields) {
        if (field.hasDirective(glGeo)) _validateGeoField(type, field);
      }
    }
  }

  void _validateGeoType(GLTypeDefinition type) {
    if (isEntity(type)) {
      throw ParseException('${type.token}: $glGeo marks a GeoJSON geometry, not an entity', info: type.tokenInfo);
    }
    final explicit = type.getDirectiveByName(glGeo)?.getArgValueAsString(glGeoTypeArg);
    final kind = GLGeometryKind.fromName(explicit);
    if (kind == null) {
      throw ParseException('${type.token}: $glGeo on a type needs a type (POINT, LINESTRING, POLYGON, …)',
          info: type.tokenInfo);
    }
    final fields = type.fields;
    if (fields.length != 1 || fields.single.name.token != 'coordinates') {
      throw ParseException('${type.token}: a @glGeo(type: $explicit) type needs exactly one field named "coordinates"',
          info: type.tokenInfo);
    }
    final coordinates = fields.single;
    if (coordinates.type.nullable) {
      throw ParseException('${type.token}.coordinates: must be non-null', info: coordinates.name);
    }
    _checkNumeric(type.token, coordinates);
    final depth = listDepthOf(coordinates.type);
    if (depth != kind.coordinatesDepth) {
      throw ParseException(
          '${type.token}: @glGeo(type: $explicit) needs coordinates with ${kind.coordinatesDepth} list '
          'level(s), but the field has $depth',
          info: coordinates.name);
    }
  }

  void _validateGeoField(GLTypeDefinition owner, GLField field) {
    final path = '${owner.token}.${field.name.token}';
    if (isResolved(field)) {
      throw ParseException('$path: $glGeo cannot mark a resolved field', info: field.name);
    }
    if (field.arguments.isNotEmpty) {
      throw ParseException('$path: $glGeo cannot mark a field with arguments', info: field.name);
    }
    _checkNumeric(path, field);
    final depth = listDepthOf(field.type);
    final explicit = field.getDirectiveByName(glGeo)?.getArgValueAsString(glGeoTypeArg);
    final kind = GLGeometryKind.fromName(explicit);
    if (kind != null) {
      if (kind.pairDepth != depth) {
        throw ParseException('$path: @glGeo(type: $explicit) needs a ${kind.pairDepth}-level list, but the field has $depth',
            info: field.name);
      }
    } else if (depth == 2) {
      throw ParseException(
          '$path: a 2-level list is ambiguous (LINESTRING, POLYGON or MULTIPOINT) — set @glGeo(type: …)',
          info: field.name);
    }
  }

  void _checkNumeric(String path, GLField field) {
    final token = field.type.firstType.token;
    if (!(valueKindOf(token)?.isNumber ?? false)) {
      throw ParseException('$path: $glGeo needs a list of numbers; its element type is $token', info: field.name);
    }
    if (field.type.firstType.nullable || _hasNullableInnerList(field.type)) {
      throw ParseException('$path: $glGeo needs non-null list elements', info: field.name);
    }
  }

  bool _hasNullableInnerList(GLType type) {
    var current = type;
    var outermost = true;
    while (current is GLListType) {
      if (!outermost && current.nullable) return true;
      outermost = false;
      current = current.type;
    }
    return current.nullable;
  }
}
