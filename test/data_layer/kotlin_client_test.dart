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
    directory = Directory.systemTemp.createTempSync('kotlin_client');
    final config = GeneratorConfig.fromJson({
      'outputDir': directory.path,
      'typeMappings': {'DateTime': 'String'},
      'mongodbConfig': {
        'kotlin': {'packageName': 'com.example.db'}
      },
    });
    final parser = createGrammar(config)..parse(schema, validate: false);
    parser.parse(buildExtraGql(parser, config)!);
    final paths = await generateDatabaseClasses(parser, config, DateTime.now());
    files = {for (final path in paths) path.substring(directory.path.length + 1): File(path).readAsStringSync()};
  });

  tearDownAll(() => directory.deleteSync(recursive: true));

  test('writes the client, its runtime and the coroutine adapter', () {
    expect(files.keys, containsAll([
      'client/GraphLinkDataClient.kt',
      'client/GraphLinkDataQueries.kt',
      'client/GraphLinkDataMutations.kt',
      'client/GLDbAdapter.kt',
      'client/GLDbBinder.kt',
      'client/GLQuery.kt',
      'client/GLUpdate.kt',
      'inputs/UserFilter.kt',
      'inputs/UserPatch.kt',
      'adapters/GLMongoAdapter.kt',
    ]));
    expect(files['adapters/GLMongoAdapter.kt'], contains('import com.mongodb.kotlin.client.coroutine.MongoDatabase'));
  });

  test('operations are suspend functions with optional arguments last', () {
    final queries = files['client/GraphLinkDataQueries.kt']!;
    expect(queries, contains('class GraphLinkDataQueries internal constructor('));
    expect(queries,
        contains('suspend fun findUsers(filter: UserFilter? = null, options: GLFindUsersOptions? = null): List<User> {'));
    expect(queries, contains('suspend fun countUsers(filter: UserFilter? = null): Int {'));
    expect(queries, contains('return Math.toIntExact((glResult__["n"] as Number).toLong())'));
  });

  test('a native operation binds its arguments in store form and escapes the dollar of its template', () {
    final queries = files['client/GraphLinkDataQueries.kt']!;
    expect(queries, contains(r'mapOf<String, Any?>("status" to mapOf<String, Any?>("\$gl" to "status"))'));
    expect(queries, contains('glVariables__["status"] = status?.toStore()'));
    expect(queries, contains('val glResult__ = this.adapter.execute(mapOf("native" to GLDbBinder.bind(GL_byStatus, glVariables__)))'));
  });

  test('filters and patches write stored names and tags', () {
    final filter = files['inputs/UserFilter.kt']!;
    expect(filter, contains('data class UserFilter('));
    expect(filter, contains('query.field("\${prefix}_id", GLStore.oid(this.id), this.idFilter?.toStore(GLStore::oid))'));
    expect(filter, contains('query.field("\${prefix}user_name", this.name, this.nameFilter?.toStore({ value -> value }))'));
    final patch = files['inputs/UserPatch.kt']!;
    expect(patch, contains(r'update.add("\$set", "${prefix}user_name", this.name)'));
  });

  test('a write guards its filter and its patch', () {
    final mutations = files['client/GraphLinkDataMutations.kt']!;
    expect(mutations, contains('if (glWhere__ == null || GLQuery.matchesAll(glWhere__)) {'));
    expect(mutations, contains(r'if (glChanges__.containsKey("\$setOnInsert")) {'));
    expect(mutations, contains('suspend fun createUser(document: UserInput): String {'));
  });

  test('sort enums carry the value of the store', () {
    expect(files['enums/GlSortDirection.kt'], contains('enum class GlSortDirection(val value: Any) {'));
    expect(files['enums/GlUserSortField.kt'], contains('NAME("user_name")'));
  });
}
