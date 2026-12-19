import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_filter_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_geo_extension.dart';
import 'package:test/test.dart';

const model = '''
type Point @glGeo(type: POINT) { coordinates: [Float!]! }
type Polygon @glGeo(type: POLYGON) { coordinates: [[[Float!]!]!]! }
type Car @glEntity(name: "cars") {
  id: ID! @glId
  make: String!
  location: [Float!]! @glGeo
  route: [[Float!]!]! @glGeo(type: LINESTRING)
  footprint: [[[Float!]!]!]! @glGeo
  spot: Point
  zone: Polygon
}
type Query { version: String }
type Mutation { noop: Boolean }
''';

const filterModel = '''
type Car @glEntity(name: "cars") {
  id: ID! @glId
  location: [Float!]! @glGeo
}
input CarFilter @glFilter(entity: "Car") { location: [Float!] }
type Query { version: String }
type Mutation { noop: Boolean }
''';

const geoJsonFilterModel = '''
type Point @glGeo(type: POINT) { coordinates: [Float!]! }
type Car @glEntity(name: "cars") {
  id: ID! @glId
  spot: Point
}
input CarFilter @glFilter(entity: "Car") { spot: Point }
type Query { version: String }
type Mutation { noop: Boolean }
''';

GLParser parse(String source) {
  final config = GeneratorConfig.fromJson({
    'mongodbConfig': {'java': {'packageName': 'com.example.db'}},
  });
  final parser = createGrammar(config);
  parser.parse(source);
  return parser;
}

Matcher rejects(String message) =>
    throwsA(isA<ParseException>().having((e) => e.errorMessage, 'message', contains(message)));

