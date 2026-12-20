import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/serializers/code_generation_mode.dart';
import 'package:graphlink/src/serializers/python/python_serializer.dart';
import 'package:test/test.dart';

const schema = '''
enum Color { RED GREEN }
type Sub @glJson(toJson: true, fromJson: true) { a: Int }
type User @glJson(toJson: true, fromJson: true) { id: ID! name: String color: Color tags: [String!] sub: Sub limit: Int }
type Plain { id: ID! }
input UserFilter @glJson(toJson: true, fromJson: true) { id: ID! name: String limit: Int = 10 color: Color tags: [String!] sub: UserFilter }
input Pick @oneOf @glJson(toJson: true, fromJson: true) { a: String b: Int }
type Query { user(f: UserFilter, p: Pick): User plain: Plain }
''';

const storeSchema = '''
type User @glEntity(name: "users") {
  id: ID! @glId
  name: String
  tags: [String!]
  address: Address @glField(storage: COLUMNS)
}
type Address { street: String! city: String }
input AddressInput { street: String! city: String }
input UserFilter @glFilter(entity: "User") { id: ID name: String }
input UserInput { name: String address: AddressInput }
extend type Query { findUsers(filter: UserFilter): [User!]! @glData(entity: "User") }
extend type Mutation { createUser(user: UserInput!): ID! @glData(entity: "User") }
''';

const clientScript = r'''
import json
from generated.types.user import User
from generated.inputs.user_filter import UserFilter
from generated.inputs.pick import Pick

copied = UserFilter(id="1").model_copy(update={"name": None})
copiedOther = UserFilter(id="1").model_copy(update={"name": "b"})

out = {
    "omitted": UserFilter(id="1").to_json(),
    "null": UserFilter(id="1", name=None).to_json(),
    "value": UserFilter(id="1", name="a").to_json(),
    "enumNull": UserFilter(id="1", color=None).to_json(),
    "listNull": UserFilter(id="1", tags=None).to_json(),
    "nestedNull": UserFilter(id="1", sub=None).to_json(),
    "nestedOmitted": UserFilter(id="1", sub=UserFilter(id="2")).to_json(),
    "fieldsSetOmitted": sorted(UserFilter(id="1").model_fields_set),
    "fieldsSetNull": sorted(UserFilter(id="1", name=None).model_fields_set),
    "fromEmptySet": sorted(UserFilter.from_json({"id": "1"}).model_fields_set),
    "fromEmpty": UserFilter.from_json({"id": "1"}).to_json(),
    "fromNull": UserFilter.from_json({"id": "1", "name": None, "limit": None, "tags": None, "color": None, "sub": None}).to_json(),
    "userFromEmpty": User.from_json({"id": "1"}).to_json(),
    "userFromNull": User.from_json({"id": "1", "name": None, "sub": None, "tags": None, "color": None}).to_json(),
    "userFromValues": User.from_json({"id": "1", "name": "n", "sub": {"a": 1}, "tags": ["x"], "color": "RED"}).to_json(),
    "defaultOmitted": UserFilter(id="1").limit,
    "defaultNull": UserFilter(id="1", limit=None).limit,
    "fromDefault": UserFilter.from_json({"id": "1"}).limit,
    "fromDefaultNull": UserFilter.from_json({"id": "1", "limit": None}).limit,
    "copyToNull": copied.to_json(),
    "copyToNullSet": sorted(copied.model_fields_set),
    "copyOther": copiedOther.to_json(),
    "oneOf": Pick(a="x").to_json(),
    "oneOfNull": Pick(a="x", b=None).to_json(),
}
print(json.dumps(out))
''';

const mutableScript = r'''
import json
from generated.inputs.user_filter import UserFilter

filter = UserFilter(id="1")
before = filter.to_json()
filter.name = None
after = filter.to_json()
print(json.dumps({"before": before, "after": after}))
''';

