import 'package:graphlink/src/serializers/java/java_data_resolver_serializer.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_resolved_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_entity_extension.dart';
import 'package:graphlink/src/model/gl_queries.dart';
import 'dart:io';

import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/generators/python_client_generator.dart';
import 'package:graphlink/src/io_utils.dart';
import 'package:graphlink/src/model/built_in_dirctive_definitions.dart';
import 'package:graphlink/src/model/gl_class_model.dart';
import 'package:graphlink/src/model/gl_token.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_store_extension.dart';
import 'package:graphlink/src/serializers/client_serializers/go/go_client_serializer.dart';
import 'package:graphlink/src/serializers/client_serializers/python/python_client_serializer.dart';
import 'package:graphlink/src/serializers/client_serializers/swift/swift_client_serializer.dart';
import 'package:graphlink/src/serializers/client_serializers/typescript/typescript_client_serializer.dart';
import 'package:graphlink/src/serializers/dart/dart_serializer.dart';
import 'package:graphlink/src/serializers/gl_serializer.dart';
import 'package:graphlink/src/serializers/go/go_serializer.dart';
import 'package:graphlink/src/serializers/java/java_serializer.dart';
import 'package:graphlink/src/serializers/kotlin/kotlin_serializer.dart';
import 'package:graphlink/src/serializers/python/python_serializer.dart';
import 'package:graphlink/src/serializers/store_runtime_constants.dart';
import 'package:graphlink/src/serializers/swift/swift_serializer.dart';
import 'package:graphlink/src/serializers/typescript/typescript_serializer.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_data_projection_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_filter_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_patch_extension.dart';
import 'package:graphlink/src/serializers/java/java_data_runtime_constants.dart';
import 'package:graphlink/src/serializers/java/java_data_serializer.dart';
import 'package:graphlink/src/serializers/kotlin/kotlin_data_resolver_serializer.dart';
import 'package:graphlink/src/serializers/kotlin/kotlin_data_runtime_constants.dart';
import 'package:graphlink/src/serializers/kotlin/kotlin_data_serializer.dart';
import 'package:graphlink/src/serializers/typescript/typescript_data_runtime_constants.dart';
import 'package:graphlink/src/serializers/python/python_data_runtime_constants.dart';
import 'package:graphlink/src/serializers/go/go_data_runtime_constants.dart';
import 'package:graphlink/src/serializers/go/go_data_serializer.dart';
import 'package:graphlink/src/serializers/dart/dart_data_runtime_constants.dart';
import 'package:graphlink/src/serializers/dart/dart_data_serializer.dart';
import 'package:graphlink/src/serializers/python/python_data_serializer.dart';
import 'package:graphlink/src/serializers/typescript/typescript_data_serializer.dart';
import 'package:graphlink/src/utils.dart';

/// Writes the database classes of a `mongodbConfig`: the entities, their embedded types and enums, with `toStore` /
/// `fromStore`, and the runtime those need.
Future<Set<String>> generateDatabaseClasses(GLParser parser, GeneratorConfig config, DateTime started) async {
  final language = config.mongodbConfig!.language;
  if (parser.resolvers.isNotEmpty && language is SwiftClientConfig) {
    final field = parser.resolvers.values.first;
    throw ParseException(
        '${field.entity.token}.${field.field.name.token}: $glResolved fields are only generated for Java, Kotlin, TypeScript, Python, Go and Dart so far',
        info: field.field.name);
  }
  final aggregations = parser.dataOperations.values.where((o) => o.aggregate != null);
  final aggregation = aggregations.isEmpty ? null : aggregations.first;
  if (aggregation != null && language is! DartClientConfig && language is! TypeScriptClientConfig && language is! PythonClientConfig &&
      language is! GoClientConfig &&
      language is! JavaClientConfig &&
      language is! KotlinClientConfig) {
    throw ParseException(
        '${aggregation.field.name.token}: aggregations are only generated for Dart, TypeScript, Python, Go, Java and Kotlin so far',
        info: aggregation.field.name);
  }
  final output = _DatabaseOutput(config.outputDir, hashComments: language is PythonClientConfig);
  if (language is JavaClientConfig) {
    _java(parser, config, language, output);
  } else if (language is KotlinClientConfig) {
    _kotlin(parser, config, language, output);
  } else if (language is DartClientConfig) {
    _dart(parser, config, language, output);
  } else if (language is TypeScriptClientConfig) {
    _typeScript(parser, config, output);
  } else if (language is PythonClientConfig) {
    _python(parser, config, output);
  } else if (language is SwiftClientConfig) {
    _swift(parser, config, language, output);
  } else if (language is GoClientConfig) {
    _go(parser, config, language, output);
  } else {
    throw ArgumentError('mongodbConfig does not support ${language.runtimeType}.');
  }
  final paths = (await Future.wait(output.files)).map((f) => f.path).toSet();
  stdout.writeln('Generated ${paths.length} files in ${formatElapsedTime(started)}');
  await cleanUpObsoleteFiles(paths);
  return paths;
}

