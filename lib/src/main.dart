import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:glob/glob.dart';
import 'package:glob/list_local_fs.dart';
import 'package:graphlink/src/cli_help.dart';
import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/generators/database_generator.dart';
import 'package:graphlink/src/generators/dart_client_generator.dart';
import 'package:graphlink/src/generators/go_client_generator.dart';
import 'package:graphlink/src/generators/java_client_generator.dart';
import 'package:graphlink/src/generators/kotlin_client_generator.dart';
import 'package:graphlink/src/generators/python_client_generator.dart';
import 'package:graphlink/src/generators/server_generator.dart';
import 'package:graphlink/src/generators/swift_client_generator.dart';
import 'package:graphlink/src/generators/typescript_client_generator.dart';
import 'package:graphlink/src/gl_grammar_io.dart' as grammar_io;
import 'package:graphlink/src/grammar_factory.dart';
import 'package:graphlink/src/io_utils.dart';
import 'package:graphlink/src/model/internal_directive_declarations.dart';
import 'package:graphlink/src/model/skipped_auto_query.dart';
import 'package:graphlink/src/serializers/code_generation_mode.dart';
import 'package:graphlink/src/utils.dart';
import 'package:yaml/yaml.dart';

export 'package:graphlink/src/generators/dart_client_generator.dart' show generateDartClientClasses;
export 'package:graphlink/src/generators/go_client_generator.dart' show generateGoClientClasses;
export 'package:graphlink/src/generators/java_client_generator.dart' show generateJavaClientClasses;
export 'package:graphlink/src/generators/kotlin_client_generator.dart' show generateKotlinClientClasses;
export 'package:graphlink/src/generators/python_client_generator.dart' show generatePythonClientClasses;
export 'package:graphlink/src/generators/server_generator.dart' show generateServerClasses;
export 'package:graphlink/src/generators/swift_client_generator.dart' show generateSwiftClientClasses;
export 'package:graphlink/src/generators/typescript_client_generator.dart' show generateTypeScriptClientClasses;
export 'package:graphlink/src/config.dart' show KotlinClientConfig, KotlinWsAdapter, SwiftClientConfig, SwiftWsAdapter;
export 'package:graphlink/src/grammar_factory.dart' show createGrammar, buildExtraGql;
export 'package:graphlink/src/io_utils.dart' show writeToFile, cleanUpObsoleteFiles;

extension on YamlMap {
  Map<String, dynamic> toMap() => Map.fromEntries(
        entries.map((e) => MapEntry(e.key as String, _convertYaml(e.value))),
      );
}

dynamic _convertYaml(dynamic value) {
  if (value is YamlMap) return value.toMap();
  if (value is YamlList) return value.map(_convertYaml).toList();
  return value;
}

const String appVersion =
    String.fromEnvironment('version', defaultValue: 'dev');

