import 'dart:io';

import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:graphlink/src/model/gl_input_definition.dart';
import 'package:graphlink/src/model/gl_type.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_native_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_operation_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_store_extension.dart';
import 'package:test/test.dart';

const mappings = <String, Object?>{
  'DateTime': 'String',
  'BigDecimal': 'String',
  'Date': 'String',
  'Millis': {
    'type': 'int',
    'db': {'store': 'long', 'epoch': 'millis'}
  },
  'Secs': {
    'type': 'int',
    'db': {'store': 'long'}
  },
  'Small': {
    'type': 'int',
    'db': {'store': 'int'}
  },
  'Cents': {
    'type': 'String',
    'db': {'store': 'decimal'}
  },
  'Ratio': {
    'type': 'double',
    'db': {'store': 'double'}
  },
  'Count': {'type': 'int', 'jsonType': 'Int', 'fromJson': '{}', 'toJson': '{}'},
  'Code': {
    'type': 'String',
    'db': {'store': 'string', 'ordered': true}
  },
  'Label': {
    'type': 'String',
    'db': {'store': 'string'}
  },
  'Ref': {
    'type': 'String',
    'db': {'store': 'objectId'}
  },
};

const model = '''
scalar DateTime
scalar Long
scalar BigDecimal
scalar Date
scalar Millis
scalar Secs
scalar Small
scalar Cents
scalar Ratio
scalar Count
scalar Code
scalar Label
scalar Ref
type Item @glEntity(name: "items") {
  id: ID! @glId
  stamp: Millis!
  secs: Secs!
  small: Small!
  price: Cents!
  ratio: Ratio!
  count: Count!
  code: Code!
  label: Label!
  ref: Ref!
  hits: Long
  big: BigDecimal
  age: Int
  name: String!
}
input ItemFilter @glFilter(entity: "Item") { stamp: Millis count: Count label: Label price: Cents code: Code }
input ItemPatch @glPatch(entity: "Item") { stamp: Millis count: Count price: Cents small: Small ratio: Ratio code: Code label: Label }
type Query { version: String }
type Mutation { logout: Boolean }
''';

const results = '''
type Totals {
  n: Long! @glAggregate(fn: COUNT)
  cents: Cents! @glAggregate(fn: SUM, field: "price")
  count: Long! @glAggregate(fn: SUM, field: "count")
  money: BigDecimal! @glAggregate(fn: SUM, field: "price")
  mean: BigDecimal @glAggregate(fn: AVG, field: "price")
  ratio: Float! @glAggregate(fn: SUM, field: "ratio")
  spread: Float @glAggregate(fn: STD_DEV_POP, field: "count")
}
''';

GLParser parse(String extra, {Map<String, Object?> overrides = const {}}) {
  final config = GeneratorConfig.fromJson({
    'typeMappings': {...mappings, ...overrides},
    'mongodbConfig': {
      'java': {'packageName': 'com.example.db'}
    },
  });
  final parser = createGrammar(config);
  parser.parse('$model\n$extra', validate: false);
  parser.parse(buildExtraGql(parser, config)!);
  return parser;
}

String sdl(GLType type) {
  final inner = type is GLListType ? '[${sdl(type.type)}]' : type.token;
  return type.nullable ? inner : '$inner!';
}

Matcher rejects(String message) =>
    throwsA(isA<ParseException>().having((e) => e.errorMessage, 'message', contains(message)));

Iterable<String> membersOf(GLInputDefinition input) => input.fields.map((f) => f.name.token);

String change(String update) =>
    'a: GLUpdateResult! @glData(native: """{ "update": "items", "updates": [ { "q": { "name": "x" }, "u": $update } ] }""")';