class _DatabaseOutput {
  final String directory;
  final bool hashComments;
  final List<Future<File>> files = [];

  _DatabaseOutput(this.directory, {required this.hashComments});

  void add(String subdir, String fileName, String data, {String? packageName}) {
    if (data.trim().isEmpty) return;
    if (hashComments) {
      files.add(saveSource(data: data, path: '$directory/$subdir/$fileName', hashCommentSource: true));
      return;
    }
    files.add(writeToFile(
        data: data, fileName: fileName, subdir: subdir, imports: [], destinationDir: directory, packageName: packageName));
  }

  void addModels(GLParser parser, GLSerializer serializer,
      {required String enums, required String types, required String interfaces, String? packageName}) {
    for (final def in parser.storeEnums) {
      add(enums, serializer.getFileNameFor(def), serializer.serializeEnumDefinition(def), packageName: packageName);
    }
    final models = [...parser.storeTypes, if (serializer is JavaSerializer || serializer is KotlinSerializer || serializer is TypeScriptSerializer || serializer is PythonSerializer || serializer is DartSerializer) ...parser.projectedStoreTypes];
    for (final def in models) {
      add(types, serializer.getFileNameFor(def), serializer.serializeTypeDefinition(def), packageName: packageName);
    }
    for (final def in parser.interfacesOf(models)) {
      add(interfaces, serializer.getFileNameFor(def), serializer.serializeTypeDefinition(def), packageName: packageName);
    }
  }
}

void _java(GLParser parser, GeneratorConfig config, JavaClientConfig java, _DatabaseOutput output) {
  final warning = config.mongodbConfig!.javaRecordWarning;
  if (warning != null) stderr.writeln(warning);
  final serializer = JavaSerializer(parser,
      immutableInputFields: java.immutableInputFields,
      immutableTypeFields: java.immutableTypeFields,
      inputsAsRecords: config.mongodbConfig!.javaRecordsEnabled,
      typesAsRecords: config.mongodbConfig!.javaRecordsEnabled,
      jspecify: java.jspecify,
      typeMapOverrides: config.typeMappings ?? {},
      importPrefix: java.packageName);
  output.addModels(parser, serializer, enums: 'enums', types: 'types', interfaces: 'interfaces', packageName: java.packageName);
  output.add('client', 'GLStore.java', 'import java.math.BigDecimal;\nimport java.util.HashMap;\nimport java.util.Map;\nimport java.util.function.Supplier;\nimport java.util.regex.Matcher;\nimport java.util.regex.Pattern;\n$javaStoreRuntime',
      packageName: java.packageName);
  output.add('client', 'GLDbErrorKind.java', javaDbErrorKind, packageName: java.packageName);
  output.add('client', 'GLDbException.java', javaDbException, packageName: java.packageName);
  _javaClient(parser, serializer, java.packageName, output, adapters: config.mongodbConfig!.generateAdapters);
}

