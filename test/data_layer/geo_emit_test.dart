import 'dart:io';

import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/generators/database_generator.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:graphlink/src/model/gl_mongo_dialect.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_filter_extension.dart';
import 'package:test/test.dart';

const schema = '''
type Car @glEntity(name: "cars") {
  id: ID! @glId
  location: [Float!]! @glGeo
}
input CarFilter @glFilter(entity: "Car") { location: [Float!] }
extend type Query {
  findCars(filter: CarFilter): [Car!]! @glData(entity: "Car")
}
''';

const geoJsonSchema = '''
type Point @glGeo(type: POINT) { coordinates: [Float!]! }
type Car @glEntity(name: "cars") {
  id: ID! @glId
  spot: Point
}
input CarFilter @glFilter(entity: "Car") { spot: Point }
extend type Query {
  findCars(filter: CarFilter): [Car!]! @glData(entity: "Car")
}
''';

const _configs = {
  'dart': {'dart': {'packageName': 'db'}},
  'java': {'java': {'packageName': 'com.example.db'}},
  'kotlin': {'kotlin': {'packageName': 'com.example.db'}},
  'typescript': {'typescript': <String, dynamic>{}},
  'python': {'python': <String, dynamic>{}},
  'go': {'go': {'packageName': 'db'}},
};

Future<Map<String, String>> generate(String language, [String source = schema]) async {
  final directory = Directory.systemTemp.createTempSync('geo_emit_$language');
  final config = GeneratorConfig.fromJson({'outputDir': directory.path, 'mongodbConfig': _configs[language]});
  final parser = createGrammar(config)..parse(source, validate: false);
  parser.parse(buildExtraGql(parser, config)!);
  final paths = await generateDatabaseClasses(parser, config, DateTime.now());
  return {
    for (final path in paths) path.substring(directory.path.length + 1): File(path).readAsStringSync(),
  };
}

void main() {
  const dialect = GLMongoDialect();

  test('the dialect names the legacy operator keys and shapes', () {
    expect(dialect.geoOperatorKey(GLGeoFilterOperator.near), r'$near');
    expect(dialect.geoOperatorKey(GLGeoFilterOperator.withinBox), r'$geoWithin');
    expect(dialect.geoOperatorKey(GLGeoFilterOperator.withinPolygon), r'$geoWithin');
    expect(dialect.geoOperatorKey(GLGeoFilterOperator.withinCircle), r'$geoWithin');
    expect(dialect.geoWithinShape(GLGeoFilterOperator.withinBox), r'$box');
    expect(dialect.geoWithinShape(GLGeoFilterOperator.withinPolygon), r'$polygon');
    expect(dialect.geoWithinShape(GLGeoFilterOperator.withinCircle), r'$center');
    expect(dialect.geoWithinShape(GLGeoFilterOperator.near), isNull);
    expect(dialect.geoOperatorKey(GLGeoFilterOperator.nearSphere), r'$nearSphere');
    expect(dialect.geoOperatorKey(GLGeoFilterOperator.within), r'$geoWithin');
    expect(dialect.geoOperatorKey(GLGeoFilterOperator.intersects), r'$geoIntersects');
    expect(dialect.geoWithinShape(GLGeoFilterOperator.within), r'$geometry');
    expect(dialect.geoWithinShape(GLGeoFilterOperator.intersects), r'$geometry');
  });

  test('dart emits the legacy point operators', () async {
    final files = await generate('dart');
    final near = files['inputs/gl_near.dart']!;
    expect(near, contains(r"'\$near': center.map((e0) => GLStore.real(e0)).toList()"));
    expect(near, contains(r"operators['\$maxDistance'] = GLStore.real(maxDistance)"));
    expect(near, contains(r"operators['\$minDistance'] = GLStore.real(minDistance)"));

    expect(files['inputs/gl_within_box.dart'], contains(r"'\$geoWithin': {'\$box': ["));
    expect(files['inputs/gl_within_polygon.dart'], contains(r"'\$geoWithin': {'\$polygon': points.map"));
    expect(files['inputs/gl_within_circle.dart'], contains(r"'\$geoWithin': {'\$center': ["));

    final filter = files['inputs/car_filter.dart']!;
    expect(filter, contains("locationFilter != null ? null : location?.map((e0) => GLStore.real(e0)).toList()"));
    expect(filter, contains("locationFilter?.toStore()"));
  });

  test('dart emits the GeoJSON point operators and wrap', () async {
    final files = await generate('dart', geoJsonSchema);
    final near = files['inputs/gl_near.dart']!;
    expect(near, contains(r"'\$geometry': center.toStore()"));
    expect(near, contains(r"geometry['\$maxDistance'] = GLStore.real(maxDistance)"));
    expect(near, contains(r"geometry['\$minDistance'] = GLStore.real(minDistance)"));
    expect(near, contains(r"return {'\$near': geometry}"));

    expect(files['inputs/gl_near_sphere.dart'], contains(r"return {'\$nearSphere': geometry}"));
    expect(files['inputs/gl_within.dart'], contains(r"'\$geoWithin': {'\$geometry': geometry.toStore()}"));
    expect(files['inputs/gl_intersects.dart'], contains(r"'\$geoIntersects': {'\$geometry': geometry.toStore()}"));

    final point = files['types/point.dart']!;
    expect(point, contains("'type': 'Point'"));
    expect(point, contains(r"coordinates.map((e0) => GLStore.real(e0)).toList()"));

    final filter = files['inputs/car_filter.dart']!;
    expect(filter, contains('spotFilter != null ? null : spot?.toStore()'));
    expect(filter, contains('spotFilter?.toStore()'));
  });

  for (final language in ['java', 'kotlin', 'typescript', 'python', 'go']) {
    test('$language emits the GeoJSON point operators', () async {
      final files = await generate(language, geoJsonSchema);
      final all = files.values.join('\n');
      for (final operator in [r'$geometry', r'$nearSphere', r'$geoIntersects']) {
        expect(all, contains(operator), reason: '$language is missing $operator');
      }
    });
  }

  for (final language in ['java', 'kotlin', 'typescript', 'python', 'go']) {
    test('$language emits the legacy point operator keys', () async {
      final files = await generate(language);
      final all = files.values.join('\n');
      for (final operator in [r'$near', r'$geoWithin', r'$box', r'$polygon', r'$center', r'$maxDistance', r'$minDistance']) {
        expect(all, contains(operator), reason: '$language is missing $operator');
      }
    });
  }
}
