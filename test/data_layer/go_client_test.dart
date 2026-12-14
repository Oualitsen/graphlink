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
  latest: [User!]! @glData(entity: "User", native: """
    { "find": "users", "sort": { "createdAt": -1, "_id": 1 } }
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
    directory = Directory.systemTemp.createTempSync('go_client');
    final config = GeneratorConfig.fromJson({
      'outputDir': directory.path,
      'typeMappings': {'DateTime': 'string', 'ID': 'string'},
      'mongodbConfig': {'go': {'packageName': 'db'}},
    });
    final parser = createGrammar(config)..parse(schema, validate: false);
    parser.parse(buildExtraGql(parser, config)!);
    final paths = await generateDatabaseClasses(parser, config, DateTime.now());
    files = {for (final path in paths) path.substring(directory.path.length + 1): File(path).readAsStringSync()};
  });

  tearDownAll(() => directory.deleteSync(recursive: true));

  test('writes the client, its runtime and the adapter into one package', () {
    expect(files.keys, containsAll([
      'graph_link_data_client.go',
      'graph_link_data_queries.go',
      'graph_link_data_mutations.go',
      'graph_link_data.go',
      'user_filter.go',
      'user_patch.go',
      'gl_mongo_adapter.go',
    ]));
    expect(files['gl_mongo_adapter.go'], contains('"go.mongodb.org/mongo-driver/v2/mongo"'));
    expect(files['graph_link_data.go'], contains('\npackage db\n'));
  });

  test('operations take a context and return an error', () {
    final queries = files['graph_link_data_queries.go']!;
    expect(queries, contains('func (glClient__ *GraphLinkDataQueries) FindUsers(glCtx__ context.Context, filter *UserFilter, options *GLFindUsersOptions) ([]User, error) {'));
    expect(queries, contains('func (glClient__ *GraphLinkDataQueries) CountUsers(glCtx__ context.Context, filter *UserFilter) (int, error) {'));
  });

  test('a native operation binds its arguments in store form', () {
    final queries = files['graph_link_data_queries.go']!;
    expect(queries, contains(r'var glByStatus = map[string]any{"find": "users", "filter": map[string]any{"status": map[string]any{"$gl": "status"}}}'));
    expect(queries, contains('glClient__.adapter.Execute(glCtx__, map[string]any{"native": GLDbBind(glByStatus, glVariables__)})'));
  });

  test('a native object of several keys keeps their order', () {
    expect(files['graph_link_data_queries.go'],
        contains(r'var glLatest = map[string]any{"find": "users", "sort": glDbOrdered("createdAt", -1, "_id", 1)}'));
  });

  test('filters and patches write stored names and tags', () {
    expect(files['user_filter.go'], contains('query.Field(prefix + "_id", query.Value(glEncPtr(glStoreWrite(GLStoreOid, glEncSelf[string]))(v.Id)), query.Doc(v.IdFilter.ToStore(GLStoreOid)))'));
    expect(files['user_patch.go'], contains(r'update.Add("$set", prefix + "user_name", update.Value(glEncPtr(glEncSelf[string])(v.Name)))'));
  });

  test('a write guards its filter and its patch', () {
    final mutations = files['graph_link_data_mutations.go']!;
    expect(mutations, contains('if glWhere__ == nil || GLQueryMatchesAll(glWhere__) {'));
    expect(mutations, contains(r'if glChanges__["$setOnInsert"] != nil {'));
    expect(mutations, contains('func (glClient__ *GraphLinkDataMutations) CreateUser(glCtx__ context.Context, document UserInput) (string, error) {'));
  });

  test('sort enums carry the value of the store', () {
    expect(files['gl_sort_direction.go'], contains('GlSortDirectionAsc GlSortDirection = 1'));
    expect(files['gl_user_sort_field.go'], contains('GlUserSortFieldName GlUserSortField = "user_name"'));
  });
}
