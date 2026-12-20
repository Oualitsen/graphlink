import 'dart:io';

import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/generators/database_generator.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:test/test.dart';

const schema = '''
scalar DateTime
enum Status { ACTIVE BANNED }
type User @glEntity(name: "users") {
  id: ID! @glId
  name: String @glField(name: "user_name")
  status: Status!
  tags: [String!]!
  createdAt: DateTime!
}
input UserFilter @glFilter(entity: "User") { id: ID name: String status: Status }
input UserPatch @glPatch(entity: "User") { name: String tags: [String!] }
input UserInput { name: String status: Status! tags: [String!]! createdAt: DateTime! }
type Count { n: Int! }
extend type Query {
  findUsers(filter: UserFilter): [User!]! @glData(entity: "User")
  countUsers(filter: UserFilter): Int! @glData(entity: "User")
  byStatus(status: Status): [User!]! @glData(entity: "User", native: """
    { "find": "users", "filter": { "status": {"\$gl": "status"} } }
  """)
}
extend type Mutation {
  createUser(user: UserInput!): ID! @glData(entity: "User")
  banUsers(filter: UserFilter!, patch: UserPatch!): GLUpdateResult! @glData(entity: "User")
}
''';
void main() {
  late Directory directory;
  late Map<String, String> files;

  setUpAll(() async {
    directory = Directory.systemTemp.createTempSync('dart_client');
    final config = GeneratorConfig.fromJson({
      'outputDir': directory.path,
      'typeMappings': {'DateTime': 'String'},
      'mongodbConfig': {'dart': {'packageName': 'db'}},
    });
    final parser = createGrammar(config)..parse(schema, validate: false);
    parser.parse(buildExtraGql(parser, config)!);
    final paths = await generateDatabaseClasses(parser, config, DateTime.now());
    files = {for (final path in paths) path.substring(directory.path.length + 1): File(path).readAsStringSync()};
  });

  tearDownAll(() => directory.deleteSync(recursive: true));

  test('writes the client, its runtime and the adapter', () {
    expect(files.keys, containsAll([
      'client/graph_link_data_client.dart',
      'client/graph_link_data_queries.dart',
      'client/graph_link_data_mutations.dart',
      'client/graph_link_data.dart',
      'inputs/user_filter.dart',
      'inputs/user_patch.dart',
      'adapters/gl_mongo_adapter.dart',
    ]));
    expect(files['adapters/gl_mongo_adapter.dart'], contains("import 'package:mongo_dart/mongo_dart.dart';"));
  });

  test('operations are async methods with named parameters', () {
    final queries = files['client/graph_link_data_queries.dart']!;
    expect(queries, contains('Future<List<User>> findUsers({\n      UserFilter? filter,\n      GLFindUsersOptions? options\n   }) async {'));
    expect(queries, contains('Future<int> countUsers({'));
  });

  test('a native operation binds its arguments in store form', () {
    final queries = files['client/graph_link_data_queries.dart']!;
    expect(queries, contains(r"const Map<String, dynamic> _glByStatus = <String, dynamic>{'find': 'users', 'filter': <String, dynamic>{'status': <String, dynamic>{'\$gl': 'status'}}};"));
    expect(queries, contains("final glResult__ = await _adapter.execute({'native': GLDbBinder.bind(_glByStatus, glVariables__)});"));
  });

  test('filters and patches write stored names and tags', () {
    expect(files['inputs/user_filter.dart'], contains(r"query.field('${prefix}_id', GLStore.oid(id), idFilter?.toStore(GLStore.oid), equalsNull: _glNullSet.contains('id'));"));
    expect(files['inputs/user_patch.dart'], contains(r"update.add('\$set', '${prefix}user_name', name!);"));
    expect(files['inputs/user_input.dart'], contains("document['status'] = status.toStore();"));
  });

  test('a write guards its filter and its patch', () {
    final mutations = files['client/graph_link_data_mutations.dart']!;
    expect(mutations, contains('if (GLQuery.matchesAll(glWhere__)) {'));
    expect(mutations, contains(r"if (glChanges__.containsKey('\$setOnInsert')) {"));
    expect(mutations, contains('Future<String> createUser({'));
  });

  test('sort enums carry the value of the store', () {
    expect(files['enums/gl_sort_direction.dart'], contains('asc(1), desc(-1);'));
    expect(files['enums/gl_user_sort_field.dart'], contains("name('user_name')"));
  });
}