void _javaClient(GLParser parser, JavaSerializer serializer, String packageName, _DatabaseOutput output,
    {required bool adapters}) {
  _warnSkipped(parser);
  if (parser.generatedDataOperations.isEmpty) return;
  final data = JavaDataSerializer(serializer);
  void add(String subdir, String name, String content) =>
      output.add(subdir, '$name.java', content, packageName: packageName);

  for (final input in [...parser.filterInputs, ...parser.generatedComparisonTypes]) {
    add('inputs', input.codeName, serializer.serializeInputDefinition(input));
  }
  for (final input in [...parser.patchInputs, ...parser.generatedUpdateTypes.keys]) {
    add('inputs', input.codeName, serializer.serializeInputDefinition(input));
  }
  for (final input in parser.documentShapes.keys) {
    add('inputs', input.codeName, serializer.serializeInputDefinition(input));
  }
  for (final definition in parser.generatedStoreOnlyEnums) {
    add('enums', definition.codeName, data.serializeStoreEnum(definition));
  }
  for (final options in parser.optionsTypes.values) {
    add('inputs', options.name, data.serializeOptions(options));
  }
  for (final type in parser.writeResultTypes) {
    add('types', type.codeName, serializer.serializeTypeDefinition(type));
  }
  final interfaces = parser.resolverInterfaces;
  final modelPackages = ['types', if (parser.entityTypes.isNotEmpty) 'enums'];
  final resolvers = JavaDataResolverSerializer(data);
  for (final entry in interfaces.entries) {
    final name = parser.resolverInterfaceName(entry.key);
    add('resolvers', name, resolvers.serializeInterface(entry.key, entry.value, modelPackages));
    for (final call in entry.value) {
      if (call.resolver.keyClassName != null) {
        add('resolvers', call.resolver.keyClassName!, resolvers.serializeKeyClass(call.resolver, modelPackages));
      }
    }
  }
  for (final entry in javaResolverRuntime.entries) {
    final needed = entry.key == 'GLDbContext' || entry.key == 'GLSelection' ? interfaces.isNotEmpty : parser.resolvers.isNotEmpty;
    if (needed) add('client', entry.key, entry.value);
  }
  if (interfaces.isNotEmpty) {
    add('client', 'GraphLinkDataRows', data.serializeOperations('GraphLinkDataRows', parser.rowsOperations, _clientPackages(parser)));
  }
  final classes = _dataRoots(parser);
  for (final root in classes.values) {
    add('client', root.key, data.serializeOperations(root.key, root.value, _clientPackages(parser)));
  }
  add('client', 'GraphLinkDataClient', data.serializeClient(classes, [if (interfaces.isNotEmpty) 'resolvers']));
  for (final entry in javaDataRuntime.entries) {
    add('client', entry.key, entry.value);
  }
  if (adapters) add('adapters', 'GLMongoAdapter', 'import $packageName.client.GLDbAdapter;\nimport $packageName.client.GLDbErrorKind;\nimport $packageName.client.GLDbException;\n$javaMongoAdapter');
}

void _kotlin(GLParser parser, GeneratorConfig config, KotlinClientConfig kotlin, _DatabaseOutput output) {
  final serializer = KotlinSerializer(parser,
      inputsAsDataClass: kotlin.inputAsDataClass,
      typesAsDataClass: kotlin.typeAsDataClass,
      typeMapOverrides: config.typeMappings ?? {},
      importPrefix: kotlin.packageName);
  output.addModels(parser, serializer, enums: 'enums', types: 'types', interfaces: 'interfaces', packageName: kotlin.packageName);
  output.add('client', 'GLStore.kt', 'import java.math.BigDecimal\n$kotlinStoreRuntime', packageName: kotlin.packageName);
  output.add('client', 'GLDbException.kt', kotlinDbException, packageName: kotlin.packageName);
  _kotlinClient(parser, serializer, kotlin.packageName, output, adapters: config.mongodbConfig!.generateAdapters);
}

