import 'dart:convert';
import 'dart:io';

import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/generators/database_generator.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:test/test.dart';

const schema = '''
type User @glEntity(name: "users") {
  id: ID! @glId
  name: String
  nick: String
  tags: [String!]
  address: Address @glField(storage: COLUMNS)
}
type Address { street: String! city: String }
input AddressInput { street: String! city: String }
input UserFilter @glFilter(entity: "User") { id: ID name: String }
input UserPatch @glPatch(entity: "User") { name: String nick: String }
input UserInput { name: String nick: String address: AddressInput }
extend type Query { findUsers(filter: UserFilter): [User!]! @glData(entity: "User") }
extend type Mutation {
  createUser(user: UserInput!): ID! @glData(entity: "User")
  patchUsers(filter: UserFilter!, patch: UserPatch!): GLUpdateResult! @glData(entity: "User")
}
''';

const script = r'''
import 'dart:convert';
import 'package:db/generated/client/graph_link_store.dart';
import 'package:db/generated/types/user.dart';
import 'package:db/generated/inputs/user_filter.dart';
import 'package:db/generated/inputs/user_patch.dart';
import 'package:db/generated/inputs/user_input.dart';
import 'package:db/generated/inputs/address_input.dart';
import 'package:db/generated/types/address.dart';

Object? attempt(Object? Function() run) {
  try {
    return run();
  } on GLDbException catch (e) {
    return {'GLDbException': e.message};
  }
}

void main() {
  final out = <String, Object?>{
    'filterOmitted': UserFilter().toStore(),
    'filterNull': UserFilter(name: null).toStore(),
    'filterValue': UserFilter(name: 'a').toStore(),
    'patchOmitted': attempt(() => UserPatch().toStore()),
    'patchNull': UserPatch(name: null).toStore(),
    'patchMixed': UserPatch(name: null, nick: 'n').toStore(),
    'inputOmitted': UserInput().toStore(),
    'inputNull': UserInput(name: null).toStore(),
    'entityOmitted': User(id: '5f1d7f3e8f1b2c3d4e5f6a7b').toStore(),
    'entityNull': User(id: '5f1d7f3e8f1b2c3d4e5f6a7b', name: null).toStore(),
    'entityFromStoreMissing': User.fromStore({'_id': {r'$glOid': '5f1d7f3e8f1b2c3d4e5f6a7b'}}).toStore(),
    'columnsOmitted': User(id: '5f1d7f3e8f1b2c3d4e5f6a7b').toStore(),
    'columnsNull': User(id: '5f1d7f3e8f1b2c3d4e5f6a7b', address: null).toStore(),
    'columnsValue': User(id: '5f1d7f3e8f1b2c3d4e5f6a7b', address: Address(street: 's', city: 'c')).toStore(),
    'columnsFromMissing': User.fromStore({'_id': {r'$glOid': '5f1d7f3e8f1b2c3d4e5f6a7b'}}).toStore(),
    'columnsFromNull': User.fromStore({'_id': {r'$glOid': '5f1d7f3e8f1b2c3d4e5f6a7b'}, 'address_street': null, 'address_city': null}).toStore(),
    'columnsFromValue': User.fromStore({'_id': {r'$glOid': '5f1d7f3e8f1b2c3d4e5f6a7b'}, 'address_street': 's', 'address_city': 'c'}).toStore(),
    'columnsInputOmitted': UserInput().toStore(),
    'columnsInputNull': UserInput(address: null).toStore(),
    'columnsInputValue': UserInput(address: AddressInput(street: 's')).toStore(),
    'entityFromStoreNull': User.fromStore({'_id': {r'$glOid': '5f1d7f3e8f1b2c3d4e5f6a7b'}, 'name': null}).toStore(),
  };
  print(jsonEncode(out));
}
''';

const oid = {r'$glOid': '5f1d7f3e8f1b2c3d4e5f6a7b'};