Future<void> main(List<String> arguments) async {
  final parser = ArgParser()
    ..addOption(
      'config',
      abbr: 'c',
      help: 'Path to the config file (.json, .yaml, or .yml)',
    )
    ..addFlag(
      'watch',
      abbr: 'w',
      help: 'Watch schema files for changes',
      negatable: false,
    )
    ..addOption(
      'debounce',
      help: 'Milliseconds to wait after the last schema change before regenerating (with --watch)',
      defaultsTo: '500',
    )
    ..addFlag(
      'print-directives',
      help: 'Print the declarations of every GraphLink directive (for your IDE) and exit',
      negatable: false,
    )
    ..addFlag(
      'version',
      abbr: 'v',
      help: 'Print version',
      negatable: false,
    )
    ..addFlag(
      'help',
      abbr: 'h',
      help: 'Show this help. Topics: client [language], server [framework], mongo',
      negatable: false,
    )
    ..addFlag(
      'ai-help',
      help: 'Show the help written for AI agents (-aih, takes the same topics)',
      negatable: false,
    );

  // `-aih` is not an abbreviation args can express: it would parse as -a -i -h.
  final args = parser.parse(arguments.where((a) => a != '-aih').toList());
  final aiHelp = arguments.contains('-aih') || args['ai-help'] as bool;

  final watch = args['watch'] as bool;
  final debounceMs = int.tryParse(args['debounce'] as String);
  if (debounceMs == null || debounceMs < 0) {
    stderr.writeln('❌ --debounce must be a non-negative integer (milliseconds)');
    exit(1);
  }

  if (args['print-directives'] as bool) {
    stdout.write(directiveDeclarationsForIde());
    exit(0);
  }

  if (args['version'] as bool) {
    stdout.writeln('glink v$appVersion');
    exit(0);
  }

  if (aiHelp || args['help'] as bool) {
    final help = buildHelp(args.rest, ai: aiHelp, flagUsage: parser.usage);
    (help.found ? stdout : stderr).write(help.text);
    exit(help.found ? 0 : 1);
  }

  final configPath = args['config'] as String? ?? _findDefaultConfig();
  if (configPath == null) {
    stdout.write('''
Usage: glink generate [options]

Options:
${parser.usage}
''');
    exit(1);
  }
  final configFile = File(configPath);

  if (!await configFile.exists()) {
    stderr.writeln('❌ Config file not found at: $configPath');
    exit(1);
  }

  final raw = await configFile.readAsString();
  Map<String, dynamic> json;
  try {
    final isYaml = configPath.endsWith('.yaml') || configPath.endsWith('.yml');
    if (isYaml) {
      json = (loadYaml(raw) as YamlMap).toMap();
    } else {
      json = jsonDecode(raw) as Map<String, dynamic>;
    }
  } on FormatException catch (e) {
    stderr.writeln('❌ Invalid JSON in $configPath: ${e.message}');
    exit(1);
  } catch (e) {
    stderr.writeln('❌ Failed to parse config $configPath: $e');
    exit(1);
  }

  late GeneratorConfig config;
  try {
    config = GeneratorConfig.fromJson(json);
    if (!['server', 'client'].contains(config.mode)) {
      stderr.writeln('❌ Error parsing config: mode must be one of "server" or "client"');
    }
  } catch (e) {
    stderr.writeln('❌ Error parsing config: $e');
    exit(1);
  }
  if (config.schemaPaths.isEmpty) {
    stderr.writeln('❌ schema_paths is empty, please provide at least one file');
    exit(1);
  }

  if (watch) {
    watchAndGenerate(config, debounce: Duration(milliseconds: debounceMs));
  } else {
    await handleGeneration(config);
  }
}

String? _findDefaultConfig() {
  const candidates = ['glink.json', 'glink.yaml', 'glink.yml'];
  var dir = Directory.current;
  while (true) {
    for (final name in candidates) {
      final file = File('${dir.path}/$name');
      if (file.existsSync()) return file.path;
    }
    final parent = dir.parent;
    if (parent.path == dir.path) return null; // filesystem root
    dir = parent;
  }
}

void watchAndGenerate(GeneratorConfig config, {required Duration debounce}) {
  final lastModifiedMap = <String, DateTime>{};

  List<File> resolveWatchedFiles() {
    final files = <File>{};
    for (final pattern in config.schemaPaths) {
      files.addAll(Glob(pattern).listSync().whereType<File>());
    }
    return files.toList();
  }

  final watchedFiles = resolveWatchedFiles();
  for (final file in watchedFiles) {
    if (file.existsSync()) {
      lastModifiedMap[file.path] = file.lastModifiedSync();
    } else {
      stderr.writeln('❌ Schema file "${file.path}" not found');
      exit(1);
    }
  }

  var running = false;
  var rerunQueued = false;
  Timer? debounceTimer;

  Future<void> regenerate() async {
    if (running) {
      rerunQueued = true;
      return;
    }
    running = true;
    try {
      await handleGeneration(config, watching: true);
    } finally {
      running = false;
    }
    if (rerunQueued) {
      rerunQueued = false;
      debounceTimer?.cancel();
      debounceTimer = Timer(debounce, regenerate);
    }
  }

  void scheduleRegeneration() {
    debounceTimer?.cancel();
    debounceTimer = Timer(debounce, regenerate);
  }

  regenerate();

  Timer.periodic(const Duration(seconds: 1), (timer) {
    var changed = false;

    for (final file in resolveWatchedFiles()) {
      try {
        final modified = file.lastModifiedSync();
        final previous = lastModifiedMap[file.path];
        if (previous == null) {
          stdout.writeln('🆕 New matching file detected: ${file.path}');
        } else if (modified.isAfter(previous)) {
          stdout.writeln('🔄 Detected change in: ${file.path}');
        } else {
          continue;
        }
        lastModifiedMap[file.path] = modified;
        changed = true;
      } catch (_) {}
    }

    if (changed) scheduleRegeneration();
  });
}