void main() {
  late GLParser parser;
  setUpAll(() => parser = parse(model));

  fieldOf(String type, String field) => parser.types[type]!.getFieldByName(field)!;

  group('geo fields (legacy pairs)', () {
    test('infer POINT from a one-level list', () {
      expect(parser.isGeoField(fieldOf('Car', 'location')), isTrue);
      expect(parser.geoKindOfField(fieldOf('Car', 'location')), GLGeometryKind.point);
    });

    test('honour an explicit type on an ambiguous depth', () {
      expect(parser.geoKindOfField(fieldOf('Car', 'route')), GLGeometryKind.lineString);
    });

    test('infer MULTILINESTRING from a three-level list', () {
      expect(parser.geoKindOfField(fieldOf('Car', 'footprint')), GLGeometryKind.multiLineString);
    });

    test('listDepthOf counts the nesting', () {
      expect(parser.listDepthOf(fieldOf('Car', 'location').type), 1);
      expect(parser.listDepthOf(fieldOf('Car', 'footprint').type), 3);
    });
  });

  group('geo types (GeoJSON)', () {
    test('are marked and expose their type', () {
      expect(parser.isGeoType(parser.types['Point']!), isTrue);
      expect(parser.geoKindOfType(parser.types['Point']!), GLGeometryKind.point);
      expect(parser.geoKindOfType(parser.types['Polygon']!), GLGeometryKind.polygon);
    });

    test('a field whose type is geo is not itself a geo field', () {
      expect(parser.isGeoField(fieldOf('Car', 'spot')), isFalse);
    });
  });

  group('validation', () {
    test('a depth-2 field needs an explicit type', () {
      expect(() => parse('type C @glEntity(name: "c") { id: ID! @glId p: [[Float!]!]! @glGeo }'),
          rejects('ambiguous'));
    });

    test('an explicit type must match the depth', () {
      expect(() => parse('type C @glEntity(name: "c") { id: ID! @glId p: [Float!]! @glGeo(type: POLYGON) }'),
          rejects('2-level list'));
    });

    test('the element type must be a number', () {
      expect(() => parse('type C @glEntity(name: "c") { id: ID! @glId p: [String!]! @glGeo }'),
          rejects('element type is String'));
    });

    test('nullable elements are refused', () {
      expect(() => parse('type C @glEntity(name: "c") { id: ID! @glId p: [Float]! @glGeo }'),
          rejects('non-null list elements'));
    });

    test('a GeoJSON type needs a coordinates field of the right nesting', () {
      expect(() => parse('type P @glGeo(type: POINT) { coordinates: [[Float!]!]! }\n'
              'type C @glEntity(name: "c") { id: ID! @glId p: P }'),
          rejects('needs coordinates with 1 list'));
    });

    test('a GeoJSON type cannot have extra fields', () {
      expect(() => parse('type P @glGeo(type: POINT) { coordinates: [Float!]! label: String }\n'
              'type C @glEntity(name: "c") { id: ID! @glId p: P }'),
          rejects('exactly one field'));
    });

    test('a GeoJSON type cannot be an entity', () {
      expect(() => parse('type P @glGeo(type: POINT) @glEntity(name: "p") { id: ID! @glId coordinates: [Float!]! }'),
          rejects('not an entity'));
    });

    test('a GeoJSON type needs a type', () {
      expect(() => parse('type P @glGeo { coordinates: [Float!]! }\n'
              'type C @glEntity(name: "c") { id: ID! @glId p: P }'),
          rejects('needs a type'));
    });
  });

  group('geo filters', () {
    late GLParser filtered;
    setUpAll(() => filtered = parse(filterModel));

    test('a POINT field gets GLPointFilter with the legacy operators', () {
      final filter = filtered.inputs['GLPointFilter']!;
      expect(filter.fields.map((f) => f.name.token), containsAll(['near', 'withinBox', 'withinPolygon', 'withinCircle']));
      expect(filter.fields, hasLength(4));
    });

    test('the operators carry their companion operands', () {
      expect(filtered.inputs['GLNear']!.fields.map((f) => f.name.token), containsAll(['center', 'maxDistance', 'minDistance']));
      expect(filtered.inputs['GLWithinBox']!.fields.map((f) => f.name.token), containsAll(['southWest', 'northEast']));
      expect(filtered.inputs['GLWithinPolygon']!.fields.map((f) => f.name.token), ['points']);
      expect(filtered.inputs['GLWithinCircle']!.fields.map((f) => f.name.token), containsAll(['center', 'radius']));
    });

    test('each member is marked with its geo operator', () {
      final filter = filtered.inputs['GLPointFilter']!;
      final operators = {
        for (final f in filter.fields) f.name.token: filtered.geoFilterOperatorOf(f)?.name
      };
      expect(operators['near'], 'near');
      expect(operators['withinBox'], 'withinBox');
      expect(operators['withinPolygon'], 'withinPolygon');
      expect(operators['withinCircle'], 'withinCircle');
    });

    test('the equality member is the whole geometry value', () {
      final input = filtered.inputs['CarFilter']!;
      final location = input.fields.firstWhere((f) => f.name.token == 'location');
      expect(filtered.filterMemberOf(location)!.kind, GLFilterMemberKind.equality);
    });

    test('a non-POINT geo field is not filterable yet', () {
      expect(
          () => parse('type Car @glEntity(name: "cars") { id: ID! @glId route: [[Float!]!]! @glGeo(type: LINESTRING) }\n'
              'input CarFilter @glFilter(entity: "Car") { route: [[Float!]!] }\n'
              'type Query { version: String }'),
          rejects('not supported yet'));
    });

    test('a geo field must be declared with its whole geometry value', () {
      expect(
          () => parse('type Car @glEntity(name: "cars") { id: ID! @glId location: [Float!]! @glGeo }\n'
              'input CarFilter @glFilter(entity: "Car") { location: Float }\n'
              'type Query { version: String }'),
          rejects('declare the whole geometry value'));
    });
  });

  group('geo filters (GeoJSON)', () {
    late GLParser filtered;
    setUpAll(() => filtered = parse(geoJsonFilterModel));

    test('a GeoJSON POINT field gets GLPointFilter with the GeoJSON operators', () {
      final filter = filtered.inputs['GLPointFilter']!;
      expect(filter.fields.map((f) => f.name.token), ['near', 'nearSphere', 'within', 'intersects']);
      expect(filtered.isGeoJsonComparison(filter), isTrue);
    });

    test('the GeoJSON companions take the geometry type as their operand', () {
      final near = filtered.inputs['GLNear']!;
      expect(near.fields.map((f) => f.name.token), ['center', 'maxDistance', 'minDistance']);
      expect(near.fields.first.type.token, 'Point');
      expect(filtered.isGeoJsonCompanion(near), isTrue);

      expect(filtered.inputs['GLNearSphere']!.fields.map((f) => f.name.token), ['center', 'maxDistance']);
      expect(filtered.inputs['GLWithin']!.fields.map((f) => f.name.token), ['geometry']);
      expect(filtered.inputs['GLIntersects']!.fields.map((f) => f.name.token), ['geometry']);
    });

    test('each GeoJSON member is marked with its operator', () {
      final filter = filtered.inputs['GLPointFilter']!;
      final operators = {for (final f in filter.fields) f.name.token: filtered.geoFilterOperatorOf(f)?.name};
      expect(operators['near'], 'near');
      expect(operators['nearSphere'], 'nearSphere');
      expect(operators['within'], 'within');
      expect(operators['intersects'], 'intersects');
    });

    test('the equality member is the whole geometry value', () {
      final input = filtered.inputs['CarFilter']!;
      final spot = input.fields.firstWhere((f) => f.name.token == 'spot');
      expect(filtered.filterMemberOf(spot)!.kind, GLFilterMemberKind.equality);
      expect(filtered.filterMemberOf(spot)!.entityField!.type.token, 'Point');
    });

    test('filtering the same kind in both forms is refused', () {
      expect(
          () => parse('type Point @glGeo(type: POINT) { coordinates: [Float!]! }\n'
              'type Car @glEntity(name: "cars") { id: ID! @glId location: [Float!]! @glGeo spot: Point }\n'
              'input CarFilter @glFilter(entity: "Car") { location: [Float!], spot: Point }\n'
              'type Query { version: String }'),
          rejects('both legacy and GeoJSON point'));
    });
  });
}
