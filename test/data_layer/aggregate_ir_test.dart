import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_aggregate_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_data_projection_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_filter_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_operation_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_sort_extension.dart';
import 'package:test/test.dart';

const model = r'''
enum OrderStatus { NEW PAID }
scalar Long
scalar BigDecimal
scalar Date
scalar DateTime
scalar Millis
scalar Seconds
type Address { city: String! zip: String }
type Order @glEntity(name: "orders") {
  id: ID! @glId
  customerId: String
  status: OrderStatus!
  total: Float!
  quantity: Int!
  count: Long!
  price: BigDecimal!
  note: String
  tags: [String!]!
  placed: Date!
  createdAt: DateTime!
  paidAt: DateTime
  stamp: Millis!
  seconds: Seconds!
  plain: Long
  address: Address!
  billing: Address
}
input OrderFilter @glFilter(entity: "Order") { customerId: String status: OrderStatus total: Float }
type Query { version: String }
type Mutation { logout: Boolean }
''';

const results = r'''
type CustomerRevenue {
  customerId: String  @glGroupBy(field: "customerId")
  orders: Long!       @glAggregate(fn: COUNT)
  total: Float!       @glAggregate(fn: SUM, field: "total")
  average: Float      @glAggregate(fn: AVG, field: "total")
  last: DateTime      @glAggregate(fn: MAX, field: "createdAt")
  cities: [String!]!  @glAggregate(fn: COLLECT_DISTINCT, field: "address.city")
}
input CustomerRevenueFilter @glFilter(entity: "CustomerRevenue") { orders: Long total: Float }
type Totals {
  orders: Long!   @glAggregate(fn: COUNT)
  total: Float!   @glAggregate(fn: SUM, field: "total")
  average: Float  @glAggregate(fn: AVG, field: "total")
  cities: [String!]! @glAggregate(fn: COLLECT, field: "address.city")
  customers: Long! @glAggregate(fn: COUNT_DISTINCT, field: "customerId")
}
''';

const operations = r'''
extend type Query @glData(entity: "Order") {
  revenueByCustomer(filter: OrderFilter, having: CustomerRevenueFilter): [CustomerRevenue!]!
  totals(filter: OrderFilter): Totals!
}
''';

const mappings = <String, Object?>{
  'BigDecimal': 'String',
  'Date': 'String',
  'DateTime': 'String',
  'Millis': {
    'type': 'int',
    'db': {'store': 'long', 'epoch': 'millis'}
  },
  'Seconds': {
    'type': 'int',
    'db': {'store': 'long', 'epoch': 'seconds'}
  },
};

GLParser parse(String source) {
  final config = GeneratorConfig.fromJson({
    'typeMappings': mappings,
    'mongodbConfig': {
      'java': {'packageName': 'com.example.db'}
    },
  });
  final parser = createGrammar(config);
  parser.parse(source, validate: false);
  parser.parse(buildExtraGql(parser, config)!);
  return parser;
}

String schema({String extraTypes = '', String extraOperations = '', String query = ''}) =>
    '$model\n$results\n$extraTypes\n$operations\nextend type Query @glData(entity: "Order") {\n$extraOperations\n}\n$query';

Matcher rejects(String message) =>
    throwsA(isA<ParseException>().having((e) => e.errorMessage, 'message', contains(message)));

Map<String, Object> slot(String path) => {r'$gl': path};

