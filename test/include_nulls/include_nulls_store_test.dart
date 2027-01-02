import 'dart:io';

import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/generators/database_generator.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:test/test.dart';

const _schema = '''
type User @glEntity(name: "users") @glJson(toJson: true, fromJson: true) {
  id: ID! @glId
  name: String
  nick: String @glIncludeNulls
  off: String @glIncludeNulls(if: false)
}
input UserInput { name: String nick: String @glIncludeNulls off: String @glIncludeNulls(if: false) }
type Mutation { createUser(user: UserInput!): ID! @glData(entity: "User") }
''';

typedef _Guard = String Function(String name);

class _Language {
  final Map<String, dynamic> config;
  final String type;
  final String? input;
  final String toJson;
  final String toStore;
  final _Guard entityGuard;
  final _Guard inputGuard;

  const _Language(this.config,
      {required this.type,
      required this.input,
      required this.toJson,
      required this.toStore,
      required this.entityGuard,
      required this.inputGuard});
}

String _capitalized(String name) => '${name[0].toUpperCase()}${name.substring(1)}';

final _languages = <String, _Language>{
  'java': _Language({'packageName': 'db'},
      type: 'types/User.java',
      input: 'inputs/UserInput.java',
      toJson: 'toJson() {',
      toStore: 'toStore() {',
      entityGuard: (n) => 'if ($n != null) {',
      inputGuard: (n) => 'if (this.$n != null) {'),
  'kotlin': _Language({'packageName': 'db'},
      type: 'types/User.kt',
      input: 'inputs/UserInput.kt',
      toJson: 'fun toJson()',
      toStore: 'fun toStore()',
      entityGuard: (n) => 'this.$n?.let {',
      inputGuard: (n) => 'if (this.$n != null) {'),
  'dart': _Language({'packageName': 'db'},
      type: 'types/user.dart',
      input: 'inputs/user_input.dart',
      toJson: 'toJson() {',
      toStore: 'toStore() {',
      entityGuard: (n) => 'if ($n != null)',
      inputGuard: (n) => 'if ($n != null) {'),
  'typescript': _Language({},
      type: 'types/user.ts',
      input: 'inputs/user-input.ts',
      toJson: 'function toJson(',
      toStore: 'function toStore(',
      entityGuard: (n) => 'obj.$n != null ?',
      inputGuard: (n) => 'if (obj.$n != null) {'),
  'python': _Language({},
      type: 'types/user.py',
      input: 'inputs/user_input.py',
      toJson: 'def to_json(',
      toStore: 'def to_store(',
      entityGuard: (n) => 'if self.$n is not None else',
      inputGuard: (n) => 'if self.$n is not None:'),
  'swift': _Language({'moduleName': 'Db'},
      type: 'Types/User.swift',
      input: null,
      toJson: 'func toJson()',
      toStore: 'func toStore()',
      entityGuard: (n) => 'if let $n = $n {',
      inputGuard: (n) => ''),
  'go': _Language({'packageName': 'db'},
      type: 'user.go',
      input: 'user_input.go',
      toJson: ') ToJson()',
      toStore: ') ToStore()',
      entityGuard: (n) => 'if v.${_capitalized(n)} != nil {',
      inputGuard: (n) => 'if v.${_capitalized(n)} != nil {'),
};

final _directories = <Directory>[];

Future<Map<String, String>> _generate(String language, {required bool api, bool? store}) async {
  // Kept until the end: a generation deletes the files of the one before it.
  final directory = Directory.systemTemp.createTempSync('include_nulls_store');
  _directories.add(directory);
  final config = GeneratorConfig.fromJson({
    'outputDir': directory.path,
    'includeNulls': api,
    'mongodbConfig': {language: _languages[language]!.config, if (store != null) 'includeNulls': store},
  });
  final parser = createGrammar(config)..parse(_schema, validate: false);
  parser.parse(buildExtraGql(parser, config)!);
  final paths = await generateDatabaseClasses(parser, config, DateTime.now());
  // The header of a file may carry the time it was written.
  return {
    for (final path in paths)
      path.substring(directory.path.length + 1): File(path).readAsStringSync().replaceAll(directory.path, '').split('\n').where((l) => !l.contains('GENERATED')).join('\n')
  };
}

/// The text of one method: from its signature to the next one.
String _method(String source, String signature) {
  final start = source.indexOf(signature);
  expect(start, isNonNegative, reason: signature);
  final next = RegExp(r'(from(_)?([Jj]son|[Ss]tore)|[Tt]o(_)?([Jj]son|[Ss]tore))\(').allMatches(source, start + signature.length);
  return source.substring(start, next.isEmpty ? source.length : next.first.start);
}

Set<String> _leftOut(String method, _Guard guard) => {
      for (final name in ['name', 'nick', 'off'])
        if (method.contains(guard(name))) name
    };

void main() {
  tearDownAll(() {
    for (final directory in _directories) {
      directory.deleteSync(recursive: true);
    }
  });

  for (final entry in _languages.entries) {
    final name = entry.key;
    final language = entry.value;

    group(name, () {
      for (final api in [false, true]) {
        final store = !api;
        test('includeNulls $api for JSON and $store for the store', () async {
          final files = await _generate(name, api: api, store: store);
          Set<String> expected(bool includeNulls) => includeNulls ? {'off'} : {'name', 'off'};
          final type = files[language.type]!;
          expect(_leftOut(_method(type, language.toJson), language.entityGuard), expected(api), reason: 'toJson');
          expect(_leftOut(_method(type, language.toStore), language.entityGuard), expected(store), reason: 'toStore');
          if (language.input != null) {
            expect(_leftOut(_method(files[language.input]!, language.toStore), language.inputGuard), expected(store),
                reason: 'toStore of an input');
          }
        });
      }

      test('without the setting the output is that of the top-level one', () async {
        for (final includeNulls in [false, true]) {
          expect(await _generate(name, api: includeNulls), await _generate(name, api: includeNulls, store: includeNulls));
        }
      });
    });
  }
}
