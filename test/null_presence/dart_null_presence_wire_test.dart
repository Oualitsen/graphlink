import 'dart:convert';
import 'dart:io';

import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/serializers/dart/dart_serializer.dart';
import 'package:test/test.dart';

const schema = '''
enum Color { RED GREEN }
type Sub @glJson(toJson: true, fromJson: true) { a: Int }
type User @glJson(toJson: true, fromJson: true) { id: ID! name: String color: Color tags: [String!] sub: Sub limit: Int }
type Plain { id: ID! }
input UserFilter @glJson(toJson: true, fromJson: true) { id: ID! name: String limit: Int = 10 color: Color tags: [String!] sub: UserFilter }
input Range @glJson(toJson: true, fromJson: true) { max: Float min: Float = 0 }
input Pick @oneOf @glJson(toJson: true, fromJson: true) { a: String b: Int }
type Query { user(f: UserFilter, p: Pick, r: Range): User plain: Plain }
''';

Iterable<String> lines(String s) => s.split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty);

const script = r'''
void main() {
  final out = <String, Object?>{
    'omitted': UserFilter(id: '1').toJson(),
    'null': UserFilter(id: '1', name: null).toJson(),
    'value': UserFilter(id: '1', name: 'a').toJson(),
    'defaultOmitted': UserFilter(id: '1').limit,
    'defaultNull': UserFilter(id: '1', limit: null).limit,
    'enumNull': UserFilter(id: '1', color: null).toJson(),
    'listNull': UserFilter(id: '1', tags: null).toJson(),
    'nestedNull': UserFilter(id: '1', sub: null).toJson(),
    'nestedOmitted': UserFilter(id: '1', sub: UserFilter(id: '2')).toJson(),
    'userFromEmpty': User.fromJson({'id': '1'}).toJson(),
    'userFromNull': User.fromJson({'id': '1', 'name': null, 'sub': null, 'tags': null, 'color': null}).toJson(),
    'userFromValues': User.fromJson({'id': '1', 'name': 'n', 'sub': {'a': 1}, 'tags': ['x'], 'color': 'RED'}).toJson(),
    'rangeDefault': Range().toJson(),
    'oneOfOmitted': Pick(a: 'x').toJson(),
  };
  print(jsonEncode(out));
}
''';

