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
    directory = Directory.systemTemp.createTempSync('python_client');
    final config = GeneratorConfig.fromJson({
      'outputDir': directory.path,
      'typeMappings': {'DateTime': 'str', 'ID': 'str'},
      'mongodbConfig': {'python': <String, dynamic>{}},
    });
    final parser = createGrammar(config)..parse(schema, validate: false);
    parser.parse(buildExtraGql(parser, config)!);
    final paths = await generateDatabaseClasses(parser, config, DateTime.now());
    files = {for (final path in paths) path.substring(directory.path.length + 1): File(path).readAsStringSync()};
  });

  tearDownAll(() => directory.deleteSync(recursive: true));

  test('writes the client, its runtime, the adapter and the barrel', () {
    expect(files.keys, containsAll([
      'client/graph_link_data_client.py',
      'client/graph_link_data_queries.py',
      'client/graph_link_data_mutations.py',
      'client/graph_link_data.py',
      'inputs/user_filter.py',
      'inputs/user_patch.py',
      'inputs/__init__.py',
      'adapters/gl_mongo_adapter.py',
    ]));
    expect(files['adapters/gl_mongo_adapter.py'], contains('from pymongo import ReturnDocument'));
    expect(files['__init__.py'], contains('from .inputs.user_filter import UserFilter'));
    expect(files['__init__.py'], isNot(contains('gl_mongo_adapter')));
  });

  test('operations are snake_case methods with optional arguments last', () {
    final queries = files['client/graph_link_data_queries.py']!;
    expect(queries, contains('def find_users(self, filter: Optional[UserFilter] = None, options: Optional[GLFindUsersOptions] = None) -> List[User]:'));
    expect(queries, contains('def count_users(self, filter: Optional[UserFilter] = None) -> int:'));
    expect(queries, contains('from ..inputs.user_filter import UserFilter'));
  });

  test('a native operation binds its arguments in store form', () {
    final queries = files['client/graph_link_data_queries.py']!;
    expect(queries, contains(r'_GL_BY_STATUS: Dict[str, Any] = {"find": "users", "filter": {"status": {"$gl": "status"}}}'));
    expect(queries, contains('gl_result__ = self._adapter.execute({"native": GLDbBinder.bind(_GL_BY_STATUS, gl_variables__)})'));
  });

  test('filters and patches write stored names and tags', () {
    final filter = files['inputs/user_filter.py']!;
    expect(filter, contains('class UserFilter(GraphLinkModel):'));
    expect(filter, contains('model_config = ConfigDict(extra="forbid")'));
    expect(filter, contains('id: Optional[Annotated[Union[GlidFilter, str], Field(union_mode="left_to_right")]] = None'));
    expect(filter, isNot(contains('id_filter:')));
    expect(filter, contains('if isinstance(self.id, GlidFilter):'));
    expect(filter, contains('query.field(f"{prefix}_id", None, self.id.to_store(GLStore.oid))'));
    expect(filter, contains('query.field(f"{prefix}_id", GLStore.oid(self.id), None)'));
    final patch = files['inputs/user_patch.py']!;
    expect(patch, contains('if isinstance(self.name, '));
    expect(patch, contains(r'update.add("$set", f"{prefix}user_name", self.name)'));
  });

  test('a write guards its filter and its patch', () {
    final mutations = files['client/graph_link_data_mutations.py']!;
    expect(mutations, contains('if gl_where__ is None or GLQuery.matches_all(gl_where__):'));
    expect(mutations, contains(r'if "$setOnInsert" in gl_changes__:'));
    expect(mutations, contains('def create_user(self, document: UserInput) -> str:'));
  });

  test('sort enums carry the value of the store', () {
    expect(files['enums/gl_sort_direction.py'], contains('ASC = 1'));
    expect(files['enums/gl_user_sort_field.py'], contains('NAME = "user_name"'));
  });
}
