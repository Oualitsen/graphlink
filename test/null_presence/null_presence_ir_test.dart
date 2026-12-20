import 'package:graphlink/src/model/gl_token_with_fields.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_null_presence_extension.dart';
import 'package:graphlink/src/serializers/code_generation_mode.dart';
import 'package:test/test.dart';

const schema = '''
interface Named { name: String }
type User implements Named { id: ID! name: String age: Int tags: [String!] }
type Plain { id: ID! }
input UserFilter { id: ID name: String limit: Int = 10 tags: [String!] sub: UserFilter }
input Pick @oneOf { a: String b: Int }
type Query { user(f: UserFilter, p: Pick): User plain: Plain }
''';

List<String> tracked(GLParser g, Object def) =>
    g.nullTrackedFields(def as GLTokenWithFields).map((f) => f.name.token).toList();

void main() {
  late GLParser g;
  setUp(() => g = GLParser()..parse(schema));

  test('a type tracks its nullable fields', () {
    expect(tracked(g, g.types['User']!), ['name', 'age', 'tags']);
  });

  test('an input tracks its nullable fields, defaulted ones included', () {
    expect(tracked(g, g.inputs['UserFilter']!), ['id', 'name', 'limit', 'tags', 'sub']);
  });

  test('a class without nullable fields tracks nothing', () {
    expect(tracked(g, g.types['Plain']!), isEmpty);
  });

  test('a oneOf input tracks nothing', () {
    expect(tracked(g, g.inputs['Pick']!), isEmpty);
  });

  test('an interface tracks nothing', () {
    expect(tracked(g, g.interfaces['Named']!), isEmpty);
  });

  test('a server tracks nothing', () {
    final server = GLParser(mode: CodeGenerationMode.server)..parse(schema);
    expect(tracked(server, server.types['User']!), isEmpty);
    expect(tracked(server, server.inputs['UserFilter']!), isEmpty);
  });
}