const storeScript = r'''
import json
from generated.client.graph_link_store import GLStore
from generated.types.user import User
from generated.types.address import Address
from generated.inputs.user_input import UserInput
from generated.inputs.address_input import AddressInput

oid = "5f1d7f3e8f1b2c3d4e5f6a7b"

def stored(**extra):
    return {"_id": {"$glOid": oid}, **extra}

out = {
    "entityOmitted": User(id=oid).to_store(),
    "entityNull": User(id=oid, name=None).to_store(),
    "entityValue": User(id=oid, name="n").to_store(),
    "entityListNull": User(id=oid, tags=None).to_store(),
    "entityFromMissingSet": sorted(User.from_store(stored()).model_fields_set),
    "entityFromMissing": User.from_store(stored()).to_store(),
    "entityFromNull": User.from_store(stored(name=None)).to_store(),
    "entityFromValue": User.from_store(stored(name="n")).to_store(),
    "columnsOmitted": User(id=oid).to_store(),
    "columnsNull": User(id=oid, address=None).to_store(),
    "columnsValue": User(id=oid, address=Address(street="s", city="c")).to_store(),
    "columnsFromMissing": User.from_store(stored()).to_store(),
    "columnsFromMissingSet": sorted(User.from_store(stored()).model_fields_set),
    "columnsFromNull": User.from_store(stored(address_street=None, address_city=None)).to_store(),
    "columnsFromValue": User.from_store(stored(address_street="s", address_city="c")).to_store(),
    "inputOmitted": UserInput().to_store(),
    "inputNull": UserInput(name=None).to_store(),
    "inputValue": UserInput(name="n").to_store(),
    "inputColumnsOmitted": UserInput().to_store(),
    "inputColumnsNull": UserInput(address=None).to_store(),
    "inputColumnsValue": UserInput(address=AddressInput(street="s")).to_store(),
    "hasPrefix": GLStore.has_prefix({"address_x": 1}, "address_"),
    "hasNoPrefix": GLStore.has_prefix({"name": 1}, "address_"),
}
print(json.dumps(out))
''';

Iterable<String> lines(String s) => s.split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty);

Future<Directory> generate(Map<String, dynamic> config, String source) async {
  final directory = Directory.systemTemp.createTempSync('python_null_presence');
  File('${directory.path}/schema.graphql').writeAsStringSync(source);
  File('${directory.path}/config.json').writeAsStringSync(jsonEncode({
    'schemaPaths': ['schema.graphql'],
    'outputDir': 'generated',
    ...config,
  }));
  final main = await Isolate.resolvePackageUri(Uri.parse('package:graphlink/src/main.dart'));
  final result = Process.runSync(Platform.resolvedExecutable, ['run', File.fromUri(main!).path, '-c', 'config.json'],
      workingDirectory: directory.path);
  expect(result.exitCode, 0, reason: '${result.stderr}${result.stdout}');
  return directory;
}

Map<String, dynamic> run(Directory directory, String script) {
  File('${directory.path}/main.py').writeAsStringSync(script);
  final result = Process.runSync('python3', ['main.py'], workingDirectory: directory.path, environment: {'PYTHONPATH': directory.path});
  expect(result.exitCode, 0, reason: '${result.stderr}${result.stdout}');
  return jsonDecode((result.stdout as String).trim().split('\n').last) as Map<String, dynamic>;
}