void main() {
  late GLParser parser;
  setUpAll(() => parser = parse(''));

  group('valueKindOf', () {
    test('built-ins by name', () {
      expect({
        for (final t in ['Int', 'Long', 'Float', 'BigDecimal', 'DateTime', 'Date', 'String', 'ID', 'Boolean']) t: parser.valueKindOf(t)
      }, {
        'Int': GLValueKind.int32,
        'Long': GLValueKind.int64,
        'Float': GLValueKind.real,
        'BigDecimal': GLValueKind.decimal,
        'DateTime': GLValueKind.dateTime,
        'Date': GLValueKind.isoDate,
        'String': GLValueKind.text,
        'ID': GLValueKind.text,
        'Boolean': GLValueKind.boolean,
      });
    });

    test('a custom scalar by its store, else its jsonType', () {
      expect(parser.valueKindOf('Millis'), GLValueKind.int64);
      expect(parser.valueKindOf('Small'), GLValueKind.int32);
      expect(parser.valueKindOf('Cents'), GLValueKind.decimal);
      expect(parser.valueKindOf('Ratio'), GLValueKind.real);
      expect(parser.valueKindOf('Count'), GLValueKind.int64);
      expect(parser.valueKindOf('Ref'), GLValueKind.objectId);
      expect(parser.valueKindOf('Label'), GLValueKind.text);
      expect(parser.valueKindOf('Item'), isNull);
    });

    test('a scalar with no jsonType and no db has no kind', () {
      final bare = parse('scalar Bare', overrides: {'Bare': 'String'});
      expect(bare.valueKindOf('Bare'), isNull);
    });

    test('a number is always ordered, a string store only by declaration', () {
      expect(['Millis', 'Secs', 'Small', 'Cents', 'Ratio', 'Count', 'Code', 'Long'].map(parser.isOrderedToken), everyElement(isTrue));
      expect(['Label', 'Ref', 'String', 'ID', 'Boolean'].map(parser.isOrderedToken), everyElement(isFalse));
    });

    test('"ordered": false is refused on a number or a date store', () {
      for (final store in ['int', 'long', 'double', 'decimal', 'date', 'dateTime']) {
        expect(
            () => GeneratorConfig.fromJson({
                  'typeMappings': {
                    'X': {
                      'type': 'String',
                      'db': {'store': store, 'ordered': false}
                    }
                  },
                  'mongodbConfig': {
                    'java': {'packageName': 'a'}
                  },
                }),
            throwsA(isA<ArgumentError>().having((e) => e.message, 'message', contains('always ordered'))),
            reason: store);
      }
    });
  });

  group('a number scalar works like a number', () {
    test('its store tag', () {
      final tags = {for (final f in parser.types['Item']!.fields) f.name.token: parser.storeTagOf(f)?.name};
      expect(tags['stamp'], 'wide');
      expect(tags['small'], 'whole');
      expect(tags['ratio'], 'real');
      expect(tags['price'], 'decimal');
      expect(tags['count'], 'wide');
      expect(tags['label'], isNull);
    });

    test('range filters without "ordered"', () {
      for (final name in ['GLMillisFilter', 'GLCountFilter', 'GLCentsFilter', 'GLCodeFilter']) {
        expect(membersOf(parser.inputs[name]!), containsAll(['gt', 'gte', 'lt', 'lte']), reason: name);
      }
      expect(membersOf(parser.inputs['GLLabelFilter']!), isNot(contains('gt')));
    });

    test('sort values', () {
      final values = parser.enums['GLItemSortField']!.values.map((v) => v.value.token).toList();
      expect(values, containsAll(['STAMP', 'SECS', 'SMALL', 'PRICE', 'RATIO', 'COUNT', 'CODE']));
      expect(values, isNot(contains('LABEL')));
      expect(values, isNot(contains('REF')));
    });

    test('patch operators: inc, mul, min, max on a number, min and max on an ordered string only', () {
      final names = {for (final t in ['Millis', 'Count', 'Cents', 'Small', 'Ratio', 'Code', 'Label']) t: membersOf((parser.inputs['GL${t}Update'] ?? parser.inputs['GL${t}RequiredUpdate'])!).toList()};
      for (final t in ['Millis', 'Count', 'Cents', 'Small', 'Ratio']) {
        expect(names[t], containsAll(['inc', 'mul', 'min', 'max']), reason: t);
      }
      expect(names['Code'], containsAll(['min', 'max']));
      expect(names['Code'], isNot(contains('inc')));
      expect(names['Label'], isNot(contains('min')));
      expect(names['Label'], isNot(contains('inc')));
    });
  });

  test('no extension keeps its own list of number type names', () {
    final names = RegExp(r"'(Int|Long|Float|BigDecimal|DateTime|Date)'");
    for (final name in ['patch', 'filter', 'sort', 'native_write_types']) {
      final source = File('lib/src/parser_extensions/gl_grammar_${name}_extension.dart').readAsStringSync();
      expect(names.allMatches(source.replaceAll("_named('Int')", '')).map((m) => m.group(0)), isEmpty, reason: name);
    }
  });

  group('aggregation', () {
    const query = 'extend type Query @glData(entity: "Item") { totals: Totals! }';

    test('sum, avg and stdDev on a number scalar, with the scalar or the built-in of its kind as result', () {
      final built = parse('$results\n$query');
      expect(built.types['Totals'], isNotNull);
    });

    test('sum on an epoch scalar is still refused', () {
      expect(
          () => parse('type Bad { total: Long! @glAggregate(fn: SUM, field: "stamp") }\nextend type Query @glData(entity: "Item") { bad: Bad! }'),
          rejects('needs a number'));
    });

    test('sum of a number scalar into the wrong type is refused', () {
      expect(
          () => parse('type Bad { total: Float! @glAggregate(fn: SUM, field: "price") }\nextend type Query @glData(entity: "Item") { bad: Bad! }'),
          rejects('must be BigDecimal or Cents'));
    });
  });

  group('a native write', () {
    GLParser withUpdate(String update) =>
        parse('extend type Mutation @glData(entity: "Item") {\n${change(update)}\n}');

    Object? written(String update) {
      final p = withUpdate(update);
      return p.dataOperationOf(p.types['Mutation']!.getFieldByName('a')!)!.native!.statement['u'];
    }

    void refused(String update, String message) => expect(() => withUpdate(update), rejects(message));

    test('tags a number literal as the type of a scalar stored as a number', () {
      expect(written(r'{ "$set": { "stamp": 86400000, "secs": 5, "small": 6, "ratio": 2 } }'), {
        r'$set': {
          'stamp': {r'$numberLong': '86400000'},
          'secs': {r'$numberLong': '5'},
          'small': {r'$numberInt': '6'},
          'ratio': {r'$numberDouble': '2'},
        }
      });
    });

    test('tags a Count (jsonType Int, no db) as a long', () {
      expect(written(r'{ "$set": { "count": 3 } }'), {
        r'$set': {'count': {r'$numberLong': '3'}}
      });
    });

    test('tags the equalities of a pipeline update', () {
      expect(written(r'[ { "$set": { "stamp": 5 } } ]'), [
        {
          r'$set': {
            'stamp': {r'$numberLong': '5'}
          }
        }
      ]);
    });

    test('refuses a literal of another type', () {
      refused(r'{ "$set": { "stamp": "abc" } }', 'stamp');
      refused(r'{ "$set": { "stamp": true } }', 'whole number is expected');
      refused(r'{ "$set": { "stamp": 1.5 } }', 'whole number is expected');
      refused(r'{ "$set": { "stamp": {"$date": "2024-01-01T00:00:00Z"} } }', 'whole number is expected');
      refused(r'{ "$set": { "price": "abc" } }', 'a decimal is expected');
      refused(r'{ "$set": { "price": 12.5 } }', 'a decimal is expected');
      refused(r'{ "$set": { "big": 12.5 } }', 'a decimal is expected');
      refused(r'{ "$set": { "ref": "abc" } }', 'an object id is expected');
      refused(r'{ "$set": { "ref": 5 } }', 'an object id is expected');
      refused(r'{ "$set": { "label": 5 } }', 'a string is expected');
      refused(r'{ "$set": { "small": 3000000000 } }', 'does not fit 32 bits');
    });

    test('accepts the tagged forms', () {
      withUpdate(r'{ "$set": { "stamp": {"$numberLong": "5"}, "price": {"$numberDecimal": "1.5"}, "big": {"$numberDecimal": "2"} } }');
      withUpdate(r'{ "$set": { "ref": {"$oid": "65a0000000000000000000a1"}, "label": "x", "code": "A-1" } }');
    });

    test(r'allows $inc and $mul on every number scalar, not on an object id or a string', () {
      withUpdate(r'{ "$inc": { "stamp": 1000, "count": 1, "small": 1, "ratio": 1, "price": {"$numberDecimal": "1"} }, "$mul": { "secs": 2 } }');
      refused(r'{ "$inc": { "ref": 1 } }', 'not a number');
      refused(r'{ "$inc": { "label": 1 } }', 'not a number');
    });

    test('an Int argument written to a Millis field is bound as wide', () {
      final p = parse(
          'extend type Mutation @glData(entity: "Item") {\n'
          r'b(n: Int!): GLUpdateResult! @glData(native: """{ "update": "items", "updates": [ { "q": { "name": "x" }, "u": { "$set": { "stamp": {"$gl": "n"} } } } ] }""")'
          '\n}');
      final native = p.dataOperationOf(p.types['Mutation']!.getFieldByName('b')!)!.native!;
      expect(native.slotTags['n'], GLStoreTag.wide);
    });
  });
}
