import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/serializers/code_generation_mode.dart';
import 'package:graphlink/src/serializers/typescript/typescript_serializer.dart';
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
import { User } from './generated/types/user.js';
import { UserFilter, defaultUserFilter } from './generated/inputs/user-filter.js';
import { Pick } from './generated/inputs/pick.js';

const show = (value: unknown): string => JSON.stringify(value, (_key, v) => (v === undefined ? '__undefined__' : v));
const keys = (value: object): string[] => Object.keys(value);

const out: Record<string, unknown> = {
  omitted: UserFilter.toJson({ id: '1' }),
  null: UserFilter.toJson({ id: '1', name: null }),
  undefinedValue: UserFilter.toJson({ id: '1', name: undefined }),
  value: UserFilter.toJson({ id: '1', name: 'a' }),
  enumNull: UserFilter.toJson({ id: '1', color: null }),
  listNull: UserFilter.toJson({ id: '1', tags: null }),
  nestedNull: UserFilter.toJson({ id: '1', sub: null }),
  nestedOmitted: UserFilter.toJson({ id: '1', sub: { id: '2' } }),
  fromEmptyKeys: keys(UserFilter.fromJson({ id: '1' })),
  fromEmpty: UserFilter.toJson(UserFilter.fromJson({ id: '1' })),
  fromNull: UserFilter.toJson(UserFilter.fromJson({ id: '1', name: null, limit: null, tags: null, color: null, sub: null })),
  userFromEmptyKeys: keys(User.fromJson({ id: '1' })),
  userFromEmpty: User.toJson(User.fromJson({ id: '1' })),
  userFromNull: User.toJson(User.fromJson({ id: '1', name: null, sub: null, tags: null, color: null })),
  userFromValues: User.toJson(User.fromJson({ id: '1', name: 'n', sub: { a: 1 }, tags: ['x'], color: 'RED' })),
  userFromNullKeys: keys(User.fromJson({ id: '1', name: null })),
  defaultOmitted: { ...defaultUserFilter, id: '1' },
  defaultNull: { ...defaultUserFilter, id: '1', limit: null },
  oneOf: Pick.toJson({ a: 'x' }),
  oneOfNull: Pick.toJson({ a: 'x', b: null }),
};
console.log(JSON.stringify(Object.fromEntries(Object.entries(out).map(([k, v]) => [k, JSON.parse(show(v))]))));
''';

const storeScript = r'''
import { GLStore } from './generated/client/graph-link-store.js';
import { User } from './generated/types/user.js';
import { UserInput } from './generated/inputs/user-input.js';

const id = '5f1d7f3e8f1b2c3d4e5f6a7b';
const stored = (extra: Record<string, unknown> = {}) => ({ _id: { $glOid: id }, ...extra });
const show = (value: unknown): unknown => JSON.parse(JSON.stringify(value, (_key, v) => (v === undefined ? '__undefined__' : v)));

