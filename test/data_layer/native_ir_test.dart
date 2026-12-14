import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_native_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_operation_extension.dart';
import 'package:test/test.dart';

const model = '''
enum Status { NEW PAID }
type Order @glEntity(name: "orders") {
  id: ID! @glId
  customerId: String!
  status: Status!
  total: Float! @glField(name: "amount")
  address: Address
  owner: User @glResolved(by: ["customerId"], infer: false)
}
type User @glEntity(name: "users") { id: ID! @glId }
type Address { city: String! zip: String }
type Summary { id: ID! @glId total: Float! @glField(name: "amount") }
type Revenue { customerId: String! @glField(name: "_id") total: Float! }
input OrderFilter @glFilter(entity: "Order") { customerId: String }
type Mutation { logout: Boolean }
''';

const returned = r'''
extend type Query @glData(entity: "Order") {
  summaries: [Summary!]! @glData(native: """{ "find": "orders", "projection": { "amount": 1 } }""")
  revenue: [Revenue!]! @glData(native: """{ "aggregate": "orders", "pipeline": [] }""")
}
''';

GLParser parse(String operations) {
  final config = GeneratorConfig.fromJson({
    'mongodbConfig': {
      'java': {'packageName': 'com.example.db'}
    },
  });
  final parser = createGrammar(config);
  parser.parse('$model\ntype Query { version: String }\n$returned\nextend type Query @glData(entity: "Order") {\n$operations\n}');
  return parser;
}

Matcher rejects(String message) =>
    throwsA(isA<ParseException>().having((e) => e.errorMessage, 'message', contains(message)));

