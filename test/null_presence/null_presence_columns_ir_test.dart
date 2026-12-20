import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_null_presence_extension.dart';
import 'package:test/test.dart';

const schema = '''
type Booking @glEntity(name: "bookings") {
  id: ID! @glId
  ward: Ward @glField(storage: COLUMNS)
  nurse: Nurse @glField(storage: COLUMNS, prefix: "rn_")
  plain: Nurse
}
type Ward { code: String! @glField(name: "c") floor: Int bed: Bed @glField(storage: COLUMNS) }
type Nurse { name: String! shift: String }
type Bed { number: Int! }
type Query { a: String }
''';

void main() {
  late GLParser parser;
  setUpAll(() {
    final config = GeneratorConfig.fromJson({
      'mongodbConfig': {
        'dart': {'packageName': 'db'}
      },
    });
    parser = createGrammar(config)..parse(schema);
  });

  List<String> keys(String field) => parser.columnKeysOf(parser.types['Booking']!.getFieldByName(field)!);

  test('a columns field lists the stored keys of its members under its prefix', () {
    expect(keys('nurse'), ['rn_name', 'rn_shift']);
  });

  test('stored names and nested columns are resolved', () {
    expect(keys('ward'), ['ward_c', 'ward_floor', 'ward_bed_number']);
  });

  test('a field stored as a document has no column keys', () {
    expect(keys('plain'), isEmpty);
  });
}
