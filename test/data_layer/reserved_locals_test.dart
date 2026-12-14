import 'dart:io';

import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/generators/database_generator.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:graphlink/src/io_utils.dart';
import 'package:test/test.dart';

const _schemas = [
  ['users.graphql', 'users_operations.graphql'],
  ['native.graphql', 'native_operations.graphql'],
  ['native_writes.graphql', 'native_writes_operations.graphql'],
];

const _plainLocals = [
  'variables', 'result', 'documents', 'document', 'bound', 'found', 'decoded', 'where', 'store', 'update', 'changes', 'item', 'id',
  'ids', 'stored', 'items', 'sorted', 'upsertedId', 'upserted_id',
];

String _declaration(String language, String name) {
  switch (language) {
    case 'dart':
      return '\\b(?:final|var|const)\\s+$name\\b';
    case 'kotlin':
      return '\\b(?:val|var)\\s+$name\\b|[{(,]\\s*$name\\s*->';
    case 'typescript':
      return '\\b(?:const|let|var)\\s+$name\\b|\\(\\s*$name\\s*\\)\\s*=>';
    case 'java':
      return '[\\w>\\]]\\s+$name\\s*=[^=]|\\b$name\\s*->|for\\s*\\([^)]*\\s$name\\s*:';
    case 'python':
      return '^\\s*$name\\s*(?::[^=\\n]+)?=[^=]|\\bfor\\s+$name\\s+in\\b';
    default:
      return '\\b$name\\b(?:\\s*,\\s*\\w+)*\\s*:=|\\bvar\\s+$name\\b';
  }
}

final clientFile = RegExp(r'(?:queries|mutations)', caseSensitive: false);

void main() {
  const languages = {
    'dart': {'packageName': 'db'},
    'java': {'packageName': 'com.example.db'},
    'kotlin': {'packageName': 'com.example.db'},
    'typescript': <String, dynamic>{},
    'python': <String, dynamic>{},
    'go': {'packageName': 'db'},
  };
  for (final entry in languages.entries) {
    for (final schema in _schemas) {
      test('${entry.key}: a data operation of ${schema.first} writes only reserved locals', () async {
        final directory = Directory.systemTemp.createTempSync('reserved_locals');
        try {
          final config = GeneratorConfig.fromJson({
            'outputDir': directory.path,
            'typeMappings': {'DateTime': 'String'},
            'mongodbConfig': {entry.key: entry.value},
          });
          lastGeneratedFiles.clear();
          final text = [for (final name in schema) File('data_integration_tests/schema/$name').readAsStringSync()]
              .join('\n')
              .replaceAll('  order: Order @glResolved(by: ["orderId"])\n', '')
              .replaceAll(' order { id status total items { sku qty addedAt priority note { text } } paidAt createdAt }', '')
              .replaceAll('@glData(nativeFile: "native/revenue_by_customer.json")',
                  '@glData(native: \"\"\"\n${File('data_integration_tests/schema/native/revenue_by_customer.json').readAsStringSync()}\n\"\"\")');
          final parser = createGrammar(config)..parse(text, validate: false);
          parser.parse(buildExtraGql(parser, config)!);
          final paths = await generateDatabaseClasses(parser, config, DateTime.now());
          final operations = [
            for (final path in paths.where((path) => clientFile.hasMatch(path.split('/').last))) File(path).readAsStringSync(),
          ].join('\n');
          expect(operations, isNotEmpty);
          for (final name in _plainLocals) {
            final matches = RegExp(_declaration(entry.key, name), multiLine: true).allMatches(operations).map((m) => m.group(0)).toList();
            expect(matches, isEmpty, reason: 'a local named "$name" is written without the reserved prefix');
          }
        } finally {
          directory.deleteSync(recursive: true);
        }
      });
    }
  }

  test('go: a composite key extractor writes only reserved names, whatever its fields are called', () async {
    final directory = Directory.systemTemp.createTempSync('reserved_locals');
    try {
      final config = GeneratorConfig.fromJson({
        'outputDir': directory.path,
        'typeMappings': {'DateTime': 'String'},
        'mongodbConfig': {'go': {'packageName': 'db'}},
      });
      lastGeneratedFiles.clear();
      final text = [
        for (final name in ['resolved.graphql', 'resolved_operations.graphql']) File('data_integration_tests/schema/$name').readAsStringSync(),
      ].join('\n');
      final parser = createGrammar(config)..parse(text, validate: false);
      parser.parse(buildExtraGql(parser, config)!);
      final paths = await generateDatabaseClasses(parser, config, DateTime.now());
      final generated = [for (final path in paths.where((path) => clientFile.hasMatch(path.split('/').last))) File(path).readAsStringSync()].join('\n');
      final extractors = RegExp(r'func\((\w+) map\[string\]any\) \(\w+Key, bool, error\) \{(.*?)\n\t+return \w+Key\{(.*?)\}, true, nil', dotAll: true)
          .allMatches(generated)
          .toList();
      expect(extractors, isNotEmpty);
      for (final extractor in extractors) {
        expect(extractor.group(1), startsWith('gl'));
        for (final declaration in RegExp(r'^\s*(.+?) :=', multiLine: true).allMatches(extractor.group(2)!)) {
          expect(declaration.group(1)!.split(', ').every((name) => name.startsWith('gl')), isTrue, reason: declaration.group(0));
        }
      }
    } finally {
      directory.deleteSync(recursive: true);
    }
  });
}
