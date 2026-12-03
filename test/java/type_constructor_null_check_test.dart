import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/serializers/code_generation_mode.dart';
import 'package:graphlink/src/serializers/java/java_serializer.dart';
import 'package:test/test.dart';

const _schema = '''
enum Status { ON }
type User { id: ID! status: Status! active: Boolean! tags: [String!]! nickname: String }
type Query { user: User! }
''';

String _user({CodeGenerationMode mode = CodeGenerationMode.client, bool records = false}) {
  final g = GLParser(mode: mode)..parse(_schema);
  return JavaSerializer(g, importPrefix: 'com.ex', typesAsRecords: records).doSerializeTypeDefinition(g.types['User']!);
}

void main() {
  test('a client type refuses a null required value in its constructor', () {
    final out = _user();
    for (final field in ['id', 'status', 'active', 'tags']) {
      expect(out, contains('Objects.requireNonNull($field, "User.$field");'));
    }
    expect(out, isNot(contains('"User.nickname"')));
  });

  test('a client record checks them in a compact constructor', () {
    final out = _user(records: true);
    expect(out, contains('public User {'));
    expect(out, contains('Objects.requireNonNull(id, "User.id");'));
    expect(out, isNot(contains('"User.nickname"')));
  });

  test('a server type keeps an unchecked constructor', () {
    expect(_user(mode: CodeGenerationMode.server), isNot(contains('"User.id"')));
    expect(_user(mode: CodeGenerationMode.server, records: true), isNot(contains('"User.id"')));
  });
}
