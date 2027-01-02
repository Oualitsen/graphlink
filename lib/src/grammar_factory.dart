import 'package:graphlink/src/model/gl_union_support.dart';
import 'package:graphlink/src/serializers/typescript/typescript_serializer.dart';
import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/constants.dart';
import 'package:graphlink/src/model/gl_collection_imports.dart';
import 'package:graphlink/src/model/gl_queries.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/model/reserved_words.dart';
import 'package:graphlink/src/naming_convention.dart';
import 'package:graphlink/src/serializers/code_generation_mode.dart';
import 'package:graphlink/src/serializers/java/java_imports.dart';

/// Reserved-word set for the target language. Only languages whose serializer
/// reads [GLField.codeName] should return a non-empty set. T
Set<String> _reservedWordsFor(GeneratorConfig config) {
  final lang = config.getMode() == CodeGenerationMode.server
      ? config.serverConfig!.language
      : config.clientConfig!.language;
  if (lang is DartClientConfig) return dartReservedWords;
  if (lang is JavaClientConfig || lang is SpringServerConfig) {
    return javaReservedWords;
  }
  if (lang is KotlinClientConfig || lang is KotlinSpringServerConfig) {
    return kotlinReservedWords;
  }
  if (lang is SwiftClientConfig) return swiftReservedWords;
  if (lang is PythonClientConfig || lang is AriadneServerConfig) return pythonReservedWords;
  if (lang is GoClientConfig) return goReservedWords;
  // TypeScript accesses fields as object properties; reserved words are legal
  // there, so fields need no sanitizing (parameters are handled separately,
  // see [_parameterReservedWordsFor]).
  return const {};
}

/// Parameter/binding-position reserved words for the target language. Differs
/// from [_reservedWordsFor] only for TypeScript, where reserved words are legal
/// as object-property names (fields) but illegal as parameter / destructuring
/// identifiers. Returning `null` lets [GLParser] default it to [reservedWords].
NamingConvention _namingConventionFor(GeneratorConfig config) {
  final lang = config.getMode() == CodeGenerationMode.server
      ? config.serverConfig!.language
      : config.clientConfig!.language;
  if (lang is DartClientConfig) return NamingConvention.dart;
  if (lang is JavaClientConfig || lang is SpringServerConfig) return NamingConvention.java;
  if (lang is KotlinClientConfig || lang is KotlinSpringServerConfig) return NamingConvention.kotlin;
  if (lang is SwiftClientConfig) return NamingConvention.swift;
  if (lang is PythonClientConfig || lang is AriadneServerConfig) return NamingConvention.python;
  if (lang is GoClientConfig) return NamingConvention.go;
  // TypeScript / Express Apollo
  return NamingConvention.typescript;
}

Set<String> _reservedTypeNamesFor(GeneratorConfig config) {
  final lang = config.getMode() == CodeGenerationMode.server
      ? config.serverConfig!.language
      : config.clientConfig!.language;
  if (lang is DartClientConfig) return dartReservedTypeNames;
  if (lang is JavaClientConfig || lang is SpringServerConfig) return javaReservedTypeNames;
  if (lang is KotlinClientConfig || lang is KotlinSpringServerConfig) return kotlinReservedTypeNames;
  if (lang is SwiftClientConfig) return swiftReservedTypeNames;
  if (lang is PythonClientConfig || lang is AriadneServerConfig) return pythonReservedTypeNames;
  if (lang is GoClientConfig) return const {};
  return typescriptReservedTypeNames;
}

Set<String>? _parameterReservedWordsFor(GeneratorConfig config) {
  final lang = config.getMode() == CodeGenerationMode.server
      ? config.serverConfig!.language
      : config.clientConfig!.language;
  if (lang is TypeScriptClientConfig || lang is TypeScriptApolloServerConfig) {
    return typescriptParameterReservedWords;
  }
  return null;
}

/// `List`/`Map` import strings for the target language. Only Java needs an
/// explicit import for its collection types (`java.util.List`/`java.util.Map`);
/// Kotlin, Dart, and TypeScript use built-in collection types, so they
/// contribute no imports here.
GLCollectionImports _collectionImportsFor(GeneratorConfig config) {
  final lang = config.getMode() == CodeGenerationMode.server
      ? config.serverConfig!.language
      : config.clientConfig!.language;
  if (lang is JavaClientConfig || lang is SpringServerConfig) {
    return const GLCollectionImports(
      listImport: JavaImports.list,
      mapImport: JavaImports.map,
    );
  }
  return GLCollectionImports.none;
}