void _kotlinClient(GLParser parser, KotlinSerializer serializer, String packageName, _DatabaseOutput output,
    {required bool adapters}) {
  _warnSkipped(parser);
  if (parser.generatedDataOperations.isEmpty) return;
  final data = KotlinDataSerializer(serializer);
  void add(String subdir, String name, String content) => output.add(subdir, '$name.kt', content, packageName: packageName);

  for (final input in [...parser.filterInputs, ...parser.generatedComparisonTypes]) {
    add('inputs', input.codeName, serializer.serializeInputDefinition(input));
  }
  for (final input in [...parser.patchInputs, ...parser.generatedUpdateTypes.keys]) {
    add('inputs', input.codeName, serializer.serializeInputDefinition(input));
  }
  for (final input in parser.documentShapes.keys) {
    add('inputs', input.codeName, serializer.serializeInputDefinition(input));
  }
  for (final definition in parser.generatedStoreOnlyEnums) {
    add('enums', definition.codeName, data.serializeStoreEnum(definition));
  }
  for (final options in parser.optionsTypes.values) {
    add('inputs', options.name, data.serializeOptions(options));
  }
  for (final type in parser.writeResultTypes) {
    add('types', type.codeName, serializer.serializeTypeDefinition(type));
  }
  final interfaces = parser.resolverInterfaces;
  final modelPackages = ['types', if (parser.entityTypes.isNotEmpty) 'enums'];
  final resolvers = KotlinDataResolverSerializer(data);
  for (final entry in interfaces.entries) {
    add('resolvers', parser.resolverInterfaceName(entry.key), resolvers.serializeInterface(entry.key, entry.value, modelPackages));
    for (final call in entry.value) {
      if (call.resolver.keyClassName != null) {
        add('resolvers', call.resolver.keyClassName!, resolvers.serializeKeyClass(call.resolver, modelPackages));
      }
    }
  }
  for (final entry in kotlinResolverRuntime.entries) {
    final needed = entry.key == 'GLDbContext' || entry.key == 'GLSelection' ? interfaces.isNotEmpty : parser.resolvers.isNotEmpty;
    if (needed) add('client', entry.key, entry.value);
  }
  if (interfaces.isNotEmpty) {
    add('client', 'GraphLinkDataRows', data.serializeOperations('GraphLinkDataRows', parser.rowsOperations, _clientPackages(parser)));
  }
  final classes = <String, MapEntry<String, List<GLDataProjection>>>{};
  for (final root in _dataRoots(parser).entries) {
    classes[root.key] = root.value;
    add('client', root.value.key, data.serializeOperations(root.value.key, root.value.value, _clientPackages(parser)));
  }
  add('client', 'GraphLinkDataClient', data.serializeClient(classes, [if (interfaces.isNotEmpty) 'resolvers']));
  for (final entry in kotlinDataRuntime.entries) {
    add('client', entry.key, entry.value);
  }
  if (adapters) add('adapters', 'GLMongoAdapter', 'import $packageName.client.GLDbAdapter\nimport $packageName.client.GLDbErrorKind\nimport $packageName.client.GLDbException\n$kotlinMongoAdapter');
}

void _warnSkipped(GLParser parser) {
  final skipped = parser.skippedDataOperations;
  if (skipped.isNotEmpty) {
    stderr.writeln('⚠ ${skipped.length} database operation(s) not generated yet: ${skipped.join(', ')}');
  }
}

/// The sub-packages the classes of the client operations import.
List<String> _clientPackages(GLParser parser) => [
      'types',
      if (parser.resolverInterfaces.isNotEmpty || parser.enums.isNotEmpty) 'enums',
      if (parser.resolverInterfaces.isNotEmpty) 'resolvers',
      if (parser.filterInputs.isNotEmpty || parser.documentShapes.isNotEmpty || parser.optionsTypes.isNotEmpty) 'inputs',
    ];

/// The field of the client, the class name and the operations of each root that has some.
Map<String, MapEntry<String, List<GLDataProjection>>> _dataRoots(GLParser parser) => {
      for (final root in const {GLQueryType.query: 'queries', GLQueryType.mutation: 'mutations'}.entries)
        if (parser.generatedDataOperations.any((p) => p.query.type == root.key))
          root.value: MapEntry('GraphLinkData${root.value[0].toUpperCase()}${root.value.substring(1)}',
              parser.generatedDataOperations.where((p) => p.query.type == root.key).toList()),
    };

