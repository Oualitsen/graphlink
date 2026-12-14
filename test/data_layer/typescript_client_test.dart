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
    directory = Directory.systemTemp.createTempSync('typescript_client');
    final config = GeneratorConfig.fromJson({
      'outputDir': directory.path,
      'typeMappings': {'DateTime': 'string', 'ID': 'string'},
      'mongodbConfig': {'typescript': <String, dynamic>{}},
    });
    final parser = createGrammar(config)..parse(schema, validate: false);
    parser.parse(buildExtraGql(parser, config)!);
    final paths = await generateDatabaseClasses(parser, config, DateTime.now());
    files = {for (final path in paths) path.substring(directory.path.length + 1): File(path).readAsStringSync()};
  });

  tearDownAll(() => directory.deleteSync(recursive: true));

  test('writes the client, its runtime and the adapter', () {
    expect(files.keys, containsAll([
      'client/graph-link-data-client.ts',
      'client/graph-link-data-queries.ts',
      'client/graph-link-data-mutations.ts',
      'client/graph-link-data.ts',
      'inputs/user-filter.ts',
      'inputs/user-patch.ts',
      'adapters/gl-mongo-adapter.ts',
    ]));
    expect(files['adapters/gl-mongo-adapter.ts'], contains("from 'mongodb'"));
  });

  test('operations are async with optional arguments last', () {
    final queries = files['client/graph-link-data-queries.ts']!;
    expect(queries, contains('constructor(private readonly adapter: GLDbAdapter) {'));
    expect(queries,
        contains('async findUsers(filter?: UserFilter | null, options?: GLFindUsersOptions | null): Promise<User[]> {'));
    expect(queries, contains('async countUsers(filter?: UserFilter | null): Promise<number> {'));
    expect(queries, contains("import { UserFilter } from '../inputs/user-filter.js';"));
  });

  test('a native operation binds its arguments in store form', () {
    final queries = files['client/graph-link-data-queries.ts']!;
    expect(queries, contains(r'const GL_byStatus: Record<string, unknown> = {"find":"users","filter":{"status":{"$gl":"status"}}};'));
    expect(queries, contains('await this.adapter.execute({ native: GLDbBinder.bind(GL_byStatus, gl_variables__) });'));
  });

  test('filters and patches write stored names and tags', () {
    final filter = files['inputs/user-filter.ts']!;
    expect(filter, contains('export interface UserFilter {'));
    expect(filter, contains('id?: string | GlidFilter | null;'));
    expect(filter, isNot(contains('idFilter?:')));
    expect(filter, contains('if (obj.id != null && typeof obj.id === "object") {'));
    expect(filter, contains('query.field(`\${prefix}_id`, null, GlidFilter.toStore(obj.id, GLStore.oid));'));
    expect(filter, contains('query.field(`\${prefix}_id`, GLStore.oid(obj.id), null);'));
    final patch = files['inputs/user-patch.ts']!;
    expect(patch, contains('if (Array.isArray(obj.tags)) {'));
    expect(patch, contains(r'update.add("$set", `${prefix}user_name`, obj.name);'));
  });

  test('filters, patches and their operators reject unknown members', () {
    expect(files['inputs/user-filter.ts'], contains('GLQuery.checkMembers(obj, "UserFilter", ["id", "name", "status", "and", "or", "not"]);'));
    expect(files['inputs/user-patch.ts'], contains('GLQuery.checkMembers(obj, "UserPatch", ["name", "tags"]);'));
    expect(files['inputs/gl-string-filter.ts'], contains('GLQuery.checkMembers(obj, "GlStringFilter", ["eq", '));
    expect(files['inputs/gl-string-update.ts'], contains('GLQuery.checkMembers(obj, "GlStringUpdate", ['));
  });

  test('a write guards its filter and its patch', () {
    final mutations = files['client/graph-link-data-mutations.ts']!;
    expect(mutations, contains('if (gl_where__ == null || GLQuery.matchesAll(gl_where__)) {'));
    expect(mutations, contains(r'if ("$setOnInsert" in gl_changes__) {'));
    expect(mutations, contains('async createUser(document: UserInput): Promise<string> {'));
  });

  test('sort enums carry the value of the store', () {
    expect(files['enums/gl-sort-direction.ts'], contains('Asc = 1,'));
    expect(files['enums/gl-user-sort-field.ts'], contains('Name = "user_name",'));
  });
}