void main() {
  void rejected(String declaration, String message) => expect(() => parse(declaration), rejects(message));

  GLNativeOperation operation(GLParser parser, String name) =>
      parser.dataOperationOf(parser.types['Query']!.getFieldByName(name)!)!.native!;

  group('accepts', () {
    test('every command, with its slots', () {
      final parser = parse(r'''
  a(customer: String!): [Order!]! @glData(native: """{ "find": "orders", "filter": { "customerId": {"$gl": "customer"} }, "limit": 5 }""")
  b(since: String!): [Revenue!]! @glData(native: """{ "aggregate": "orders", "pipeline": [ { "$match": { "customerId": {"$gl": "since"} } } ] }""")
  c: [Status!]! @glData(native: """{ "distinct": "orders", "key": "status" }""")
  d(customer: String): Int! @glData(native: """{ "count": "orders", "query": { "customerId": {"$gl": "customer"} } }""")
''');
      expect(operation(parser, 'a').command, GLNativeCommand.find);
      expect(operation(parser, 'a').template['filter'], {'customerId': {r'$gl': 'customer'}});
      expect(operation(parser, 'b').command, GLNativeCommand.aggregate);
      expect(operation(parser, 'c').command, GLNativeCommand.distinct);
      expect(operation(parser, 'd').command, GLNativeCommand.count);
      expect(parser.dataOperationOf(parser.types['Query']!.getFieldByName('a')!)!.kind, GLOperationKind.native);
    });

    test('a distinct names its values by the operation, a find has no values', () {
      final parser = parse(r'''
  a: [Order!]! @glData(native: """{ "find": "orders" }""")
  c: [Status!]! @glData(native: """{ "distinct": "orders", "key": "status" }""")
''');
      String? valuesPath(String name) => parser.dataOperationOf(parser.types['Query']!.getFieldByName(name)!)!.valuesPath;
      expect(valuesPath('c'), 'c');
      expect(valuesPath('a'), isNull);
    });

    test('a slot in an expression place is marked, one in a value place is not', () {
      final parser = parse(r'''
  a(customer: String!): [Order!]! @glData(native: """{ "find": "orders", "filter": { "customerId": {"$gl": "customer"} } }""")
  b(since: String!, note: String!, first: Int!): [Revenue!]! @glData(native: """{ "aggregate": "orders", "pipeline": [
      { "$match": { "customerId": {"$gl": "since"} } },
      { "$set": { "note": {"$gl": "note"} } },
      { "$limit": {"$gl": "first"} } ] }""")
  c(note: String!): [Order!]! @glData(native: """{ "find": "orders", "filter": { "$expr": { "$eq": ["$status", {"$gl": "note"}] } } }""")
''');
      expect(operation(parser, 'a').expressionSlots, isEmpty);
      expect(operation(parser, 'b').expressionSlots, {'note'});
      expect(operation(parser, 'c').expressionSlots, {'note'});
      final stages = operation(parser, 'b').template['pipeline'] as List;
      expect(stages[1], {r'$set': {'note': {r'$gl': 'note', r'$glLiteral': true}}});
      expect(stages[0], {r'$match': {'customerId': {r'$gl': 'since'}}});
      expect(stages[2], {r'$limit': {r'$gl': 'first'}});
    });

    test('an object type that is not an entity is a stored type, and can hold the id', () {
      final parser = parse(r'''
  a: [Summary!]! @glData(native: """{ "find": "orders", "projection": { "amount": 1 } }""")
''');
      expect(parser.storeTypes.map((t) => t.token), containsAll(['Order', 'Summary']));
    });

    test('a field can name its own entity', () {
      final parser = parse(r'''
  a: [User!]! @glData(entity: "User", native: """{ "find": "users" }""")
''');
      expect(parser.dataOperationOf(parser.types['Query']!.getFieldByName('a')!)!.entity.token, 'User');
    });
  });

  group('expression places', () {
    List<Object?> stagesOf(GLParser parser, String name) => operation(parser, name).template['pipeline'] as List;
    const lit = {r'$gl': 's', r'$glLiteral': true};
    const slot = {r'$gl': 's'};

    test('every stage that reads an expression wraps its slot', () {
      final parser = parse(r'''
  a(s: String!): [Revenue!]! @glData(native: """{ "aggregate": "orders", "pipeline": [
      { "$set": { "x": {"$gl": "s"} } }, { "$sortByCount": {"$gl": "s"} } ] }""")
''');
      expect(stagesOf(parser, 'a'), [
        {r'$set': {'x': lit}},
        {r'$sortByCount': lit},
      ]);
    });

    test('bucket stages wrap groupBy and output, not boundaries, default, buckets or granularity', () {
      final parser = parse(r'''
  a(s: String!, b: [Float!]!, d: String!): [Revenue!]! @glData(native: """{ "aggregate": "orders", "pipeline": [
      { "$bucket": { "groupBy": {"$gl": "s"}, "boundaries": {"$gl": "b"}, "default": {"$gl": "d"}, "output": { "n": { "$first": {"$gl": "s"} } } } },
      { "$bucketAuto": { "groupBy": {"$gl": "s"}, "buckets": 3, "granularity": {"$gl": "d"} } } ] }""")
''');
      final stages = stagesOf(parser, 'a');
      expect((stages[0] as Map)[r'$bucket'], {
        'groupBy': lit,
        'boundaries': {r'$gl': 'b'},
        'default': {r'$gl': 'd'},
        'output': {'n': {r'$first': lit}},
      });
      expect((stages[1] as Map)[r'$bucketAuto'],
          {'groupBy': lit, 'buckets': 3, 'granularity': {r'$gl': 'd'}});
    });

    test('a facet, a lookup and a union walk their sub-pipelines', () {
      final parser = parse(r'''
  a(s: String!): [Revenue!]! @glData(native: """{ "aggregate": "orders", "pipeline": [
      { "$facet": { "x": [ { "$match": { "status": {"$gl": "s"} } }, { "$project": { "y": {"$gl": "s"} } } ] } },
      { "$lookup": { "from": "users", "let": { "v": {"$gl": "s"} }, "as": "o", "pipeline": [ { "$project": { "z": {"$gl": "s"} } } ] } },
      { "$unionWith": { "coll": "orders", "pipeline": [ { "$project": { "w": {"$gl": "s"} } } ] } } ] }""")
''');
      final stages = stagesOf(parser, 'a');
      expect((stages[0] as Map)[r'$facet'], {
        'x': [
          {r'$match': {'status': slot}},
          {r'$project': {'y': lit}},
        ]
      });
      expect((stages[1] as Map)[r'$lookup'], {
        'from': 'users',
        'let': {'v': lit},
        'as': 'o',
        'pipeline': [
          {r'$project': {'z': lit}}
        ]
      });
      expect((stages[2] as Map)[r'$unionWith'], {
        'coll': 'orders',
        'pipeline': [
          {r'$project': {'w': lit}}
        ]
      });
    });

    test('window fields, graph lookup and fill wrap their expressions only', () {
      final parser = parse(r'''
  a(s: String!, lo: Int!): [Revenue!]! @glData(native: """{ "aggregate": "orders", "pipeline": [
      { "$setWindowFields": { "partitionBy": {"$gl": "s"}, "sortBy": { "_id": 1 },
          "output": { "n": { "$sum": {"$gl": "s"}, "window": { "documents": [ {"$gl": "lo"}, 0 ] } } } } },
      { "$graphLookup": { "from": "orders", "startWith": {"$gl": "s"}, "connectFromField": "a", "connectToField": "b", "as": "g" } },
      { "$fill": { "sortBy": { "_id": 1 }, "output": { "x": { "value": {"$gl": "s"} } } } } ] }""")
''');
      final stages = stagesOf(parser, 'a');
      expect((stages[0] as Map)[r'$setWindowFields'], {
        'partitionBy': lit,
        'sortBy': {'_id': 1},
        'output': {
          'n': {
            r'$sum': lit,
            'window': {
              'documents': [
                {r'$gl': 'lo'},
                0
              ]
            }
          }
        },
      });
      expect(((stages[1] as Map)[r'$graphLookup'] as Map)['startWith'], lit);
      expect((stages[2] as Map)[r'$fill'], {
        'sortBy': {'_id': 1},
        'output': {'x': {'value': lit}}
      });
    });

    test('a match is a value place, except under an expr', () {
      final parser = parse(r'''
  a(s: String!): [Revenue!]! @glData(native: """{ "aggregate": "orders", "pipeline": [
      { "$match": { "status": {"$gl": "s"}, "$expr": { "$eq": ["$status", {"$gl": "s"}] } } },
      { "$sort": { "_id": {"$gl": "s"} } } ] }""")
''');
      final stages = stagesOf(parser, 'a');
      expect((stages[0] as Map)[r'$match'], {
        'status': slot,
        r'$expr': {
          r'$eq': [r'$status', lit]
        }
      });
      expect(stages[1], {r'$sort': {'_id': slot}});
    });

    test('a slot in a stage that is not known is refused', () {
      rejected(r'''a(s: String!): [Revenue!]! @glData(native: """{ "aggregate": "orders", "pipeline": [
          { "$geoNear": { "near": {"$gl": "s"}, "distanceField": "d" } } ] }""")''',
          r'an argument in $geoNear is not supported, write the value in the command');
    });

  });

  group('code places', () {
    String pipe(String stage) => '{ "aggregate": "orders", "pipeline": [ $stage ] }';

    test('an argument is refused where MongoDB runs code', () {
      const refusal = 'an argument cannot be code';
      rejected(r'a(code: String!): [Order!]! @glData(native: """{ "find": "orders", "filter": { "$where": {"$gl": "code"} } }""")', refusal);
      rejected('a(code: String!): [Revenue!]! @glData(native: """${pipe(r'{ "$match": { "$where": {"$gl": "code"} } }')}""")', refusal);
      rejected(
          'a(code: String!): [Revenue!]! @glData(native: """${pipe(r'{ "$match": { "$expr": { "$function": { "body": {"$gl": "code"}, "args": [], "lang": "js" } } } }')}""")',
          r'$function.body');
      rejected(
          'a(code: String!): [Revenue!]! @glData(native: """${pipe(r'{ "$group": { "_id": null, "x": { "$accumulator": { "init": "function() { return 0 }", "accumulate": {"$gl": "code"}, "accumulateArgs": [], "merge": "function(a, b) { return a }", "lang": "js" } } } }')}""")',
          r'$accumulator.accumulate');
    });

    test('the arguments of a function and code written in the command stay allowed', () {
      parse(
          'a(n: Int!): [Revenue!]! @glData(native: """${pipe(r'{ "$match": { "$expr": { "$function": { "body": "function(x) { return x }", "args": [{"$gl": "n"}], "lang": "js" } } } }')}""")');
      parse(r'a: [Order!]! @glData(native: """{ "find": "orders", "filter": { "$where": "this.a == this.b" } }""")');
    });
  });

  group('name places', () {
    const refusal = 'an argument cannot name a field or a collection';

    String pipe(String stage) => '{ "aggregate": "orders", "pipeline": [ $stage ] }';

    void refused(String stage, String place) =>
        rejected('a(s: String!): [Revenue!]! @glData(native: """${pipe(stage)}""")', '$refusal ($place)');

    test('a field or a collection in a command is refused', () {
      rejected(r'a(s: String!): [String!]! @glData(native: """{ "distinct": "orders", "key": {"$gl": "s"} }""")', '$refusal (distinct.key)');
      refused(r'{ "$lookup": { "from": {"$gl": "s"}, "localField": "a", "foreignField": "b", "as": "c" } }', r'$lookup.from');
      refused(r'{ "$lookup": { "from": "users", "localField": {"$gl": "s"}, "foreignField": "b", "as": "c" } }', r'$lookup.localField');
      refused(r'{ "$lookup": { "from": "users", "localField": "a", "foreignField": {"$gl": "s"}, "as": "c" } }', r'$lookup.foreignField');
      refused(r'{ "$lookup": { "from": "users", "localField": "a", "foreignField": "b", "as": {"$gl": "s"} } }', r'$lookup.as');
      refused(r'{ "$graphLookup": { "from": {"$gl": "s"}, "startWith": "$a", "connectFromField": "a", "connectToField": "b", "as": "c" } }', r'$graphLookup.from');
      refused(r'{ "$graphLookup": { "from": "orders", "startWith": "$a", "connectFromField": {"$gl": "s"}, "connectToField": "b", "as": "c" } }', r'$graphLookup.connectFromField');
      refused(r'{ "$graphLookup": { "from": "orders", "startWith": "$a", "connectFromField": "a", "connectToField": {"$gl": "s"}, "as": "c" } }', r'$graphLookup.connectToField');
      refused(r'{ "$graphLookup": { "from": "orders", "startWith": "$a", "connectFromField": "a", "connectToField": "b", "as": {"$gl": "s"} } }', r'$graphLookup.as');
      refused(r'{ "$graphLookup": { "from": "orders", "startWith": "$a", "connectFromField": "a", "connectToField": "b", "as": "c", "depthField": {"$gl": "s"} } }', r'$graphLookup.depthField');
      refused(r'{ "$unionWith": { "coll": {"$gl": "s"} } }', r'$unionWith.coll');
      refused(r'{ "$unionWith": {"$gl": "s"} }', r'$unionWith');
      refused(r'{ "$unwind": {"$gl": "s"} }', r'$unwind');
      refused(r'{ "$unwind": { "path": {"$gl": "s"} } }', r'$unwind');
      refused(r'{ "$unwind": { "path": "$a", "includeArrayIndex": {"$gl": "s"} } }', r'$unwind');
      refused(r'{ "$count": {"$gl": "s"} }', r'$count');
      refused(r'{ "$unset": {"$gl": "s"} }', r'$unset');
      refused(r'{ "$unset": [ {"$gl": "s"} ] }', r'$unset');
    });

    test('a sort direction, a limit and the let of a lookup stay arguments', () {
      parse(r'''
  a(d: Int!, n: Int!, s: String!): [Revenue!]! @glData(native: """{ "aggregate": "orders", "pipeline": [
      { "$sort": { "_id": {"$gl": "d"} } }, { "$limit": {"$gl": "n"} },
      { "$lookup": { "from": "users", "let": { "v": {"$gl": "s"} }, "pipeline": [], "as": "u" } } ] }""")
''');
    });
  });

  group('null in expression lists', () {
    const concat = r'''{ "aggregate": "orders", "pipeline": [ { "$project": { "label": { "$concat": ["$customerId", {"$gl": "sep"}, "$status"] } } } ] }''';

    String refusal(String argument) =>
        'sep is nullable and sits inside a list of an expression, where null would remove it and move the values after it';

    test('a nullable slot directly in the list is refused, a non-null one accepted', () {
      rejected('a(sep: String): [Revenue!]! @glData(native: """$concat""")', refusal('sep'));
      rejected('a(sep: String): [Revenue!]! @glData(native: """$concat""")', 'declare it non-null (String!)');
      parse('a(sep: String!): [Revenue!]! @glData(native: """$concat""")');
    });

    test('a nullable slot nested in an element is refused', () {
      rejected(r'''a(sep: String): [Revenue!]! @glData(native: """{ "aggregate": "orders", "pipeline": [
          { "$project": { "label": { "$concat": ["$customerId", { "$toUpper": {"$gl": "sep"} }] } } } ] }""")''',
          refusal('sep'));
      parse(r'''a(sep: String!): [Revenue!]! @glData(native: """{ "aggregate": "orders", "pipeline": [
          { "$project": { "label": { "$concat": ["$customerId", { "$toUpper": {"$gl": "sep"} }] } } } ] }""")''');
    });

    test('a sub-pipeline is checked', () {
      rejected(r'''a(sep: String): [Revenue!]! @glData(native: """{ "aggregate": "orders", "pipeline": [
          { "$lookup": { "from": "users", "as": "o", "pipeline": [ { "$project": { "x": { "$concat": ["a", {"$gl": "sep"}] } } } ] } } ] }""")''',
          refusal('sep'));
    });

    test('a slot that is a whole value, in a filter list or a whole list stays nullable', () {
      parse(r'''
  a(x: String): [Revenue!]! @glData(native: """{ "aggregate": "orders", "pipeline": [ { "$set": { "note": {"$gl": "x"} } } ] }""")
  b(a: String, c: String): [Order!]! @glData(native: """{ "find": "orders", "filter": { "customerId": { "$in": [ {"$gl": "a"}, {"$gl": "c"} ] } } }""")
  c(statuses: [String!]): [Order!]! @glData(native: """{ "find": "orders", "filter": { "customerId": { "$in": {"$gl": "statuses"} } } }""")
''');
    });

    test('the message names the operation', () {
      rejected('labels(sep: String): [Revenue!]! @glData(native: """$concat""")', 'labels');
    });
  });

  group('rejects', () {
    test('both forms', () {
      rejected('a: [Order!]! @glData(native: """{ "find": "orders" }""", nativeFile: "x.json")', 'not both');
    });

    test('native on a root block', () {
      final config = GeneratorConfig.fromJson({
        'mongodbConfig': {
          'java': {'packageName': 'com.example.db'}
        },
      });
      final parser = createGrammar(config);
      expect(
          () => parser.parse('$model type Query { a: Int } $returned extend type Query @glData(entity: "Order", native: """{ "find": "orders" }""") { b: Int }'),
          rejects('go on a field, not on a root type'));
    });

    test('text that is not a JSON object', () {
      rejected('a: [Order!]! @glData(native: """{ "find": """)', 'not valid JSON');
      rejected('a: [Order!]! @glData(native: """[1]""")', 'must be a JSON object');
    });

    test('an unknown command and a key it does not map', () {
      rejected('a: [Order!]! @glData(native: """{ "insert": "orders" }""")', 'use find, aggregate, distinct, count');
      rejected('a: [Order!]! @glData(native: """{ "find": "orders", "hint": "x" }""")',
          "'hint' is not supported in a find yet");
    });

    test('a collection that is not the entity\'s', () {
      rejected('a: [Order!]! @glData(native: """{ "find": "other" }""")', "the command reads 'other'");
    });

    test('a write', () {
      rejected(
          r'a: [Order!]! @glData(native: """{ "aggregate": "orders", "pipeline": [ { "$out": "x" } ] }""")', "'\$out' writes");
    });

    test('a slot without an argument, and an argument without a slot', () {
      rejected(r'a: [Order!]! @glData(native: """{ "find": "orders", "filter": {"x": {"$gl": "y"}} }""")',
          "the slot 'y' is not an argument");
      rejected('a(y: String): [Order!]! @glData(native: """{ "find": "orders" }""")',
          "the argument 'y' is not used by any slot");
    });

    test('an input argument', () {
      rejected(r'a(f: OrderFilter): [Order!]! @glData(native: """{ "find": "orders", "filter": {"$gl": "f"} }""")',
          'a native argument is a scalar, an enum or a list of them');
    });

    test('a result that does not fit the command', () {
      rejected('a: Int! @glData(native: """{ "find": "orders" }""")', 'find returns an object type');
      rejected('a: Order @glData(native: """{ "distinct": "orders", "key": "x" }""")', 'distinct returns a list of scalars');
      rejected('a: [Order!]! @glData(native: """{ "count": "orders" }""")', 'count returns Int or Long');
    });

    test('an Extended JSON tag it cannot write', () {
      rejected(r'a: [Order!]! @glData(native: """{ "find": "orders", "filter": { "x": {"$binary": "1"} } }""")',
          "'\$binary' is not supported");
    });

    test('a \$glLong takes a 64-bit whole number written as a string', () {
      parse(r'a: [Order!]! @glData(native: """{ "find": "orders", "filter": { "x": {"$glLong": "9223372036854775807"} } }""")');
      for (final bad in ['"x"', '"1.5"', '"9223372036854775808"', '5']) {
        rejected('a: [Order!]! @glData(native: """{ "find": "orders", "filter": { "x": {"\$glLong": $bad} } }""")',
            '\$glLong takes a whole number');
      }
    });

    test("MongoDB's tag names are refused and the GraphLink one is named", () {
      const renamed = {
        r'$oid': r'$glOid',
        r'$date': r'$glDate',
        r'$numberDecimal': r'$glDecimal',
        r'$numberLong': r'$glLong',
        r'$numberInt': r'$glInt',
        r'$numberDouble': r'$glDouble',
      };
      for (final entry in renamed.entries) {
        expect(
            () => parse('a: [Order!]! @glData(native: """{ "find": "orders", "filter": { "x": {"${entry.key}": "1"} } }""")'),
            rejects("'${entry.key}' is MongoDB's name for a value GraphLink writes as '${entry.value}'"));
      }
    });

    test('the content of every tag is checked', () {
      String filter(String tag, String value) =>
          'a: [Order!]! @glData(native: """{ "find": "orders", "filter": { "x": {"\$$tag": $value} } }""")';
      const good = {
        'glOid': ['"65f100000000000000000001"'],
        'glDate': ['"2026-01-01T10:00:00Z"', '"2026-01-01T10:00:00.123+02:00"', '{"\$glLong": "1767261600000"}'],
        'glDecimal': ['"1.50"', '"-2e3"'],
        'glInt': ['"-2147483648"', '"2147483647"'],
        'glDouble': ['"2"', '"-2.5e10"'],
      };
      const bad = {
        'glOid': ['"xyz"', '"65f10000000000000000000"', '5'],
        'glDate': [
          '"yesterday"', '"2026-01-01"', '"2026-01-01T10:00:00"', '5', '{"\$glLong": "x"}',
          '"2026-02-30T00:00:00Z"', '"2026-01-01t10:00:00Z"', '"2026-01-01T10:00:00z"', '"2026-01-01T10:00:00.1234Z"',
          '{"\$glLong": "253402300800000"}', '{"\$glLong": "-62135596800001"}', '"0000-01-01T00:00:00Z"',
          '"0001-01-01T00:00:00+01:00"', '"9999-12-31T23:59:59.999-01:00"',
        ],
        'glDecimal': ['"abc"', '5', '""', '"1.0000000000000000000000000000000000001"', '"12345678901234567890123456789012345"', '"1e7000"', '"1e-7000"'],
        'glInt': ['"2147483648"', '"1.5"', '5'],
        'glDouble': ['"abc"', '"Infinity"', '"NaN"', '5'],
      };
      for (final entry in good.entries) {
        for (final value in entry.value) {
          parse(filter(entry.key, value));
        }
      }
      for (final entry in bad.entries) {
        for (final value in entry.value) {
          expect(() => parse(filter(entry.key, value)), throwsA(isA<ParseException>()), reason: '\$${entry.key} $value');
        }
      }
    });

    test('a date in milliseconds is rewritten as its date text', () {
      String filter(String milliseconds) =>
          'a: [Order!]! @glData(native: """{ "find": "orders", "filter": { "x": {"\$gte": {"\$glDate": {"\$glLong": "$milliseconds"}}} } }""")';
      Object? written(String milliseconds) => (operation(parse(filter(milliseconds)), 'a').template['filter'] as Map)['x'];
      expect(written('86400000'), {r'$gte': {r'$glDate': '1970-01-02T00:00:00Z'}});
      expect(written('1767261600123'), {r'$gte': {r'$glDate': '2026-01-01T10:00:00.123Z'}});
      expect(written('-62135596800000'), {r'$gte': {r'$glDate': '0001-01-01T00:00:00Z'}});
      expect(written('253402300799999'), {r'$gte': {r'$glDate': '9999-12-31T23:59:59.999Z'}});
    });

    test('the allow-empty-filter directive', () {
      rejected('a: [Order!]! @glData(native: """{ "find": "orders" }""") @glAllowEmptyFilter',
          'does not apply to a native read');
    });

    test('a read on a field of Mutation', () {
      final config = GeneratorConfig.fromJson({
        'mongodbConfig': {
          'java': {'packageName': 'com.example.db'}
        },
      });
      final parser = createGrammar(config);
      expect(
          () => parser.parse('${model.replaceAll('type Mutation { logout: Boolean }', '')}'
              'type Query { a: Int } $returned type Mutation { logout: Boolean } '
              'extend type Mutation @glData(entity: "Order") { b: Int @glData(native: """{ "find": "orders" }""") }'),
          rejects('declare it on Query'));
    });
  });

  group('the projection of a find', () {
    String find(String projection, {String type = '[Summary!]!'}) =>
        'a: $type @glData(native: """{ "find": "orders", "projection": $projection }""")';

    test('must keep what the result type needs', () {
      parse(find('{ "amount": 1 }'));
      rejected(find('{ "customerId": 1 }'), 'leaves out Summary.total (stored as amount)');
      rejected(find('{ "amount": 1, "_id": 0 }'), 'leaves out Summary.id (stored as _id)');
    });

    test('an exclusion must not drop a required key', () {
      parse(find('{ "address": 0 }', type: '[Order!]!'));
      rejected(find('{ "amount": 0 }', type: '[Order!]!'), 'leaves out Order.total');
    });

    test('keeps the keys a resolver reads', () {
      rejected(find('{ "amount": 1, "status": 1, "address": 1 }', type: '[Order!]!'), 'leaves out Order.customerId');
    });

    test('a computed value cannot be checked', () {
      rejected(find('{ "amount": { "\$slice": 1 } }'), 'cannot be checked; use an aggregate');
    });
  });
}
