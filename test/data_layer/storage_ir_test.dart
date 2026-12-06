import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_operation_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_sort_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_storage_extension.dart';
import 'package:test/test.dart';

const model = '''
type Booking @glEntity(name: "bookings") {
  id: ID! @glId
  label: String!
  ward: Ward! @glField(storage: COLUMNS)
  nurse: Nurse @glField(storage: COLUMNS, prefix: "rn_")
  plain: Nurse
}
type Ward { code: String! @glField(name: "c") floor: Int bed: Bed @glField(storage: COLUMNS) }
type Nurse { name: String! shift: String }
type Bed { number: Int! }
input BookingInput { label: String! ward: WardInput! nurse: NurseInput }
input WardInput { code: String! floor: Int bed: BedInput }
input NurseInput { name: String! shift: String }
input BedInput { number: Int! }
input BookingFilter @glFilter(entity: "Booking") { label: String ward: WardFilter }
input WardFilter @glFilter(entity: "Ward") { code: String bed: BedFilter }
input BedFilter @glFilter(entity: "Bed") { number: Int }
type Query { a: String }
extend type Mutation @glData(entity: "Booking") { createBooking(booking: BookingInput!): ID! }
''';

GLParser parse(String source) {
  final config = GeneratorConfig.fromJson({
    'mongodbConfig': {
      'java': {'packageName': 'com.example.db'}
    },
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

  GLFieldOf(String type, String field) => parser.types[type]!.getFieldByName(field)!;

  group('the layout of a field', () {
    test('is a sub-document unless declared', () {
      expect(parser.storageOf(GLFieldOf('Booking', 'plain')), GLStorage.document);
      expect(parser.columnsPrefixOf(GLFieldOf('Booking', 'plain')), isNull);
    });

    test('has the stored name and an underscore as its prefix', () {
      expect(parser.columnsPrefixOf(GLFieldOf('Booking', 'ward')), 'ward_');
      expect(parser.columnsPrefixOf(GLFieldOf('Ward', 'bed')), 'bed_');
    });

    test('has the declared prefix', () => expect(parser.columnsPrefixOf(GLFieldOf('Booking', 'nurse')), 'rn_'));

    test('follows the stored name of the field', () {
      final p = parse('type A @glEntity { id: ID! @glId o: B @glField(name: "x", storage: COLUMNS) } '
          'type B { v: Int! } type Query { a: String }');
      expect(p.columnsPrefixOf(p.types['A']!.getFieldByName('o')!), 'x_');
    });
  });

  test('the keys of a document are the leaves, with prefixes chained', () {
    expect(parser.storedKeysOf(parser.types['Booking']!).keys, [
      '_id', 'label', 'ward_c', 'ward_floor', 'ward_bed_number', 'rn_name', 'rn_shift', 'plain',
    ]);
  });

  test('toStore writes a column field under a marker key', () {
    expect(parser.storedKeyOf(GLFieldOf('Booking', 'ward')), '.columns.ward_');
    expect(parser.storedKeyOf(GLFieldOf('Booking', 'plain')), 'plain');
  });

  test('a type knows whether it has columns', () {
    expect(parser.hasColumns(parser.types['Booking']!), isTrue);
    expect(parser.hasColumns(parser.types['Nurse']!), isFalse);
  });

  group('commands', () {
    test('nested filters and patches prefix the columns without a dot', () {
      expect(parser.nestedStoredPrefixOf(GLFieldOf('Booking', 'ward')), 'ward_');
      expect(parser.nestedStoredPrefixOf(GLFieldOf('Booking', 'plain')), 'plain.');
    });

    test('sort values are the column names', () {
      final paths = {for (final v in parser.enums['GLBookingSortField']!.values) v.value.token: parser.sortPathOf(v)};
      expect(paths, {
        'ID': '_id',
        'LABEL': 'label',
        'WARD_CODE': 'ward_c',
        'WARD_FLOOR': 'ward_floor',
        'WARD_BED_NUMBER': 'ward_bed_number',
        'NURSE_NAME': 'rn_name',
        'NURSE_SHIFT': 'rn_shift',
        'PLAIN_NAME': 'plain.name',
        'PLAIN_SHIFT': 'plain.shift',
      });
    });

    test('an insert document is flattened', () {
      final shape = parser.documentShapes[parser.inputs['BookingInput']!]!;
      expect(shape.members.map((m) => m.storedName), ['label', '.columns.ward_', '.columns.rn_']);
      expect(shape.hasColumns, isTrue);
      expect(parser.documentShapes[parser.inputs['NurseInput']!]!.hasColumns, isFalse);
    });
  });

  group('is rejected', () {
    const base = 'type Query { a: String } ';

    void rejected(String types, String message) => expect(() => parse('$base$types'), rejects(message));

    test('on a scalar', () {
      rejected('type A @glEntity { id: ID! @glId n: Int @glField(storage: COLUMNS) }',
          'A.n: storage only applies to fields of an embedded type');
    });

    test('on an entity, which cannot be stored yet', () {
      rejected('type A @glEntity { id: ID! @glId b: B @glField(storage: COLUMNS) } type B @glEntity { id: ID! @glId }',
          "A.b: 'B' is an entity");
    });

    test('on a list', () {
      rejected('type A @glEntity { id: ID! @glId b: [B!]! @glField(storage: COLUMNS) } type B { v: Int! }',
          'A.b: COLUMNS cannot store a list');
    });

    test('with a prefix and no COLUMNS', () {
      rejected('type A @glEntity { id: ID! @glId b: B @glField(prefix: "x_") } type B { v: Int! }',
          'A.b: prefix needs storage: COLUMNS');
    });

    test('for an optional object with no required member', () {
      rejected('type A @glEntity { id: ID! @glId b: B @glField(storage: COLUMNS) } type B { v: Int }',
          'A.b: an optional COLUMNS field needs a required member in B');
    });

    test('for a required object with no required member', () {
      expect(parse('${base}type A @glEntity { id: ID! @glId b: B! @glField(storage: COLUMNS) } type B { v: Int }'),
          isA<GLParser>());
    });

    test('when a column takes the name of another field', () {
      rejected(
          'type A @glEntity { id: ID! @glId b_v: Int b: B! @glField(storage: COLUMNS) } type B { v: Int! }',
          "stored name 'b_v' is already used by");
    });

    test('when two column fields share a prefix', () {
      rejected(
          'type A @glEntity { id: ID! @glId b: B! @glField(storage: COLUMNS, prefix: "p_") '
          'c: B! @glField(storage: COLUMNS, prefix: "p_") } type B { v: Int! }',
          "stored name 'p_v' is already used by");
    });

    test('when the object stores itself as columns', () {
      rejected('type A @glEntity { id: ID! @glId b: B! @glField(storage: COLUMNS) } type B { c: B @glField(storage: COLUMNS) v: Int! }',
          'stored as columns inside itself');
    });

    test('with a prefix that is not a valid stored name', () {
      rejected('type A @glEntity { id: ID! @glId b: B! @glField(storage: COLUMNS, prefix: "a.b") } type B { v: Int! }',
          "column prefix 'a.b' is not allowed");
    });
  });
}