void _dart(GLParser parser, GeneratorConfig config, DartClientConfig dart, _DatabaseOutput output) {
  final serializer = DartSerializer(parser,
      typeMapOverrides: config.typeMappings ?? {}, importPrefix: createPrifix(config.outputDir, dart.packageName ?? ''));
  output.addModels(parser, serializer, enums: 'enums', types: 'types', interfaces: 'interfaces');
  output.add('client', 'graph_link_store.dart', dartStoreRuntime);
  _dartClient(parser, serializer, output, adapters: config.mongodbConfig!.generateAdapters);
}

void _dartClient(GLParser parser, DartSerializer serializer, _DatabaseOutput output, {required bool adapters}) {
  _warnSkipped(parser);
  if (parser.generatedDataOperations.isEmpty) return;
  final data = DartDataSerializer(serializer);
  void add(String subdir, String name, String content) => output.add(subdir, DartDataSerializer.fileName(name), content);

  for (final input in [...parser.filterInputs, ...parser.generatedComparisonTypes]) {
    add('inputs', input.codeName, serializer.serializeInputDefinition(input));
  }
  for (final input in [...parser.patchInputs, ...parser.generatedUpdateTypes.keys]) {
    add('inputs', input.codeName, serializer.serializeInputDefinition(input));
  }
  for (final input in parser.documentShapes.keys) {
    output.add('inputs', serializer.getFileNameFor(input), serializer.serializeInputDefinition(input));
  }
  for (final definition in parser.generatedStoreOnlyEnums) {
    add('enums', definition.codeName, data.serializeStoreEnum(definition));
  }
  for (final options in parser.optionsTypes.values) {
    add('inputs', options.name, data.serializeOptions(options));
  }
  for (final type in parser.writeResultTypes) {
    output.add('types', serializer.getFileNameFor(type), serializer.serializeTypeDefinition(type));
  }
  final interfaces = parser.resolverInterfaces;
  for (final entry in interfaces.entries) {
    add('resolvers', parser.resolverInterfaceName(entry.key), data.serializeResolverInterface(entry.key, entry.value));
    for (final call in entry.value) {
      if (call.resolver.keyClassName != null) add('resolvers', call.resolver.keyClassName!, data.serializeKeyClass(call.resolver));
    }
  }
  if (parser.resolvers.isNotEmpty) {
    output.add(
        'client',
        'graph_link_resolving.dart',
        data.runtimeFile('graph_link_resolving.dart',
            interfaces.isEmpty ? dartResolverRuntime : '$dartResolverRuntime\n$dartResolverContext'));
  }
  if (interfaces.isNotEmpty) {
    add('client', 'GraphLinkDataRows', data.serializeOperations('GraphLinkDataRows', parser.rowsOperations));
  }
  final classes = _dataRoots(parser);
  for (final root in classes.values) {
    add('client', root.key, data.serializeOperations(root.key, root.value));
  }
  add('client', 'GraphLinkDataClient', data.serializeClient(classes));
  output.add('client', 'graph_link_data.dart', dartDataRuntime);
  if (adapters) output.add('adapters', 'gl_mongo_adapter.dart', data.runtimeFile('gl_mongo_adapter.dart', dartMongoAdapter));
}

void _typeScript(GLParser parser, GeneratorConfig config, _DatabaseOutput output) {
  final serializer = TypeScriptSerializer(parser, typeMapOverrides: config.typeMappings ?? {}, importPrefix: '');
  final client = TypeScriptClientSerializer(parser, serializer);
  output.addModels(parser, serializer, enums: 'enums', types: 'types', interfaces: 'interfaces');
  output.add('client', 'graph-link-json${client.fileExtension}', serializer.serializeGlClass(GLClassModel(body: tsStoreJsonChecks)));
  output.add('client', 'graph-link-store.ts', typeScriptStoreRuntime);
  _typeScriptClient(parser, serializer, output, adapters: config.mongodbConfig!.generateAdapters);
}