void main() {
  late GLParser g;
  late DartSerializer serializer;
  late String input;
  late String type;

  setUp(() {
    g = GLParser()..parse(schema);
    serializer = DartSerializer(g, importPrefix: '');
    input = serializer.doSerializeInputDefinition(g.inputs['UserFilter']!);
    type = serializer.doSerializeTypeDefinition(g.types['User']!);
  });

  group('generated source', () {
    test('the public constructor is a typed redirecting factory', () {
      expect(lines(input), containsAllInOrder([
        'factory UserFilter({',
        'required String id,',
        'String? name,',
        'int? limit,',
        'Color? color,',
        'List<String>? tags,',
        'UserFilter? sub',
        '}) = UserFilter._;',
      ]));
    });

    test('the private constructor defaults nullable parameters to the sentinel', () {
      expect(lines(input), containsAllInOrder([
        'UserFilter._({',
        'required this.id,',
        'Object? name = _absent,',
        'Object? color = _absent,',
      ]));
      expect(input, contains('static const Object _absent = Object();'));
    });

    test('the constructor records the nullable fields given as null', () {
      expect(input, contains('final Set<String> _glNullSet;'));
      expect(input, contains("_glNullSet = {if (name == null) 'name', if (limit == null) 'limit', if (color == null) 'color', if (tags == null) 'tags', if (sub == null) 'sub'}"));
      expect(input, contains('name = identical(name, _absent) ? null : name as String?'));
      expect(input, contains('limit = identical(limit, _absent) ? 10 : limit as int?'));
    });

    test('no constructor of the class is const', () {
      expect(input, isNot(contains('const UserFilter')));
      expect(type, isNot(contains('const User')));
    });

    test('toJson writes a nullable field when it has a value or was given as null', () {
      expect(lines(input), contains("if (name != null || _glNullSet.contains('name')) 'name': name,"));
      expect(lines(input), contains("if (sub != null || _glNullSet.contains('sub')) 'sub': sub?.toJson(),"));
      expect(lines(input), contains("'id': id,"));
    });

    test('fromJson passes the sentinel for a missing key', () {
      expect(type, contains('return User._('));
      expect(type, contains("name: json.containsKey('name') ? (json['name'] as String?) : _absent,"));
      expect(type, contains("limit: json.containsKey('limit') ? (json['limit'] as int?) : _absent,"));
      expect(type, contains("id: json['id'] as String,"));
    });

    test('a class without nullable fields keeps its const constructor', () {
      final plain = serializer.doSerializeTypeDefinition(g.types['Plain']!);
      expect(plain, contains('const Plain('));
      expect(plain, isNot(contains('_glNullSet')));
    });

    test('a oneOf input keeps its const constructor and omits nulls', () {
      final pick = serializer.doSerializeInputDefinition(g.inputs['Pick']!);
      expect(pick, contains('const Pick('));
      expect(pick, isNot(contains('_glNullSet')));
    });
  });

  group('generated behaviour', () {
    late Map<String, dynamic> out;
    late Directory directory;

    setUp(() {
      directory = Directory.systemTemp.createTempSync('null_presence_wire');
      final server = g;
      final both = DartSerializer(server, importPrefix: '');
      final source = [
        "import 'dart:convert';",
        both.doSerializeInputDefinition(server.inputs['UserFilter']!),
        both.doSerializeInputDefinition(server.inputs['Pick']!),
        both.doSerializeInputDefinition(server.inputs['Range']!),
        both.doSerializeTypeDefinition(server.types['User']!),
        both.doSerializeTypeDefinition(server.types['Sub']!),
        both.doSerializeEnumDefinition(server.enums['Color']!),
        script,
      ].join('\n');
      final file = File('${directory.path}/main.dart')..writeAsStringSync(source);
      final run = Process.runSync(Platform.resolvedExecutable, ['run', file.path]);
      expect(run.exitCode, 0, reason: '${run.stderr}${run.stdout}');
      out = jsonDecode((run.stdout as String).trim().split('\n').last) as Map<String, dynamic>;
    });

    tearDown(() => directory.deleteSync(recursive: true));

    test('toJson leaves out an omitted nullable field and writes an explicit null', () {
      expect(out['omitted'], {'id': '1', 'limit': 10});
      expect(out['null'], {'id': '1', 'limit': 10, 'name': null});
      expect(out['value'], {'id': '1', 'limit': 10, 'name': 'a'});
    });

    test('enum, list and nested input fields follow the same rule', () {
      expect(out['enumNull'], {'id': '1', 'limit': 10, 'color': null});
      expect(out['listNull'], {'id': '1', 'limit': 10, 'tags': null});
      expect(out['nestedNull'], {'id': '1', 'limit': 10, 'sub': null});
      expect(out['nestedOmitted'], {'id': '1', 'limit': 10, 'sub': {'id': '2', 'limit': 10}});
    });

    test('a default applies when the field is omitted and not when it is null', () {
      expect(out['defaultOmitted'], 10);
      expect(out['defaultNull'], isNull);
    });

    test('fromJson keeps the difference between a missing key and a null value', () {
      expect(out['userFromEmpty'], {'id': '1'});
      expect(out['userFromNull'], {'id': '1', 'name': null, 'sub': null, 'tags': null, 'color': null});
      expect(out['userFromValues'], {'id': '1', 'name': 'n', 'sub': {'a': 1}, 'tags': ['x'], 'color': 'RED'});
    });

    test('an integer default of a double field converts to a double', () {
      expect(out['rangeDefault'], {'min': 0.0});
    });

    test('a oneOf input still omits its unset members', () {
      expect(out['oneOfOmitted'], {'a': 'x'});
    });
  });
}
