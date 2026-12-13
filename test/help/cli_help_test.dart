import 'dart:io';

import 'package:graphlink/src/cli_help.dart';
import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/help/help_catalog.dart';
import 'package:graphlink/src/help/help_topic.dart';
import 'package:test/test.dart';

const _usage = '-c, --config  Path to the config file';

Iterable<MapEntry<List<String>, HelpTopic>> _topics(HelpTopic topic, [List<String> path = const []]) sync* {
  yield MapEntry(path, topic);
  for (final child in topic.children) {
    yield* _topics(child, [...path, child.name]);
  }
}

String _help(List<String> words, {bool ai = false}) => buildHelp(words, ai: ai, flagUsage: _usage).text;

void main() {
  group('topics', () {
    test('the catalog covers every client language, server framework and the data layer', () {
      final root = buildHelpCatalog();
      expect(root.children.map((c) => c.name), ['client', 'server', 'mongo']);
      expect(root.child('client')!.children.map((c) => c.name),
          ['dart', 'java', 'kotlin', 'typescript', 'swift', 'python', 'go']);
      expect(root.child('server')!.children.map((c) => c.name),
          ['spring', 'kotlinSpring', 'expressApollo', 'nestApollo', 'fastapiAriadne', 'djangoAriadne', 'openapi']);
    });

    test('a topic is found by its name, an alias, any case and with a dash', () {
      for (final words in [
        ['server', 'express'],
        ['SERVER', 'expressApollo'],
        ['server', 'nest'],
        ['server', 'kotlin-spring'],
        ['client', 'ts'],
        ['mongodb'],
        ['data-layer'],
      ]) {
        expect(buildHelp(words, ai: false, flagUsage: _usage).found, isTrue, reason: words.join(' '));
      }
    });

    test('an unknown topic lists the known ones and is not found', () {
      final result = buildHelp(['client', 'cobol'], ai: false, flagUsage: _usage);
      expect(result.found, isFalse);
      expect(result.text, contains("Unknown help topic 'cobol' under 'glink client'"));
      expect(result.text, contains('dart, java, kotlin, typescript, swift, python, go'));
    });
  });

  group('human help', () {
    test('the overview points agents to -aih and lists the topics', () {
      final text = _help([]);
      expect(text, contains('-aih'));
      expect(text, contains('glink client'));
      expect(text, contains('glink server'));
      expect(text, contains('glink mongo'));
      expect(text, contains(_usage));
    });

    test('a language topic shows its required options, choices and defaults', () {
      final text = _help(['client', 'java']);
      expect(text, contains('packageName*'));
      expect(text, contains('one of: blocking | reactor | rxjava3 | mutiny  (default blocking)'));
      expect(text, contains('strictEnums  bool  (default false)'));
      expect(text, contains('Config key: clientConfig.java'));
    });

    test('the data layer has its own page', () {
      final text = _help(['mongo']);
      expect(text, contains('mongodbConfig'));
      expect(text, contains('@glEntity'));
      expect(text, contains('generateAdapters'));
    });
  });

  group('AI help', () {
    test('is compact: one line per option, with the facts an agent needs', () {
      final text = _help(['client', 'java'], ai: true);
      expect(text, startsWith('# glink client java'));
      expect(text, contains('- packageName (string, required):'));
      expect(text, contains('- asyncStyle (string, default blocking, one of blocking|reactor|rxjava3|mutiny):'));
      expect(text, contains('rules:'));
      expect(text, contains('llms-full.txt'));
    });

    test('the overview says how to run glink and where each topic is', () {
      final text = _help([], ai: true);
      expect(text, contains('run: glink -c glink.json'));
      expect(text, contains('glink -aih client'));
      expect(text, contains('glink -aih mongo'));
    });

    test('a topic with children lists them under their own path', () {
      expect(_help(['server'], ai: true), contains('glink server -aih expressApollo'));
    });
  });

  group('the help follows the config', () {
    final source = File('lib/src/config.dart').readAsStringSync();

    Set<String> keysOf(String className) {
      final start = source.indexOf('class $className ');
      expect(start, greaterThanOrEqualTo(0), reason: className);
      final end = source.indexOf('\nclass ', start + 1);
      final body = source.substring(start, end == -1 ? source.length : end);
      return {for (final m in RegExp(r"json\['(\w+)'\]").allMatches(body)) m.group(1)!};
    }

    const configClasses = {
      'client dart': 'DartClientConfig',
      'client java': 'JavaClientConfig',
      'client kotlin': 'KotlinClientConfig',
      'client typescript': 'TypeScriptClientConfig',
      'client swift': 'SwiftClientConfig',
      'client python': 'PythonClientConfig',
      'client go': 'GoClientConfig',
      'server spring': 'SpringServerConfig',
      'server kotlinSpring': 'KotlinSpringServerConfig',
      'server expressApollo': 'ExpressApolloServerConfig',
      'server nestApollo': 'NestApolloServerConfig',
      'server fastapiAriadne': 'FastapiAriadneServerConfig',
      'server djangoAriadne': 'DjangoAriadneServerConfig',
    };
    const readThroughHelpers = {'persistedQueries', 'persistedQueriesUseGet'};

    configClasses.forEach((path, className) {
      test('$path documents every option $className reads, and no other', () {
        var topic = buildHelpCatalog();
        for (final word in path.split(' ')) {
          topic = topic.child(word)!;
        }
        final documented = topic.options.map((o) => o.key).toSet();
        final read = keysOf(className);
        final isClient = path.startsWith('client');
        expect(documented.difference({...read, if (isClient) ...readThroughHelpers}), isEmpty,
            reason: 'documented but not read by $className');
        expect(read.difference(documented), isEmpty, reason: 'read by $className but not documented');
      });
    });

    test('every example is a config glink accepts', () {
      for (final entry in _topics(buildHelpCatalog())) {
        final example = entry.value.example;
        if (example == null) continue;
        expect(() => GeneratorConfig.fromJson(example), returnsNormally, reason: entry.key.join(' '));
      }
    });

    test('the data layer example is a data-layer-only config', () {
      final config = GeneratorConfig.fromJson(buildHelpCatalog().child('mongo')!.example!);
      expect(config.databaseOnly, isTrue);
    });

    test('every topic renders in both forms', () {
      for (final entry in _topics(buildHelpCatalog())) {
        for (final ai in [false, true]) {
          final result = buildHelp(entry.key, ai: ai, flagUsage: _usage);
          expect(result.found, isTrue, reason: entry.key.join(' '));
          expect(result.text, isNotEmpty);
        }
      }
    });
  });
}