void _typeScriptClient(GLParser parser, TypeScriptSerializer serializer, _DatabaseOutput output, {required bool adapters}) {
  _warnSkipped(parser);
  if (parser.generatedDataOperations.isEmpty) return;
  final data = TypeScriptDataSerializer(serializer);
  void add(String subdir, String name, String content) => output.add(subdir, TypeScriptDataSerializer.fileName(name), content);

  for (final input in [...parser.filterInputs, ...parser.generatedComparisonTypes]) {
    add('inputs', input.codeName, serializer.serializeInputDefinition(input));
  }
  for (final input in [...parser.patchInputs, ...parser.generatedUpdateTypes.keys]) {
    add('inputs', input.codeName, serializer.serializeInputDefinition(input));
  }
  for (final input in parser.documentShapes.keys) {
    output.add('inputs', serializer.getFileNameFor(input), serializer.serializeInputDefinition(input));
  }
  for (final definition in parser.generatedStoreOnlyEnums) {
    add('enums', definition.codeName, data.serializeStoreEnum(definition));
  }
  for (final options in parser.optionsTypes.values) {
    add('inputs', options.name, data.serializeOptions(options));
  }
  for (final type in parser.writeResultTypes) {
    output.add('types', serializer.getFileNameFor(type), serializer.serializeTypeDefinition(type));
  }
  final interfaces = parser.resolverInterfaces;
  for (final entry in interfaces.entries) {
    add('resolvers', parser.resolverInterfaceName(entry.key), data.serializeResolverInterface(entry.key, entry.value));
    for (final call in entry.value) {
      if (call.resolver.keyClassName != null) add('resolvers', call.resolver.keyClassName!, data.serializeKeyClass(call.resolver));
    }
  }
  if (parser.resolvers.isNotEmpty) {
    output.add('client', 'graph-link-resolving.ts',
        interfaces.isEmpty ? typeScriptResolverRuntime : '$typeScriptResolverRuntime\n$typeScriptResolverContext');
  }
  if (interfaces.isNotEmpty) {
    add('client', 'GraphLinkDataRows', data.serializeOperations('GraphLinkDataRows', parser.rowsOperations));
  }
  final classes = _dataRoots(parser);
  for (final root in classes.values) {
    add('client', root.key, data.serializeOperations(root.key, root.value));
  }
  add('client', 'GraphLinkDataClient', data.serializeClient(classes));
  output.add('client', 'graph-link-data.ts', typeScriptDataRuntime);
  if (adapters) output.add('adapters', 'gl-mongo-adapter.ts', typeScriptMongoAdapter);
}

void _python(GLParser parser, GeneratorConfig config, _DatabaseOutput output) {
  final serializer = PythonSerializer(parser, typeMapOverrides: config.typeMappings ?? {});
  final client = PythonClientSerializer(parser, serializer);
  final exports = <String>[];
  final models = <String>[];
  for (final def in parser.storeEnums) {
    exports.add(pythonExportLine('enums', serializer, def.codeName, def));
  }
  final types = [...parser.storeTypes, ...parser.projectedStoreTypes];
  for (final def in types) {
    exports.add(pythonExportLine('types', serializer, def.codeName, def));
    models.add(def.codeName);
  }
  final interfaces = parser.interfacesOf(types);
  for (final def in interfaces) {
    exports.add(pythonExportLine('interfaces', serializer, def.codeName, def));
  }
  output.addModels(parser, serializer, enums: 'enums', types: 'types', interfaces: 'interfaces');
  void runtime(String fileName, GLClassModel model) => output.add('client', fileName, serializer.serializeGlClass(model));
  runtime('graph_link_model.py', client.runtime.generateModelBaseFile());
  runtime('graph_link_json.py', GLClassModel(body: pythonStoreJsonChecks));
  output.add('client', 'graph_link_store.py', pythonStoreRuntime);
  final subdirs = {'enums', 'types', if (interfaces.isNotEmpty) 'interfaces', 'client'};
  _pythonClient(parser, serializer, output, exports, models, subdirs, adapters: config.mongodbConfig!.generateAdapters);
  for (final subdir in subdirs) {
    output.files.add(saveSource(data: '', path: '${output.directory}/$subdir/__init__.py', hashCommentSource: true));
  }
  output.files.add(saveSource(data: pythonBarrel(exports, models), path: '${output.directory}/__init__.py', hashCommentSource: true));
}