Future<void> handleGeneration(GeneratorConfig config, {bool watching = false}) async {
  resetWriteCount();
  final now = DateTime.now();
  final filePaths = <String>[];
  for (final pattern in config.schemaPaths) {
    final files = Glob(pattern).listSync().whereType<File>().toList();
    if (files.isEmpty) {
      stderr.writeln('❌ No schema files matched "$pattern"');
      if (watching) return;
      exit(1);
    }
    filePaths.addAll(files.map((f) => f.path));
  }

  final grammar = createGrammar(config);
  try {
    final extra = buildExtraGql(grammar, config);
    final logicalFiles =
        await Future.wait(filePaths.map((p) => grammar_io.readLogicalFile(p)));
    grammar_io.parseFiles(grammar, logicalFiles, extraGql: extra);

    final skippedByConflict = <String, List<SkippedAutoQuery>>{};
    for (final skipped in grammar.skippedAutoQueries) {
      final conflict = skipped.conflict;
      if (conflict != null) {
        skippedByConflict.putIfAbsent(conflict.abstractType, () => []).add(skipped);
        continue;
      }
      if (skipped.shadowedByCustom) {
        stderr.writeln(
          '⚠ Auto-generated ${skipped.type.name} "${skipped.name}" skipped: '
          'a custom ${skipped.type.name} with the same name exists.',
        );
        continue;
      }
      stderr.writeln(
        '⚠ Auto-generated ${skipped.type.name} "${skipped.name}" skipped: '
        '${skipped.count} propagated args exceed the limit of ${skipped.cap}. '
        'Write a custom query with a narrower selection, or raise '
        'autoGenerateQueriesArgumentLimit in your config.',
      );
    }
    for (final entry in skippedByConflict.entries) {
      final conflict = entry.value.first.conflict!;
      final names = entry.value.map((s) => s.name).toList();
      final shown = names.take(5).join(', ');
      final more = names.length > 5 ? ' and ${names.length - 5} more' : '';
      stderr.writeln(
        '⚠ ${names.length} auto-generated operation(s) skipped ($shown$more): they reach '
        '"${entry.key}", where ${conflict.description}, and GraphQL servers reject a selection of both. '
        'Write a custom operation that selects the fields you need and gives one of them an alias '
        '(... on ${conflict.secondMember} { other: ${conflict.field} }), or give the fields the same type in the schema.',
      );
    }

    final mode = config.getMode();
    if (config.databaseOnly) {
      await generateDatabaseClasses(grammar, config, now);
    } else if (mode == CodeGenerationMode.server) {
      await generateServerClasses(grammar,  config, now);
    } else if (mode == CodeGenerationMode.client) {
      final lang = config.clientConfig!.language;
      if (lang is JavaClientConfig) {
        await generateJavaClientClasses(grammar, lang.packageName, config, now);
      } else if (lang is DartClientConfig) {
        await generateDartClientClasses(grammar, createPrifix(config.outputDir, lang.packageName ?? '') , config, now);
      } else if (lang is TypeScriptClientConfig) {
        await generateTypeScriptClientClasses(grammar, config, now);
      } else if (lang is KotlinClientConfig) {
        await generateKotlinClientClasses(grammar, lang.packageName, config, now);
      } else if (lang is SwiftClientConfig) {
        await generateSwiftClientClasses(grammar, config, now);
      } else if (lang is PythonClientConfig) {
        await generatePythonClientClasses(grammar, config, now);
      } else if (lang is GoClientConfig) {
        await generateGoClientClasses(grammar, config, now);
      }
    }
    stdout.writeln('✅ $writeCount file(s) written.');
  } catch (ex, st) {
    stderr.writeln(ex);
    stderr.writeln(st);
    if (!watching) exit(1);
  }
}