void main() {
  late Directory directory;
  late Map<String, dynamic> out;
  late String user;
  late String input;

  setUpAll(() async {
    directory = Directory.systemTemp.createTempSync('null_presence');
    final config = GeneratorConfig.fromJson({
      'outputDir': 'lib/generated',
      'mongodbConfig': {'dart': {'packageName': 'db'}},
    });
    final parser = createGrammar(config)..parse(schema, validate: false);
    parser.parse(buildExtraGql(parser, config)!);
    final previous = Directory.current;
    Directory.current = directory;
    try {
      await generateDatabaseClasses(parser, config, DateTime.now());
    } finally {
      Directory.current = previous;
    }
    final generated = user = File('${directory.path}/lib/generated/types/user.dart').readAsStringSync();
    input = File('${directory.path}/lib/generated/inputs/user_input.dart').readAsStringSync();
    final imports = RegExp(r"^import '(.*)';", multiLine: true).allMatches(generated).map((m) => m.group(1)!).toList();
    expect(imports.where((i) => i.startsWith('package:db/')), isNotEmpty);
    expect(imports.where((i) => i.contains('//') || i.contains('/var/') || i.contains(directory.path)), isEmpty);
    File('${directory.path}/pubspec.yaml').writeAsStringSync('name: db\nenvironment:\n  sdk: ">=3.0.0 <4.0.0"\n');
    File('${directory.path}/main.dart').writeAsStringSync(script);
    final get = Process.runSync(Platform.resolvedExecutable, ['pub', 'get', '--offline'], workingDirectory: directory.path);
    expect(get.exitCode, 0, reason: '${get.stderr}${get.stdout}');
    final run = Process.runSync(Platform.resolvedExecutable, ['run', 'main.dart'], workingDirectory: directory.path);
    expect(run.exitCode, 0, reason: '${run.stderr}${run.stdout}');
    out = jsonDecode((run.stdout as String).trim().split('\n').last) as Map<String, dynamic>;
  });

  tearDownAll(() => directory.deleteSync(recursive: true));


  Iterable<String> lines(String source) => source.split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty);

  group('generated source of a columns field', () {
    test('toStore writes the columns only for a value and every column key for an explicit null', () {
      expect(lines(user), containsAllInOrder([
        'if (address != null) \'.columns.address_\': address?.toStore(),',
        'if (address == null && _glNullSet.contains(\'address\')) ...{\'address_street\': null, \'address_city\': null},',
      ]));
    });

    test('fromStore passes the sentinel when no key has the prefix', () {
      expect(user, contains('address: GLStore.hasPrefix(json, "address_") ? (GLStore.field('));
      expect(user, contains(': _absent,'));
    });

    test('a document input writes every column key as null', () {
      expect(lines(input), containsAllInOrder([
        'if (address == null && _glNullSet.contains(\'address\')) {',
        'document[\'address_street\'] = null;',
        'document[\'address_city\'] = null;',
      ]));
    });
  });

  test('a filter leaves out an omitted field and filters on an explicit null', () {
    expect(out['filterOmitted'], isEmpty);
    expect(out['filterNull'], {'name': null});
    expect(out['filterValue'], {'name': 'a'});
  });

  test('a patch leaves out an omitted field and sets an explicit null', () {
    expect(out['patchOmitted'], {'GLDbException': contains('The patch changes nothing')});
    expect(out['patchNull'], {r'$set': {'name': null}});
    expect(out['patchMixed'], {r'$set': {'name': null, 'nick': 'n'}});
  });

  test('a document leaves out an omitted field and stores an explicit null', () {
    expect(out['inputOmitted'], isEmpty);
    expect(out['inputNull'], {'name': null});
  });

  test('an entity keeps the difference through toStore and fromStore', () {
    expect(out['entityOmitted'], {'_id': oid});
    expect(out['entityNull'], {'_id': oid, 'name': null});
    expect(out['entityFromStoreMissing'], {'_id': oid});
    expect(out['entityFromStoreNull'], {'_id': oid, 'name': null});
  });

  test('a columns field writes no key when omitted and every column as null when explicit null', () {
    expect(out['columnsOmitted'], {'_id': oid});
    expect(out['columnsNull'], {'_id': oid, 'address_street': null, 'address_city': null});
    expect(out['columnsValue'], {'_id': oid, 'address_street': 's', 'address_city': 'c'});
  });

  test('a columns field read back keeps missing, null and value apart', () {
    expect(out['columnsFromMissing'], {'_id': oid});
    expect(out['columnsFromNull'], {'_id': oid, 'address_street': null, 'address_city': null});
    expect(out['columnsFromValue'], {'_id': oid, 'address_street': 's', 'address_city': 'c'});
  });

  test('a document input with a columns member follows the same rule', () {
    expect(out['columnsInputOmitted'], isEmpty);
    expect(out['columnsInputNull'], {'address_street': null, 'address_city': null});
    expect(out['columnsInputValue'], {'address_street': 's'});
  });
}