void _pythonClient(GLParser parser, PythonSerializer serializer, _DatabaseOutput output, List<String> exports, List<String> models,
    Set<String> subdirs,
    {required bool adapters}) {
  _warnSkipped(parser);
  if (parser.generatedDataOperations.isEmpty) return;
  final data = PythonDataSerializer(serializer);
  void add(String subdir, String name, String content, {bool model = false}) {
    output.add(subdir, PythonDataSerializer.fileName(name), content);
    exports.add('from .$subdir.${PythonDataSerializer.moduleName(name)} import $name');
    if (model) models.add(name);
    subdirs.add(subdir);
  }

  void addModel(String subdir, dynamic def, String content) {
    output.add(subdir, serializer.getFileNameFor(def), content);
    exports.add(pythonExportLine(subdir, serializer, def.codeName, def));
    models.add(def.codeName);
    subdirs.add(subdir);
  }

  for (final input in [...parser.filterInputs, ...parser.generatedComparisonTypes]) {
    add('inputs', input.codeName, serializer.serializeInputDefinition(input), model: true);
  }
  for (final input in [...parser.patchInputs, ...parser.generatedUpdateTypes.keys]) {
    add('inputs', input.codeName, serializer.serializeInputDefinition(input), model: true);
  }
  for (final input in parser.documentShapes.keys) {
    addModel('inputs', input, serializer.serializeInputDefinition(input));
  }
  for (final definition in parser.generatedStoreOnlyEnums) {
    add('enums', definition.codeName, data.serializeStoreEnum(definition));
  }
  for (final options in parser.optionsTypes.values) {
    add('inputs', options.name, data.serializeOptions(options));
  }
  for (final type in parser.writeResultTypes) {
    addModel('types', type, serializer.serializeTypeDefinition(type));
  }
  final interfaces = parser.resolverInterfaces;
  for (final entry in interfaces.entries) {
    add('resolvers', parser.resolverInterfaceName(entry.key), data.serializeResolverInterface(entry.key, entry.value));
    for (final call in entry.value) {
      if (call.resolver.keyClassName != null) add('resolvers', call.resolver.keyClassName!, data.serializeKeyClass(call.resolver));
    }
  }
  if (parser.resolvers.isNotEmpty) output.add('client', 'graph_link_resolving.py', pythonResolverRuntime);
  if (interfaces.isNotEmpty) {
    add('client', 'GraphLinkDataRows', data.serializeOperations('GraphLinkDataRows', parser.rowsOperations));
  }
  final classes = _dataRoots(parser);
  for (final root in classes.values) {
    add('client', root.key, data.serializeOperations(root.key, root.value));
  }
  add('client', 'GraphLinkDataClient', data.serializeClient(classes));
  output.add('client', 'graph_link_data.py', pythonDataRuntime);
  if (adapters) {
    output.add('adapters', 'gl_mongo_adapter.py', pythonMongoAdapter);
    subdirs.add('adapters');
  }
}

void _swift(GLParser parser, GeneratorConfig config, SwiftClientConfig swift, _DatabaseOutput output) {
  final serializer = SwiftSerializer(parser, typeMapOverrides: config.typeMappings ?? {}, importPrefix: swift.moduleName);
  final client = SwiftClientSerializer(parser, serializer);
  output.addModels(parser, serializer, enums: 'Enums', types: 'Types', interfaces: 'Interfaces');
  void runtime(String fileName, GLClassModel model) => output.add('Client', fileName, serializer.serializeGlClass(model));
  runtime('GraphLinkJson.swift', client.generateJsonFile());
  runtime('GraphLinkDecode.swift', client.generateDecodeFile());
  runtime('GraphLinkDecodeError.swift', const GLClassModel(body: swiftDbException));
  output.add('Client', 'GLStore.swift', 'import Foundation\n$swiftStoreRuntime');
}

