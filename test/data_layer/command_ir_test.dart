import 'dart:convert';
import 'dart:io';

import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:graphlink/src/model/gl_mongo_dialect.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_data_projection_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_filter_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_patch_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_sort_extension.dart';
import 'package:test/test.dart';

const model = r'''
type User @glEntity(name: "users") { id: ID! @glId name: String! @glField(name: "user_name") age: Int }
input UserFilter @glFilter(entity: "User") { name: String }
input UserPatch @glPatch(entity: "User") { age: Int }
input UserInput { name: String! }
type Query @glData(entity: "User") {
  findUsers(filter: UserFilter): [User!]!
  findUser(filter: UserFilter!): User
  countUsers(filter: UserFilter): Long!
  hasUser(filter: UserFilter!): Boolean!
}
type Mutation @glData(entity: "User") {
  createUser(user: UserInput!): ID!
  createUsers(users: [UserInput!]!): [ID!]!
  banUsers(filter: UserFilter!, patch: UserPatch!): GLUpdateResult!
  saveUser(filter: UserFilter!, patch: UserPatch!): GLUpsertResult!
  deleteUsers(filter: UserFilter!): GLDeleteResult!
  touchUser(filter: UserFilter!, patch: UserPatch!): User
  popUser(filter: UserFilter!): User
}
''';

GLParser parse(String source, {Map<String, dynamic>? typeMappings}) {
  final config = GeneratorConfig.fromJson({
    'typeMappings': typeMappings ?? {'DateTime': 'String'},
    'mongodbConfig': {
      'java': {'packageName': 'com.example.db'}
    },
  });
  final parser = createGrammar(config);
  parser.parse(source, validate: false);
  parser.parse(buildExtraGql(parser, config)!);
  return parser;
}

Map<String, Object> command(GLParser parser, String operation) => parser.commandOf(
    parser.dataProjectionsOf(parser.queries.values.firstWhere((q) => q.tokenInfo.token == operation)).single);

Map<String, Object> slot(String path) => {r'$gl': path};

void main() {
  group('the command of', () {
    late GLParser parser;
    setUpAll(() => parser = parse('$model\n'
        'query names { findUsers { id name } }\n'
        'query ages { findUsers { age } }'));

    final filter = slot('filter');
    final patch = slot('patch');
    final sort = slot('options.sort');
    final expected = <String, Map<String, Object>>{
      'findUsers': {
        'find': 'users',
        'filter': filter,
        'sort': sort,
        'limit': slot('options.limit'),
        'skip': slot('options.skip')
      },
      'findUser': {'find': 'users', 'filter': filter, 'sort': sort, 'limit': slot('matchLimit')},
      'countUsers': {'count': 'users', 'filter': filter},
      'hasUser': {
        'find': 'users',
        'filter': filter,
        'projection': {'_id': 1},
        'limit': 1
      },
      'createUser': {'insertOne': 'users', 'document': slot('document')},
      'createUsers': {'insertMany': 'users', 'documents': slot('documents')},
      'banUsers': {'updateMany': 'users', 'filter': filter, 'update': patch},
      'saveUser': {'updateMany': 'users', 'filter': filter, 'update': patch, 'upsert': true},
      'deleteUsers': {'deleteMany': 'users', 'filter': filter},
      'touchUser': {'findOneAndUpdate': 'users', 'filter': filter, 'update': patch, 'sort': sort},
      'popUser': {'findOneAndDelete': 'users', 'filter': filter, 'sort': sort},
    };

    for (final entry in expected.entries) {
      test(entry.key, () => expect(command(parser, entry.key), entry.value));
    }

    test('a selection fetches the stored names', () {
      expect(command(parser, 'names')['projection'], {'_id': 1, 'user_name': 1});
    });

    test('a selection without the id excludes it', () {
      expect(command(parser, 'ages')['projection'], {'_id': 0, 'age': 1});
    });

    test('an operation that passes no filter has no filter slot', () {
      expect(command(parser, 'names').containsKey('filter'), isFalse);
    });
  });

  group('the Mongo words for what is built at runtime', () {
    const dialect = GLMongoDialect();

    test('filters', () {
      expect(GLFilterOperator.values.where((o) => o != GLFilterOperator.isNull).map(dialect.filterOperator), [
        r'$eq', r'$ne', r'$gt', r'$gte', r'$lt', r'$lte', r'$in', r'$nin', r'$regex', r'$options', r'$all', r'$size'
      ]);
      expect([GLFilterMemberKind.and, GLFilterMemberKind.or, GLFilterMemberKind.not].map(dialect.logicalOperator),
          [r'$and', r'$or', r'$nor']);
      expect(dialect.isNullKey, r'$not');
      expect([dialect.isNullCondition(true), dialect.isNullCondition(false)], [{r'$ne': null}, {r'$eq': null}]);
      expect(dialect.elementMatch, r'$elemMatch');
    });

    test('patches', () {
      expect(dialect.setOperator, r'$set');
      final operators = GLPatchOperator.values.where((o) => !o.isElementEdit);
      expect(operators.map((o) => dialect.updateTerm(o).name), [
        r'$inc', r'$mul', r'$min', r'$max', r'$push', r'$push', r'$addToSet', r'$pull', r'$pullAll', r'$pop', r'$unset', r'$setOnInsert'
      ]);
      expect(operators.where((o) => dialect.updateTerm(o).each), [GLPatchOperator.pushAll]);
      expect(GLPopPosition.values.map(dialect.popValue), [-1, 1]);
    });

    test('sort', () => expect(GLSortOrder.values.map(dialect.sortDirection), [1, -1]));
  });

  test('a patch must be passed', () {
    expect(
        () => parse('type User @glEntity { id: ID! @glId a: Int } '
            'input F @glFilter(entity: "User") { a: Int } input P @glPatch(entity: "User") { a: Int } '
            'type Query { v: String } type Mutation @glData(entity: "User") { m(f: F!, p: P): GLUpdateResult! } '
            r'mutation bad($f: F!) { m(f: $f) { matched modified } }'),
        throwsA(isA<ParseException>().having((e) => e.errorMessage, 'message', contains("'m' needs its argument 'p'"))));
  });

  test('the plans of the command contract are the generated ones', () {
    String read(String path) => File('data_integration_tests/$path').readAsStringSync();
    final complex = jsonDecode(read('java/complex_config.json')) as Map<String, dynamic>;
    final parsers = [
      parse(read('schema/users.graphql')),
      parse(read('schema/complex.graphql'), typeMappings: complex['typeMappings'] as Map<String, dynamic>),
    ];
    final generated = {
      for (final parser in parsers)
        for (final projection in [...parser.dataProjections.values.expand((p) => p), ...parser.generatedDataOperations])
          jsonEncode(_sorted(parser.commandOf(projection)))
    };
    final cases = jsonDecode(File('data_integration_tests/cases/binder_cases.json').readAsStringSync()) as Map;
    for (final testCase in cases['commands'] as List) {
      if ((testCase['plan'] as Map).containsKey('native')) {
        continue;
      }
      expect(generated, contains(jsonEncode(_sorted(testCase['plan']))), reason: testCase['name'] as String);
    }
  });
}

Object? _sorted(Object? value) => value is Map
    ? {for (final key in value.keys.cast<String>().toList()..sort()) key: _sorted(value[key])}
    : value;