void main() {
  late GLParser g;
  late PythonSerializer serializer;
  late String input;
  late String type;

  setUp(() {
    g = GLParser()..parse(schema);
    serializer = PythonSerializer(g);
    input = serializer.doSerializeInputDefinition(g.inputs['UserFilter']!);
    type = serializer.doSerializeTypeDefinition(g.types['User']!);
  });

  group('generated source of a client input and type', () {
    test('to_json writes a nullable field when it has a value or was set', () {
      expect(lines(input), containsAllInOrder([
        'def to_json(self) -> Dict[str, Any]:',
        '"id": self.id,',
        '**({"name": self.name} if self.name is not None or "name" in self.model_fields_set else {}),',
      ]));
    });

    test('from_json passes only the keys it has', () {
      expect(lines(type), contains('**({"name": json["name"]} if "name" in json else {}),'));
      expect(lines(type), contains('id=json["id"],'));
    });

    test('a tracked field keeps its declaration and default', () {
      expect(lines(input), containsAll(['name: Optional[str] = None', 'limit: Optional[int] = 10']));
    });
  });

  group('classes that keep their output', () {
    test('a oneOf input keeps filtering nulls', () {
      final pick = serializer.doSerializeInputDefinition(g.inputs['Pick']!);
      expect(pick, contains('if v is not None'));
      expect(pick, isNot(contains('model_fields_set')));
    });

    test('a server type is unchanged', () {
      final server = GLParser(mode: CodeGenerationMode.server)..parse(schema);
      final out = PythonSerializer(server);
      final user = out.doSerializeTypeDefinition(server.types['User']!);
      expect(user, isNot(contains('model_fields_set')));
    });
  });

  group('generated behaviour of client classes', () {
    late Directory directory;
    late Map<String, dynamic> out;
    late Map<String, dynamic> mutable;
    late String color;

    setUpAll(() async {
      directory = await generate({
        'mode': 'client',
        'clientConfig': {
          'python': {
            'httpAdapter': 'none',
            'wsAdapter': 'none',
            'immutableTypeFields': false,
            'generateAllFieldsFragments': true,
            'autoGenerateQueries': true
          }
        },
      }, schema);
      color = File('${directory.path}/generated/enums/color.py').readAsStringSync();
      out = run(directory, clientScript);
      mutable = run(directory, mutableScript);
    });

    tearDownAll(() => directory.deleteSync(recursive: true));

    test('the unknown value of an enum fails with a plain error and needs no store runtime', () {
      expect(color, contains('raise ValueError("Color.unknownValue__ cannot be serialized")'));
      expect(color, isNot(contains('GLDbException')));
    });

    test('to_json leaves out an omitted field and writes an explicit null', () {
      expect(out['omitted'], {'id': '1', 'limit': 10});
      expect(out['null'], {'id': '1', 'limit': 10, 'name': null});
      expect(out['value'], {'id': '1', 'limit': 10, 'name': 'a'});
      expect(out['fieldsSetOmitted'], ['id']);
      expect(out['fieldsSetNull'], ['id', 'name']);
    });

    test('enum, list and nested input fields follow the same rule', () {
      expect(out['enumNull'], {'id': '1', 'limit': 10, 'color': null});
      expect(out['listNull'], {'id': '1', 'limit': 10, 'tags': null});
      expect(out['nestedNull'], {'id': '1', 'limit': 10, 'sub': null});
      expect(out['nestedOmitted'], {'id': '1', 'limit': 10, 'sub': {'id': '2', 'limit': 10}});
    });

    test('from_json keeps the difference between a missing key and a null value', () {
      expect(out['fromEmptySet'], ['id']);
      expect(out['fromEmpty'], {'id': '1', 'limit': 10});
      expect(out['fromNull'], {'id': '1', 'name': null, 'limit': null, 'tags': null, 'color': null, 'sub': null});
      expect(out['userFromEmpty'], {'id': '1'});
      expect(out['userFromNull'], {'id': '1', 'name': null, 'sub': null, 'tags': null, 'color': null});
      expect(out['userFromValues'], {'id': '1', 'name': 'n', 'sub': {'a': 1}, 'tags': ['x'], 'color': 'RED'});
    });

    test('a default applies when omitted and not when null', () {
      expect(out['defaultOmitted'], 10);
      expect(out['defaultNull'], isNull);
      expect(out['fromDefault'], 10);
      expect(out['fromDefaultNull'], isNull);
    });

    test('a field assigned None after construction is written as null', () {
      expect(mutable['before'], {'id': '1', 'limit': 10});
      expect(mutable['after'], {'id': '1', 'limit': 10, 'name': null});
    });

    test('model_copy(update=) records the updated keys', () {
      expect(out['copyToNull'], {'id': '1', 'limit': 10, 'name': null});
      expect(out['copyToNullSet'], ['id', 'name']);
      expect(out['copyOther'], {'id': '1', 'limit': 10, 'name': 'b'});
    });

    test('a oneOf input still omits its unset members', () {
      expect(out['oneOf'], {'a': 'x'});
      expect(out['oneOfNull'], {'a': 'x'});
    });
  });

  group('generated behaviour of entities', () {
    late Directory directory;
    late Map<String, dynamic> out;
    late String user;
    late String input;

    setUpAll(() async {
      directory = await generate({
        'mongodbConfig': {'python': <String, dynamic>{}},
      }, storeSchema);
      user = File('${directory.path}/generated/types/user.py').readAsStringSync();
      input = File('${directory.path}/generated/inputs/user_input.py').readAsStringSync();
      out = run(directory, storeScript);
    });

    tearDownAll(() => directory.deleteSync(recursive: true));

    const id = {r'$glOid': '5f1d7f3e8f1b2c3d4e5f6a7b'};

    test('the columns field is written for a value and as every column key for an explicit null', () {
      expect(lines(user), containsAllInOrder([
        '**({".columns.address_": (None if self.address is None else self.address.to_store())} if self.address is not None else {}),',
        '**({"address_street": None, "address_city": None} if self.address is None and "address" in self.model_fields_set else {})',
      ]));
    });

    test('from_store reads the columns only when a key has the prefix', () {
      expect(user, contains('if GLStore.has_prefix(json, "address_") else {})'));
    });

    test('a document input writes every column key as null', () {
      expect(lines(input), containsAllInOrder([
        'if self.address is None and "address" in self.model_fields_set:',
        'document["address_street"] = None',
        'document["address_city"] = None',
      ]));
    });

    test('to_store leaves out an omitted field and writes an explicit null', () {
      expect(out['entityOmitted'], {'_id': id});
      expect(out['entityNull'], {'_id': id, 'name': null});
      expect(out['entityValue'], {'_id': id, 'name': 'n'});
      expect(out['entityListNull'], {'_id': id, 'tags': null});
    });

    test('from_store keeps the difference between a missing key and a null value', () {
      expect(out['entityFromMissingSet'], ['id']);
      expect(out['entityFromMissing'], {'_id': id});
      expect(out['entityFromNull'], {'_id': id, 'name': null});
      expect(out['entityFromValue'], {'_id': id, 'name': 'n'});
    });

    test('a columns field', () {
      expect(out['columnsOmitted'], {'_id': id});
      expect(out['columnsNull'], {'_id': id, 'address_street': null, 'address_city': null});
      expect(out['columnsValue'], {'_id': id, 'address_street': 's', 'address_city': 'c'});
      expect(out['columnsFromMissing'], {'_id': id});
      expect(out['columnsFromMissingSet'], isNot(contains('address')));
      expect(out['columnsFromNull'], {'_id': id, 'address_street': null, 'address_city': null});
      expect(out['columnsFromValue'], {'_id': id, 'address_street': 's', 'address_city': 'c'});
    });

    test('a document input follows the same rule', () {
      expect(out['inputOmitted'], isEmpty);
      expect(out['inputNull'], {'name': null});
      expect(out['inputValue'], {'name': 'n'});
      expect(out['inputColumnsNull'], {'address_street': null, 'address_city': null});
      expect(out['inputColumnsValue'], {'address_street': 's'});
    });

    test('has_prefix tells a key with the prefix from one without', () {
      expect(out['hasPrefix'], isTrue);
      expect(out['hasNoPrefix'], isFalse);
    });
  });
}