void _go(GLParser parser, GeneratorConfig config, GoClientConfig go, _DatabaseOutput output) {
  final serializer = GoSerializer(parser, packageName: go.packageName, typeMapOverrides: config.typeMappings ?? {});
  final client = GoClientSerializer(parser, serializer);
  void add(GLToken token, String content) => _addGo(output, serializer.getFileNameFor(token), content);
  for (final def in parser.storeEnums) {
    add(def, serializer.serializeEnumDefinition(def));
  }
  final types = [...parser.storeTypes, ...parser.projectedStoreTypes];
  for (final def in [...types, ...parser.interfacesOf(types)]) {
    add(def, serializer.serializeTypeDefinition(def));
  }
  _addGo(output, 'graph_link_util.go', serializer.serializeGlClass(client.generateUtilFile()));
  _addGo(output, 'graph_link_store.go', serializer.serializeGlClass(GLClassModel(body: goStoreRuntime)));
  _goClient(parser, serializer, output, go.packageName, adapters: config.mongodbConfig!.generateAdapters);
}

void _goClient(GLParser parser, GoSerializer serializer, _DatabaseOutput output, String packageName, {required bool adapters}) {
  _warnSkipped(parser);
  if (parser.generatedDataOperations.isEmpty) return;
  final data = GoDataSerializer(serializer);
  void add(String name, String content) => _addGo(output, data.fileName(name), content);
  void runtime(String fileName, String content) => _addGo(output, fileName, 'package $packageName\n$content');

  for (final input in [...parser.filterInputs, ...parser.generatedComparisonTypes]) {
    add(input.codeName, serializer.serializeInputDefinition(input));
  }
  for (final input in [...parser.patchInputs, ...parser.generatedUpdateTypes.keys]) {
    add(input.codeName, serializer.serializeInputDefinition(input));
  }
  for (final input in parser.documentShapes.keys) {
    _addGo(output, serializer.getFileNameFor(input), serializer.serializeInputDefinition(input));
  }
  for (final definition in parser.generatedStoreOnlyEnums) {
    add(definition.codeName, data.serializeStoreEnum(definition));
  }
  for (final options in parser.optionsTypes.values) {
    add(options.name, data.serializeOptions(options));
  }
  for (final type in parser.writeResultTypes) {
    _addGo(output, serializer.getFileNameFor(type), serializer.serializeTypeDefinition(type));
  }
  final interfaces = parser.resolverInterfaces;
  for (final entry in interfaces.entries) {
    add(parser.resolverInterfaceName(entry.key), data.serializeResolverInterface(entry.key, entry.value));
    for (final call in entry.value) {
      if (call.resolver.keyClassName != null) add(call.resolver.keyClassName!, data.serializeKeyClass(call.resolver));
    }
  }
  if (parser.resolvers.isNotEmpty) {
    runtime('graph_link_resolving.go', interfaces.isEmpty ? goResolverRuntime : '$goResolverRuntime$goResolverContext');
  }
  if (interfaces.isNotEmpty) add('GraphLinkDataRows', data.serializeOperations('GraphLinkDataRows', parser.rowsOperations));
  final classes = _dataRoots(parser);
  for (final root in classes.values) {
    add(root.key, data.serializeOperations(root.key, root.value));
  }
  add('GraphLinkDataClient', data.serializeClient(classes));
  runtime('graph_link_data.go', goDataRuntime);
  if (adapters) runtime('gl_mongo_adapter.go', goMongoAdapter);
}

void _addGo(_DatabaseOutput output, String fileName, String content) =>
    output.files.add(saveSource(data: content, path: '${output.directory}/$fileName', typescriptSource: true));