void main() {
  void rejected(String types, String message, {String operation = '', String query = ''}) =>
      expect(() => parse(schema(extraTypes: types, extraOperations: operation, query: query)), rejects(message));

  group('accepts', () {
    late GLParser parser;
    setUpAll(() => parser = parse(schema()));

    GLAggregateOperation aggregate(String name) =>
        parser.dataOperationOf(parser.types['Query']!.getFieldByName(name)!)!.aggregate!;

    test('a result with keys as one row per group, and one without as one row', () {
      final grouped = parser.dataOperationOf(parser.types['Query']!.getFieldByName('revenueByCustomer')!)!;
      expect(grouped.kind, GLOperationKind.aggregate);
      expect(grouped.aggregate!.grouped, isTrue);
      expect(grouped.filter!.token, contains('filter'));
      expect(grouped.having!.token, contains('having'));
      expect(aggregate('totals').grouped, isFalse);
    });

    test('keys and accumulators know the stored paths, through embedded objects too', () {
      final revenue = aggregate('revenueByCustomer');
      expect([for (final k in revenue.keys) '${k.resultField.name.token}:${k.storedPath}:${k.kind.name}'], ['customerId:customerId:plain']);
      expect([for (final a in revenue.accumulators) '${a.resultField.name.token}:${a.fn.name}:${a.storedPath}'],
          ['orders:count:null', 'total:sum:total', 'average:avg:total', 'last:max:createdAt', 'cities:collectDistinct:address.city']);
    });

    test('a result of one row knows what it is when nothing matches', () {
      expect(aggregate('totals').emptyRow, {'orders': 0, 'total': 0, 'average': null, 'cities': <Object?>[], 'customers': 0});
      expect(aggregate('revenueByCustomer').emptyRow, isEmpty);
    });

    test('options sort, skip and limit grouped results only', () {
      final options = parser.optionsTypes[parser.types['Query']!.getFieldByName('revenueByCustomer')!]!;
      expect([options.name, options.paging, options.timezone], ['GLRevenueByCustomerOptions', true, false]);
      expect(options.sortFields.token, 'GLCustomerRevenueSortField');
      expect(parser.optionsTypes[parser.types['Query']!.getFieldByName('totals')!], isNull);
    });

    test('the sort field of a result lists its fields but the collections', () {
      expect(parser.enums['GLCustomerRevenueSortField']!.values.map((v) => v.value.token),
          ['CUSTOMER_ID', 'ORDERS', 'TOTAL', 'AVERAGE', 'LAST']);
      expect([for (final v in parser.enums['GLCustomerRevenueSortField']!.values) parser.sortPathOf(v)],
          ['customerId', 'orders', 'total', 'average', 'last']);
    });

    test('a filter of the result takes the comparisons of its fields', () {
      final members = parser.inputs['CustomerRevenueFilter']!.fields.map((f) => f.name.token);
      expect(members, containsAll(['orders', 'ordersFilter', 'total', 'totalFilter', 'and', 'or', 'not']));
    });

    test('dates are cut in the time zone of the options', () {
      final parser = parse(schema(extraTypes: r'''
type Monthly { month: DateTime! @glGroupBy(field: "createdAt", trunc: MONTH) total: Float! @glAggregate(fn: SUM, field: "total") }
type ByYear { year: Int! @glGroupBy(field: "createdAt", part: YEAR) n: Long! @glAggregate(fn: COUNT) }
''', extraOperations: '''
  monthly: [Monthly!]!
  byYear: [ByYear!]!
'''));
      final options = parser.optionsTypes.values.map((o) => '${o.name}:${o.timezone}');
      expect(options, containsAll(['GLMonthlyOptions:true', 'GLByYearOptions:true']));
      expect(parser.optionsTypes.values.where((o) => o.name == 'GLRevenueByCustomerOptions').single.timezone, isFalse);
    });

    test('a Date has no time zone', () {
      final parser = parse(schema(
          extraTypes: 'type ByDay { day: Date! @glGroupBy(field: "placed", trunc: MONTH) n: Long! @glAggregate(fn: COUNT) }',
          extraOperations: 'byDay: [ByDay!]!'));
      expect(parser.optionsTypes.values.singleWhere((o) => o.name == 'GLByDayOptions').timezone, isFalse);
    });

    test('keys only are the distinct combinations of the keys', () {
      final parser = parse(schema(
          extraTypes: 'type Customers { customerId: String @glGroupBy(field: "customerId") }',
          extraOperations: 'customers: [Customers!]!'));
      expect(parser.dataOperationOf(parser.types['Query']!.getFieldByName('customers')!)!.aggregate!.accumulators, isEmpty);
    });

    test('the result type is a stored type of the data run only', () {
      expect(parser.storeTypes.map((t) => t.token), containsAll(['CustomerRevenue', 'Totals']));
    });
  });

  group('rejects', () {
    test('a field with none of the directives, or both', () {
      rejected('type R { a: String @glGroupBy(field: "customerId") b: Int } ', 'exactly one of @glGroupBy and @glAggregate',
          operation: 'r: [R!]!');
      rejected('type R { a: Long! @glGroupBy(field: "quantity") @glAggregate(fn: COUNT) } ',
          'exactly one of @glGroupBy and @glAggregate',
          operation: 'r: [R!]!');
    });

    test('a field that does not resolve, or is a list or a whole object', () {
      String key(String path) => 'type R { a: String @glGroupBy(field: "$path") }';
      rejected(key('nope'), 'does not resolve on Order', operation: 'r: [R!]!');
      rejected(key('customerId.x'), 'goes through customerId, which is not an embedded object', operation: 'r: [R!]!');
      rejected(key('tags'), 'is, or goes through, a list', operation: 'r: [R!]!');
      rejected(key('address'), 'is a whole object', operation: 'r: [R!]!');
    });

    test('a function that needs a field, without one', () {
      rejected('type R { n: Float! @glAggregate(fn: SUM) }', 'SUM needs a field', operation: 'r: R!');
    });

    test('trunc and part together', () {
      rejected('type R { a: DateTime! @glGroupBy(field: "createdAt", trunc: DAY, part: HOUR) }', 'trunc or part, not both',
          operation: 'r: [R!]!');
    });

    test('a date cut from what is not a known time', () {
      rejected('type R { a: String @glGroupBy(field: "customerId", trunc: DAY) }', 'is not a known time', operation: 'r: [R!]!');
      rejected('type R { a: Long! @glGroupBy(field: "count", part: HOUR) }', '"epoch"', operation: 'r: [R!]!');
      rejected('type R { a: Date! @glGroupBy(field: "placed", trunc: HOUR) }', 'has no HOUR', operation: 'r: [R!]!');
      rejected('type R { a: Int! @glGroupBy(field: "placed", part: HOUR) }', 'has no HOUR', operation: 'r: [R!]!');
    });

    test('a result field whose type does not fit', () {
      void field(String directive, String type, String message) =>
          rejected('type R { v: $type $directive }', message, operation: 'r: R!');

      field('@glAggregate(fn: SUM, field: "total")', 'Int!', 'must be Float');
      field('@glAggregate(fn: SUM, field: "quantity")', 'Long', 'must not be nullable');
      field('@glAggregate(fn: SUM, field: "customerId")', 'Float!', 'needs a number');
      field('@glAggregate(fn: AVG, field: "total")', 'Float!', 'AVG is null when no value is left');
      field('@glAggregate(fn: MAX, field: "createdAt")', 'DateTime!', 'MAX is null when no value is left');
      field('@glAggregate(fn: MAX, field: "tags")', 'String', 'is, or goes through, a list');
      field('@glAggregate(fn: STD_DEV_POP, field: "total")', 'Int', 'must be Float');
      field('@glAggregate(fn: COUNT)', 'String!', 'must be Long or Int');
      field('@glAggregate(fn: COUNT_DISTINCT, field: "customerId")', 'Long', 'must not be nullable');
      field('@glAggregate(fn: COLLECT, field: "customerId")', 'String', 'returns [String!]!');
      field('@glAggregate(fn: COLLECT, field: "customerId")', '[Int!]!', 'returns [String!]!');
      rejected('type R { v: Int @glGroupBy(field: "customerId") }', 'must be String', operation: 'r: [R!]!');
      rejected('type R { v: String! @glGroupBy(field: "customerId") }', 'must be nullable', operation: 'r: [R!]!');
      rejected('type R { v: String @glGroupBy(field: "createdAt", part: MONTH) }', 'must be Int', operation: 'r: [R!]!');
    });

    test('a return type that does not fit', () {
      rejected('type R { a: String @glGroupBy(field: "customerId") }', 'returns [R!]!', operation: 'r: R!');
      rejected('type R { a: String @glGroupBy(field: "customerId") }', 'returns [R!]!', operation: 'r: [R!]');
      rejected('type R { n: Long! @glAggregate(fn: COUNT) }', 'returns R!', operation: 'r: [R!]!');
      rejected('type R { n: Long! @glAggregate(fn: COUNT) }', 'returns R!', operation: 'r: R');
    });

    test('arguments that are not one filter of the entity and one of the result', () {
      const keyed = 'type R { a: String @glGroupBy(field: "customerId") n: Long! @glAggregate(fn: COUNT) }\n'
          'input RFilter @glFilter(entity: "R") { n: Long }\ninput AnyInput { a: String }\n';
      rejected(keyed, 'takes only @glFilter inputs', operation: 'r(any: AnyInput): [R!]!');
      rejected(keyed, 'takes only @glFilter inputs', operation: 'r(first: Int): [R!]!');
      rejected(keyed, 'only one filter of Order is allowed', operation: 'r(a: OrderFilter, b: OrderFilter): [R!]!');
      rejected(keyed, 'only one filter of R is allowed', operation: 'r(a: RFilter, b: RFilter): [R!]!');
      rejected(keyed, "'CustomerRevenueFilter' filters 'CustomerRevenue', not Order or R",
          operation: 'r(a: CustomerRevenueFilter): [R!]!');
      rejected('type R { n: Long! @glAggregate(fn: COUNT) }\ninput RFilter @glFilter(entity: "R") { n: Long }',
          'would make the row optional',
          operation: 'r(having: RFilter): R!');
    });

    test('an aggregation that is not a query, or sits where it does not belong', () {
      const result = 'type R { n: Long! @glAggregate(fn: COUNT) }\n';
      expect(() => parse('${schema(extraTypes: result)}\nextend type Mutation @glData(entity: "Order") { r: R! }'),
          rejects('an aggregation reads: declare it on Query'));
      rejected('$result type Holder @glEntity { id: ID! @glId r: R }', 'is an aggregate result, which no type can hold');
      rejected('type R { id: ID! @glId @glAggregate(fn: COUNT) }', '@glId is not allowed on an aggregate result type',
          operation: 'r: R!');
      rejected('type R { n: Long! @glAggregate(fn: COUNT) @glField(name: "x") }', '@glField is not allowed',
          operation: 'r: R!');
    });

    test('a query that selects part of an aggregate result', () {
      rejected('', 'CustomerRevenue is returned whole: select all of its fields',
          query: 'query q { revenueByCustomer { orders } }');
    });

    test('a declared type named like a generated one', () {
      rejected('type GLROptions { x: Int }\ntype R { a: String @glGroupBy(field: "customerId") }',
          "'GLROptions' is the name of a generated type",
          operation: 'r: [R!]!');
    });

    test('an epoch that does not belong', () {
      ArgumentError? error(Object? db) {
        try {
          GeneratorConfig.fromJson({
            'typeMappings': {
              'Millis': {'type': 'int', 'db': db}
            },
            'mongodbConfig': {
              'java': {'packageName': 'com.example.db'}
            },
          });
        } on ArgumentError catch (e) {
          return e;
        }
        return null;
      }

      expect(error({'store': 'string', 'epoch': 'millis'})!.message, contains('only applies to "store": "long"'));
      expect(error({'store': 'long', 'epoch': 'days'})!.message, contains('must be one of millis, seconds'));
      expect(error({'store': 'long', 'epoch': 'millis'}), isNull);
    });
  });

  group('the command of', () {
    late GLParser parser;
    setUpAll(() => parser = parse('${schema(extraTypes: r'''
type Every {
  a: Long!       @glAggregate(fn: COUNT, field: "note")
  b: Long!       @glAggregate(fn: COUNT_DISTINCT, field: "customerId")
  c: BigDecimal! @glAggregate(fn: SUM, field: "price")
  d: Float       @glAggregate(fn: STD_DEV_POP, field: "total")
  e: Float       @glAggregate(fn: STD_DEV_SAMP, field: "total")
  f: Int         @glAggregate(fn: MIN, field: "quantity")
  g: [String!]!  @glAggregate(fn: COLLECT, field: "customerId")
}
type Cut {
  k0: DateTime! @glGroupBy(field: "createdAt", trunc: WEEK)
  k1: Date!     @glGroupBy(field: "placed", trunc: YEAR)
  k2: Millis!   @glGroupBy(field: "stamp", trunc: DAY)
  k3: Seconds!  @glGroupBy(field: "seconds", trunc: HOUR)
  k4: Int!      @glGroupBy(field: "createdAt", part: QUARTER)
  k5: Int!      @glGroupBy(field: "stamp", part: ISO_WEEK)
  k6: Int!      @glGroupBy(field: "placed", part: DAY_OF_WEEK)
  k7: Int       @glGroupBy(field: "paidAt", part: YEAR)
  k8: Int!      @glGroupBy(field: "seconds", part: HOUR)
}
type Pair {
  customerId: String @glGroupBy(field: "customerId")
  city: String!      @glGroupBy(field: "address.city")
  zip: String        @glGroupBy(field: "billing.zip")
}
''', extraOperations: '''
  every: Every!
  cut: [Cut!]!
  pair: [Pair!]!
''', query: r'''
query revenueByCustomer($filter: OrderFilter, $having: CustomerRevenueFilter) {
  revenueByCustomer(filter: $filter, having: $having) { customerId orders total average last cities }
}
query totals { totals { orders total average cities customers } }
query every { every { a b c d e f g } }
query cut { cut { k0 k1 k2 k3 k4 k5 k6 k7 k8 } }
query pair { pair { customerId city zip } }
''')}'));

    Map<String, Object> command(String name) =>
        parser.commandOf(parser.dataProjectionsOf(parser.queries.values.firstWhere((q) => q.tokenInfo.token == name)).single);

    List<Object> pipeline(String name) => (command(name)['pipeline'] as List).cast<Object>();

    Map<String, Object> stage(String name, String operator) =>
        (pipeline(name).cast<Map<String, Object>>().firstWhere((s) => s.containsKey(operator))[operator]) as Map<String, Object>;

    test('a grouped result is filtered, grouped, renamed, filtered again, sorted and paged', () {
      expect(command('revenueByCustomer'), {
        'aggregate': 'orders',
        'pipeline': [
          {r'$match': slot('filter')},
          {
            r'$group': {
              '_id': {'k0': r'$customerId'},
              'a0': {r'$sum': 1},
              'a1': {r'$sum': r'$total'},
              'a2': {r'$avg': r'$total'},
              'a3': {r'$max': r'$createdAt'},
              'a4': {r'$addToSet': r'$address.city'},
            }
          },
          {
            r'$project': {
              '_id': 0,
              'customerId': r'$_id.k0',
              'orders': r'$a0',
              'total': r'$a1',
              'average': r'$a2',
              'last': r'$a3',
              'cities': {
                r'$filter': {
                  'input': r'$a4',
                  'as': 'value',
                  'cond': {
                    r'$not': [
                      {
                        r'$in': [
                          {r'$type': r'$$value'},
                          ['missing', 'null']
                        ]
                      }
                    ]
                  }
                }
              },
            }
          },
          {r'$match': slot('having')},
          {r'$sort': slot('sortDocument')},
          {r'$skip': slot('options.skip')},
          {r'$limit': slot('options.limit')},
        ],
      });
    });

    test('a filter that is not passed has no stage', () {
      final stages = pipeline('totals').cast<Map<String, Object>>().map((s) => s.keys.single);
      expect(stages, [r'$group', r'$project']);
    });

    test('a result of one row is one group, by a constant that is not null', () {
      expect(stage('totals', r'$group')['_id'], 0);
      expect(stage('totals', r'$project')['_id'], 0);
    });

    test('every function', () {
      final group = stage('every', r'$group');
      expect(group['a0'], {
        r'$sum': {
          r'$cond': [
            {
              r'$in': [
                {r'$type': r'$note'},
                ['missing', 'null']
              ]
            },
            0,
            1
          ]
        }
      });
      expect(group['a1'], {r'$addToSet': r'$customerId'});
      expect(group['a2'], {r'$sum': r'$price'});
      expect(group['a3'], {r'$stdDevPop': r'$total'});
      expect(group['a4'], {r'$stdDevSamp': r'$total'});
      expect(group['a5'], {r'$min': r'$quantity'});
      expect(group['a6'], {r'$push': r'$customerId'});
      final project = stage('every', r'$project');
      expect(project['a'], r'$a0');
      expect((project['b'] as Map)[r'$size'], isA<Map>().having((m) => m[r'$filter'], 'filter', isNotNull));
      expect((project['g'] as Map)[r'$filter'], isA<Map>().having((m) => m['input'], 'input', r'$a6'));
    });

    test('every way to cut a date, each in the stored form of its field', () {
      final keys = (stage('cut', r'$group')['_id'] as Map<String, Object>);
      final zone = slot('options.timezone');
      expect(keys['k0'], {
        r'$dateTrunc': {'date': r'$createdAt', 'unit': 'week', 'startOfWeek': 'monday', 'timezone': zone}
      });
      expect(keys['k1'], {
        r'$dateToString': {
          'date': {
            r'$dateTrunc': {
              'date': {
                r'$dateFromString': {'dateString': r'$placed', 'format': '%Y-%m-%d'}
              },
              'unit': 'year'
            }
          },
          'format': '%Y-%m-%d'
        }
      });
      expect(keys['k2'], {
        r'$toLong': {
          r'$dateTrunc': {
            'date': {r'$toDate': r'$stamp'},
            'unit': 'day',
            'timezone': zone
          }
        }
      });
      expect(keys['k3'], {
        r'$toLong': {
          r'$divide': [
            {
              r'$toLong': {
                r'$dateTrunc': {
                  'date': {
                    r'$toDate': {
                      r'$multiply': [r'$seconds', 1000]
                    }
                  },
                  'unit': 'hour',
                  'timezone': zone
                }
              }
            },
            1000
          ]
        }
      });
      expect(keys['k4'], {
        r'$toInt': {
          r'$ceil': {
            r'$divide': [
              {
                r'$month': {'date': r'$createdAt', 'timezone': zone}
              },
              3
            ]
          }
        }
      });
      expect(keys['k5'], {
        r'$isoWeek': {
          'date': {r'$toDate': r'$stamp'},
          'timezone': zone
        }
      });
      expect(keys['k6'], {
        r'$isoDayOfWeek': {
          'date': {
            r'$dateFromString': {'dateString': r'$placed', 'format': '%Y-%m-%d'}
          }
        }
      });
      expect(keys['k7'], {
        r'$year': {'date': r'$paidAt', 'timezone': zone}
      });
      expect((keys['k8'] as Map).keys.single, r'$hour');
    });

    test('several keys group by their combination, through embedded objects', () {
      expect(stage('pair', r'$group')['_id'], {'k0': r'$customerId', 'k1': r'$address.city', 'k2': r'$billing.zip'});
    });
  });
}