GLParser createGrammar(GeneratorConfig config) {
  final mode = config.getMode();
  if (mode == CodeGenerationMode.server) {
    return GLParser(
      mode: mode,
      naming: _namingConventionFor(config),
      identityFields: config.identityFields,
      reservedWords: _reservedWordsFor(config),
      parameterReservedWords: _parameterReservedWordsFor(config),
      reservedTypeNames: _reservedTypeNamesFor(config),
      collectionImports: _collectionImportsFor(config),
      scalarCodecs: config.scalarCodecs,
      includeNulls: config.includeNulls,
      storeIncludeNulls: config.mongodbConfig?.includeNulls,
      mapperAsClass: config.mapperAsClass,
    )..unknownScalarType = config.unknownScalarType;
  }
  final lang = config.clientConfig!.language;
  return GLParser(
    mode: mode,
    naming: _namingConventionFor(config),
    reservedWords: _reservedWordsFor(config),
    parameterReservedWords: _parameterReservedWordsFor(config),
    reservedTypeNames: _reservedTypeNamesFor(config),
    identityFields: config.identityFields,
    disableCache: config.disableCache,
    includeNulls: config.includeNulls,
    storeIncludeNulls: config.mongodbConfig?.includeNulls,
    restNullableSuffix: config.restNullableSuffix,
    restNullable: config.restNullable,
    collectionImports: _collectionImportsFor(config),
    scalarCodecs: config.scalarCodecs,
    generateAllFieldsFragments: lang.generateAllFieldsFragments,
    nullableFieldsRequired: lang.nullableFieldsRequired,
    tolerantEnums: !lang.strictEnums,
    generateMappers: lang.generateMappers,
    mapperAsClass: config.mapperAsClass,
    persistedQueries: lang.persistedQueries == PersistedQueriesMode.apq,
    persistedQueriesUseGet: lang.persistedQueriesUseGet,
    autoGenerateQueries: lang.autoGenerateQueries,
    autoGenerateQueriesFor: lang.autoGenerateQueriesFor == null ? null : {
      GLQueryType.query: lang.autoGenerateQueriesFor!.queries,
      GLQueryType.mutation: lang.autoGenerateQueriesFor!.mutations,
      GLQueryType.subscription: lang.autoGenerateQueriesFor!.subscriptions,
    },
    defaultAlias: lang.defaultAlias,
    operationNameAsParameter: lang.operationNameAsParameter,
    captureErrors: lang.captureErrors,
    autoQueryArgumentLimit: lang.autoGenerateQueriesArgumentLimit,
    maxFragmentBodySize: lang.maxFragmentBodySize,
  )
    ..unknownScalarType = config.unknownScalarType
    ..storeSerialization = config.databaseOnly
    ..unionSupport = _unionSupportFor(config);
}

GLUnionSupport _unionSupportFor(GeneratorConfig config) {
  if (!config.databaseOnly) return GLUnionSupport.none;
  final lang = config.clientConfig!.language;
  if (lang is PythonClientConfig) return GLUnionSupport.any;
  if (lang is! TypeScriptClientConfig) return GLUnionSupport.none;
  const primitives = {'string', 'number', 'boolean', 'bigint'};
  final typeMap = {...typeScriptDefaultTypes, ...?config.typeMappings};
  return GLUnionSupport.primitives((scalar) => primitives.contains(typeMap[scalar] ?? config.unknownScalarType));
}

String? buildExtraGql(GLParser parser, GeneratorConfig config) {
  if (parser.mode != CodeGenerationMode.client) return null;
  final lang = config.clientConfig!.language;
  final parts = [
    if (lang is JavaClientConfig) ...[
      javaJsonEncoderDecorder,
      if (parser.operationNameAsParameter) javaClientAdapterWithParamSync else javaClientAdapterNoParamSync,
      javaGraphLinkWebSocketAdapter,
    ],
    if (lang is KotlinClientConfig) ...[
      kotlinJsonEncoderDecoder,
      kotlinClientAdapterGql,
    ],
    if (config.mongodbConfig != null) mongoResultTypes,
  ];
  return parts.isEmpty ? null : parts.join();
}