const out: Record<string, unknown> = {
  entityOmitted: User.toStore({ id }),
  entityNull: User.toStore({ id, name: null }),
  entityValue: User.toStore({ id, name: 'n' }),
  entityListNull: User.toStore({ id, tags: null }),
  entityFromMissingKeys: Object.keys(User.fromStore(stored())),
  entityFromMissing: User.toStore(User.fromStore(stored())),
  entityFromNull: User.toStore(User.fromStore(stored({ name: null }))),
  entityFromValue: User.toStore(User.fromStore(stored({ name: 'n' }))),
  columnsOmitted: User.toStore({ id }),
  columnsNull: User.toStore({ id, address: null }),
  columnsValue: User.toStore({ id, address: { street: 's', city: 'c' } }),
  columnsFromMissing: User.toStore(User.fromStore(stored())),
  columnsFromMissingKeys: Object.keys(User.fromStore(stored())),
  columnsFromNull: User.toStore(User.fromStore(stored({ address_street: null, address_city: null }))),
  columnsFromValue: User.toStore(User.fromStore(stored({ address_street: 's', address_city: 'c' }))),
  inputOmitted: UserInput.toStore({}),
  inputNull: UserInput.toStore({ name: null }),
  inputValue: UserInput.toStore({ name: 'n' }),
  inputColumnsOmitted: UserInput.toStore({}),
  inputColumnsNull: UserInput.toStore({ address: null }),
  inputColumnsValue: UserInput.toStore({ address: { street: 's' } }),
  hasPrefix: GLStore.hasPrefix({ address_x: 1 }, 'address_'),
  hasNoPrefix: GLStore.hasPrefix({ name: 1 }, 'address_'),
};
console.log(JSON.stringify(Object.fromEntries(Object.entries(out).map(([k, v]) => [k, show(v)]))));
''';

const tsconfig = '''
{
  "compilerOptions": {
    "target": "ES2022",
    "module": "ESNext",
    "moduleResolution": "Bundler",
    "lib": ["ES2022", "DOM"],
    "strict": true,
    "allowImportingTsExtensions": true,
    "noEmit": true
  },
  "include": ["main.ts"]
}
''';

Iterable<String> lines(String s) => s.split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty);

final environment = {'PATH': '/opt/homebrew/bin:${Platform.environment['PATH']}'};

Future<String> repositoryRoot() async {
  final main = await Isolate.resolvePackageUri(Uri.parse('package:graphlink/src/main.dart'));
  return File.fromUri(main!).parent.parent.parent.path;
}

Future<Directory> generate(Map<String, dynamic> config, String source) async {
  final directory = Directory.systemTemp.createTempSync('typescript_null_presence');
  File('${directory.path}/schema.graphql').writeAsStringSync(source);
  File('${directory.path}/config.json').writeAsStringSync(jsonEncode({
    'schemaPaths': ['schema.graphql'],
    'outputDir': 'generated',
    ...config,
  }));
  final root = await repositoryRoot();
  final result = Process.runSync(Platform.resolvedExecutable, ['run', '$root/lib/src/main.dart', '-c', 'config.json'],
      workingDirectory: directory.path);
  expect(result.exitCode, 0, reason: '${result.stderr}${result.stdout}');
  return directory;
}

Future<Map<String, dynamic>> typecheckAndRun(Directory directory, String main) async {
  final toolsDirectory = '${await repositoryRoot()}/integration_tests/real/typescript_client_errors_tests_real/node_modules/.bin';
  File('${directory.path}/main.ts').writeAsStringSync(main);
  File('${directory.path}/tsconfig.json').writeAsStringSync(tsconfig);
  final check = Process.runSync('$toolsDirectory/tsc', ['--noEmit', '-p', 'tsconfig.json'], workingDirectory: directory.path, environment: environment);
  expect(check.exitCode, 0, reason: '${check.stdout}${check.stderr}');
  final bundle = Process.runSync('$toolsDirectory/esbuild', ['main.ts', '--bundle', '--platform=node', '--format=cjs', '--outfile=main.js', '--log-level=error'],
      workingDirectory: directory.path, environment: environment);
  expect(bundle.exitCode, 0, reason: '${bundle.stdout}${bundle.stderr}');
  final run = Process.runSync('node', ['main.js'], workingDirectory: directory.path, environment: environment);
  expect(run.exitCode, 0, reason: '${run.stderr}${run.stdout}');
  return jsonDecode((run.stdout as String).trim().split('\n').last) as Map<String, dynamic>;
}

const missing = '__undefined__';

void main() {
  late GLParser g;
  late TypeScriptSerializer serializer;
  late String input;
  late String type;

  setUp(() {
    g = GLParser()..parse(schema);
    serializer = TypeScriptSerializer(g, importPrefix: '');
    input = serializer.doSerializeInputDefinition(g.inputs['UserFilter']!);
    type = serializer.doSerializeTypeDefinition(g.types['User']!);
  });

  group('generated source of a client input and type', () {
    test('toJson writes a nullable field only when it is not undefined', () {
      expect(lines(input), containsAllInOrder([
        'export function toJson(obj: UserFilter): Record<string, unknown> {',
        '"id": obj.id,',
        '...(obj.name !== undefined ? { "name": obj.name } : {}),',
      ]));
      expect(lines(input), contains('...(obj.limit !== undefined ? { "limit": obj.limit } : {}),'));
    });

    test('fromJson leaves out a nullable field whose key is missing', () {
      expect(lines(type), containsAllInOrder([
        'export function fromJson(json: Record<string, unknown>): User {',
        '...(json["name"] !== undefined ? { name: json["name"] != null ? GraphLinkJson.expectString(json["name"], "User.name") : null } : {}),',
      ]));
    });

    test('a tracked field of a type is optional', () {
      expect(lines(type), containsAll(['readonly name?: string | null;', 'readonly id: string;']));
    });

    test('an input field stays optional', () {
      expect(lines(input), contains('name?: string | null;'));
    });
  });

  group('classes that keep their output', () {
    test('a oneOf input keeps filtering nulls', () {
      final pick = serializer.doSerializeInputDefinition(g.inputs['Pick']!);
      expect(pick, contains('filter(([, v]) => v != null)'));
      expect(pick, isNot(contains('!== undefined')));
    });

    test('a server type is unchanged', () {
      final server = GLParser(mode: CodeGenerationMode.server)..parse(schema);
      final out = TypeScriptSerializer(server, importPrefix: '');
      final user = out.doSerializeTypeDefinition(server.types['User']!);
      expect(user, contains('readonly name: string | null;'));
      expect(user, isNot(contains('!== undefined')));
    });
  });

  group('generated behaviour of client classes', () {
    late Directory directory;
    late Map<String, dynamic> out;
    late String color;

    setUpAll(() async {
      directory = await generate({
        'mode': 'client',
        'typeMappings': {'ID': 'string', 'String': 'string', 'Float': 'number', 'Int': 'number', 'Boolean': 'boolean', 'Null': 'null'},
        'clientConfig': {
          'typescript': {
            'httpAdapter': 'fetch',
            'immutableTypeFields': true,
            'optionalNullableInputFields': true,
            'generateAllFieldsFragments': true,
            'autoGenerateQueries': true
          }
        },
      }, schema);
      color = File('${directory.path}/generated/enums/color.ts').readAsStringSync();
      out = await typecheckAndRun(directory, clientScript);
    });

    tearDownAll(() => directory.deleteSync(recursive: true));

    test('the unknown value of an enum fails with a plain error and needs no store runtime', () {
      expect(color, contains('throw new Error(`Color.unknownValue__ cannot be serialized`);'));
      expect(color, isNot(contains('GLDbException')));
    });

    test('toJson leaves out an omitted field and writes an explicit null', () {
      expect(out['omitted'], {'id': '1'});
      expect(out['null'], {'id': '1', 'name': null});
      expect(out['undefinedValue'], {'id': '1'});
      expect(out['value'], {'id': '1', 'name': 'a'});
    });

    test('enum, list and nested input fields follow the same rule', () {
      expect(out['enumNull'], {'id': '1', 'color': null});
      expect(out['listNull'], {'id': '1', 'tags': null});
      expect(out['nestedNull'], {'id': '1', 'sub': null});
      expect(out['nestedOmitted'], {'id': '1', 'sub': {'id': '2'}});
    });

    test('fromJson keeps the difference between a missing key and a null value', () {
      expect(out['fromEmptyKeys'], ['id']);
      expect(out['fromEmpty'], {'id': '1'});
      expect(out['fromNull'], {'id': '1', 'name': null, 'limit': null, 'tags': null, 'color': null, 'sub': null});
      expect(out['userFromEmptyKeys'], ['id']);
      expect(out['userFromEmpty'], {'id': '1'});
      expect(out['userFromNull'], {'id': '1', 'name': null, 'sub': null, 'tags': null, 'color': null});
      expect(out['userFromValues'], {'id': '1', 'name': 'n', 'sub': {'a': 1}, 'tags': ['x'], 'color': 'RED'});
      expect(out['userFromNullKeys'], ['id', 'name']);
    });

    test('a default applies when omitted and not when null', () {
      expect(out['defaultOmitted'], {'limit': 10, 'id': '1'});
      expect(out['defaultNull'], {'limit': null, 'id': '1'});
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
        'mongodbConfig': {'typescript': <String, dynamic>{}},
        'typeMappings': {'ID': 'string'},
      }, storeSchema);
      user = File('${directory.path}/generated/types/user.ts').readAsStringSync();
      input = File('${directory.path}/generated/inputs/user-input.ts').readAsStringSync();
      out = await typecheckAndRun(directory, storeScript);
    });

    tearDownAll(() => directory.deleteSync(recursive: true));

    const id = {r'$glOid': '5f1d7f3e8f1b2c3d4e5f6a7b'};

    test('the columns field is written for a value and as every column key for an explicit null', () {
      expect(lines(user), containsAllInOrder([
        '...(obj.address != null ? { ".columns.address_": obj.address != null ? Address.toStore(obj.address) : obj.address } : {}),',
        '...(obj.address === null ? { "address_street": null, "address_city": null } : {}),',
      ]));
    });

    test('fromStore reads the columns only when a key has the prefix', () {
      expect(user, contains('...(GLStore.hasPrefix(json, "address_") ? { address:'));
    });

    test('a document input writes every column key as null', () {
      expect(lines(input), containsAllInOrder([
        'if (obj.address === null) {',
        'document["address_street"] = null;',
        'document["address_city"] = null;',
      ]));
    });

    test('toStore leaves out an omitted field and writes an explicit null', () {
      expect(out['entityOmitted'], {'_id': id});
      expect(out['entityNull'], {'_id': id, 'name': null});
      expect(out['entityValue'], {'_id': id, 'name': 'n'});
      expect(out['entityListNull'], {'_id': id, 'tags': null});
    });

    test('fromStore keeps the difference between a missing key and a null value', () {
      expect(out['entityFromMissingKeys'], ['id']);
      expect(out['entityFromMissing'], {'_id': id});
      expect(out['entityFromNull'], {'_id': id, 'name': null});
      expect(out['entityFromValue'], {'_id': id, 'name': 'n'});
    });

    test('a columns field', () {
      expect(out['columnsOmitted'], {'_id': id});
      expect(out['columnsNull'], {'_id': id, 'address_street': null, 'address_city': null});
      expect(out['columnsValue'], {'_id': id, 'address_street': 's', 'address_city': 'c'});
      expect(out['columnsFromMissing'], {'_id': id});
      expect(out['columnsFromMissingKeys'], isNot(contains('address')));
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

    test('hasPrefix tells a key with the prefix from one without', () {
      expect(out['hasPrefix'], isTrue);
      expect(out['hasNoPrefix'], isFalse);
    });
  });
}
