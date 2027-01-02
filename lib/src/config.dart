import 'package:graphlink/src/model/scalar_codec.dart';
import 'package:graphlink/src/serializers/code_generation_mode.dart';

enum DartHttpAdapter { http, dio, none }

enum RestQueryListStyle { repeat, comma }

enum RestFormNesting { dot, bracket }

T _enumFromJson<T extends Enum>(List<T> values, Object? raw, T fallback) {
  final text = raw?.toString().toLowerCase();
  for (final value in values) {
    if (value.name == text) return value;
  }
  return fallback;
}

enum TypeScriptHttpAdapter { fetch, axios, none }

enum PersistedQueriesMode { off, apq }

enum JavaRestHttpAdapter { jdk, none }

enum JavaWsAdapter { java11, okhttp, none }

/// Async style for the generated Java client. `blocking` keeps the existing
/// synchronous adapters; the reactive styles wrap operation results in the
/// library's deferred-single type (Mono/Single/Uni) and subscriptions in the
/// deferred-many type (Flux/Observable/Multi).
enum JavaAsyncStyle { blocking, reactor, rxjava3, mutiny }

/// HTTP transport for the generated reactive default adapter. `jdk` is the
/// universal `HttpClient.sendAsync` bridge (works with every reactive style,
/// zero extra dependency). `webclient` is Spring WebClient and is only valid
/// with [JavaAsyncStyle.reactor].
enum JavaReactiveHttpClient { jdk, webclient }

enum KotlinWsAdapter { okhttp, none }

/// WebSocket transport for the generated Swift client. `urlsession` uses
/// `URLSessionWebSocketTask` (Foundation, zero extra dependency — the only
/// option, mirroring Java's `java11` default). There is no HTTP-adapter enum
/// for Swift: `URLSession` is part of Foundation on every Apple platform plus
/// Linux (swift-corelibs-foundation), so there's nothing to choose between.
enum SwiftWsAdapter { urlsession, none }

enum JavaJsonCodec { jackson, gson, none }

enum PythonHttpAdapter { httpx, none }

enum PythonWsAdapter { websockets, none }

enum GoHttpAdapter { nethttp, none }

enum GoWsAdapter { coder, none }

// ── AutoGenerateQueriesFor ────────────────────────────────────────────────────

class AutoGenerateQueriesFor {
  final List<String> queries;
  final List<String> mutations;
  final List<String> subscriptions;

  const AutoGenerateQueriesFor({
    this.queries = const [],
    this.mutations = const [],
    this.subscriptions = const [],
  });

  bool get isEmpty => queries.isEmpty && mutations.isEmpty && subscriptions.isEmpty;

  factory AutoGenerateQueriesFor.fromJson(Map<String, dynamic> json) {
    return AutoGenerateQueriesFor(
      queries: List<String>.from(json['queries'] ?? []),
      mutations: List<String>.from(json['mutations'] ?? []),
      subscriptions: List<String>.from(json['subscriptions'] ?? []),
    );
  }
}

// ── Abstract base classes ────────────────────────────────────────────────────

abstract class ClientLanguageConfig {
  bool get generateAllFieldsFragments => true;
  bool get nullableFieldsRequired => false;
  bool get autoGenerateQueries => true;
  bool get operationNameAsParameter => false;
  bool get immutableTypeFields => true;
  bool get captureErrors => false;
  bool get strictEnums => false;
  bool get generateMappers => false;
  PersistedQueriesMode get persistedQueries => PersistedQueriesMode.off;
  bool get persistedQueriesUseGet => false;
  String? get defaultAlias => null;
  AutoGenerateQueriesFor? get autoGenerateQueriesFor => null;

  /// Maximum propagated-arg count before an auto-generated operation is skipped.
  /// `null` disables the cap entirely. Default 200 — grouping handles normal
  /// explosions; the cap only catches absurdly large schemas.
  int? get autoGenerateQueriesArgumentLimit => 200;

  /// Maximum serialized size (in characters) of a generated fragment body.
  /// Fragments exceeding this limit — and any auto-generated operations that
  /// reference them — are silently omitted from the generated client.
  /// Default 8192 (~8 KB). `null` disables the cap entirely.
  int? get maxFragmentBodySize => 8192;

  static ClientLanguageConfig fromJson(Map<String, dynamic> json) {
    if (json['dart'] != null) return DartClientConfig.fromJson(json['dart'] as Map<String, dynamic>);
    if (json['java'] != null) return JavaClientConfig.fromJson(json['java'] as Map<String, dynamic>);
    if (json['typescript'] != null) return TypeScriptClientConfig.fromJson(json['typescript'] as Map<String, dynamic>);
    if (json['kotlin'] != null) return KotlinClientConfig.fromJson(json['kotlin'] as Map<String, dynamic>);
    if (json['swift'] != null) return SwiftClientConfig.fromJson(json['swift'] as Map<String, dynamic>);
    if (json['python'] != null) return PythonClientConfig.fromJson(json['python'] as Map<String, dynamic>);
    if (json['go'] != null) return GoClientConfig.fromJson(json['go'] as Map<String, dynamic>);
    throw ArgumentError('clientConfig must specify one of: dart, java, typescript, kotlin, swift, python, go');
  }
}

PersistedQueriesMode persistedQueriesModeFromJson(Map<String, dynamic> json) {
  final value = json['persistedQueries'];
  if (value == null || value == false) return PersistedQueriesMode.off;
  if (value == 'apq') return PersistedQueriesMode.apq;
  throw ArgumentError('persistedQueries must be false or "apq", got $value.');
}

bool persistedQueriesUseGetFromJson(Map<String, dynamic> json) {
  final useGet = (json['persistedQueriesUseGet'] as bool?) ?? false;
  if (useGet && persistedQueriesModeFromJson(json) == PersistedQueriesMode.off) {
    throw ArgumentError('persistedQueriesUseGet requires persistedQueries to be "apq".');
  }
  return useGet;
}

abstract class ServerLanguageConfig {
  static ServerLanguageConfig fromJson(Map<String, dynamic> json) {
    if (json['spring'] != null) return SpringServerConfig.fromJson(json['spring'] as Map<String, dynamic>);
    if (json['kotlinSpring'] != null) return KotlinSpringServerConfig.fromJson(json['kotlinSpring'] as Map<String, dynamic>);
    if (json['expressApollo'] != null) return ExpressApolloServerConfig.fromJson(json['expressApollo'] as Map<String, dynamic>);
    if (json['nestApollo'] != null) return NestApolloServerConfig.fromJson(json['nestApollo'] as Map<String, dynamic>);
    if (json['fastapiAriadne'] != null) return FastapiAriadneServerConfig.fromJson(json['fastapiAriadne'] as Map<String, dynamic>);
    if (json['djangoAriadne'] != null) return DjangoAriadneServerConfig.fromJson(json['djangoAriadne'] as Map<String, dynamic>);
    throw ArgumentError('serverConfig must specify one of: spring, kotlinSpring, expressApollo, nestApollo, fastapiAriadne, djangoAriadne');
  }
}

// ── Top-level config ─────────────────────────────────────────────────────────

const defaultRestNullableSuffix = 'Rest';

final _identifierFragment = RegExp(r'^[A-Za-z][A-Za-z0-9_]*$');

String _restNullableSuffix(Object? value) {
  if (value == null) return defaultRestNullableSuffix;
  if (value is! String || !_identifierFragment.hasMatch(value)) {
    throw ArgumentError('restNullableSuffix must be a non-empty identifier (letters, digits, "_", not starting with a digit), got $value.');
  }
  return value;
}

bool _mapperAsClass(Object? value) {
  if (value == null || value == 'inline') return false;
  if (value == 'class') return true;
  throw ArgumentError('mapperStyle must be "inline" or "class", got $value.');
}

bool _restNullable(Object? value) {
  if (value == null) return false;
  if (value is! bool) throw ArgumentError('restNullable must be a boolean, got $value.');
  return value;
}

class GeneratorConfig {
  final List<String> schemaPaths;
  final String mode;
  final List<String> identityFields;
  Map<String, String>? typeMappings;
  final Map<String, GLScalarCodec> scalarCodecs;

  /// Target-language type used for any custom scalar that is not explicitly
  /// mapped (via [typeMappings] or `@glExternal`). When null, unmapped custom
  /// scalars are emitted verbatim using their declared scalar name.
  /// e.g. `"String"` for Dart, `"string"` for TypeScript, `"Object"` for Java.
  final String? unknownScalarType;
  final bool disableCache;

  /// Writes the nulls of every nullable field and operation variable, unless `@glIncludeNulls(if: false)` says otherwise.
  final bool includeNulls;

  /// Suffix of the nullable copy generated for REST operations marked `@glRestNullable`.
  final String restNullableSuffix;

  /// Treats every REST operation as if it carried `@glRestNullable`.
  final bool restNullable;

  /// `mapperStyle: "class"`: `@glMapsTo` mappings go to `<Source>Mapper` classes instead of methods on the source.
  /// Mappings whose source is `@glExternal` always do.
  final bool mapperAsClass;
  final String outputDir;
  final ServerConfig? serverConfig;
  final ClientConfig? clientConfig;
  final MongodbConfig? mongodbConfig;

  /// A config with only `mongodbConfig`: the database classes are generated and nothing else.
  final bool databaseOnly;

  CodeGenerationMode getMode() =>
      mode == 'client' ? CodeGenerationMode.client : CodeGenerationMode.server;

  GeneratorConfig({
    required this.schemaPaths,
    required this.mode,
    required this.identityFields,
    required this.typeMappings,
    this.scalarCodecs = const {},
    required this.outputDir,
    this.unknownScalarType,
    this.disableCache = false,
    this.includeNulls = false,
    this.restNullableSuffix = defaultRestNullableSuffix,
    this.restNullable = false,
    this.mapperAsClass = false,
    this.serverConfig,
    this.clientConfig,
    this.mongodbConfig,
    this.databaseOnly = false,
  });

  factory GeneratorConfig.fromJson(Map<String, dynamic> json) {
    final scalarCodecs = {
      for (final e in ((json['typeMappings'] as Map?) ?? const {}).entries)
        '${e.key}': GLScalarCodec.fromConfig('${e.key}', e.value),
    };
    final mongodbConfig = json['mongodbConfig'] != null ? MongodbConfig.fromJson(json['mongodbConfig'] as Map<String, dynamic>) : null;
    final databaseOnly = mongodbConfig != null && json['clientConfig'] == null && json['serverConfig'] == null;
    return GeneratorConfig(
      schemaPaths: List<String>.from(json['schemaPaths'] ?? []),
      mode: databaseOnly ? 'client' : json['mode'] ?? 'server',
      identityFields: List<String>.from(json['identityFields'] ?? []),
      typeMappings: {for (final e in scalarCodecs.entries) e.key: e.value.type},
      scalarCodecs: scalarCodecs,
      unknownScalarType: json['unknownScalarType'] as String?,
      disableCache: (json['disableCache'] as bool?) ?? false,
      includeNulls: (json['includeNulls'] as bool?) ?? false,
      restNullableSuffix: _restNullableSuffix(json['restNullableSuffix']),
      restNullable: _restNullable(json['restNullable']),
      mapperAsClass: _mapperAsClass(json['mapperStyle']),
      outputDir: json['outputDir'] ?? 'src/main/java',
      serverConfig: json['serverConfig'] != null ? ServerConfig.fromJson(json['serverConfig'] as Map<String, dynamic>) : null,
      clientConfig: databaseOnly
          ? ClientConfig(mongodbConfig.language)
          : json['clientConfig'] != null ? ClientConfig.fromJson(json['clientConfig'] as Map<String, dynamic>) : null,
      mongodbConfig: mongodbConfig,
      databaseOnly: databaseOnly,
    );
  }
}

// ── Data layer config ────────────────────────────────────────────────────────

class MongodbConfig {
  final ClientLanguageConfig language;

  /// Whether to write the reference adapter, which needs the official driver of the language. Java only for now.
  final bool generateAdapters;

  /// `includeNulls` of the stored documents; null means the top-level one.
  final bool? includeNulls;

  const MongodbConfig(this.language, {this.generateAdapters = true, this.includeNulls});

  bool get javaRecordsEnabled => false;

  List<String> get javaRecordOptionsIgnored {
    final java = language;
    if (java is! JavaClientConfig) return const [];
    return [if (java.inputAsRecord) 'inputAsRecord', if (java.typeAsRecord) 'typeAsRecord'];
  }

  String? get javaRecordWarning {
    final ignored = javaRecordOptionsIgnored;
    if (ignored.isEmpty) return null;
    return '⚠ ${ignored.join(' and ')} ignored for the data layer: database classes are always plain classes, never records';
  }

  factory MongodbConfig.fromJson(Map<String, dynamic> json) {
    final language = {...json}
      ..remove('generateAdapters')
      ..remove('includeNulls');
    if (language.length != 1) {
      throw ArgumentError('mongodbConfig must specify exactly one of: dart, java, typescript, kotlin, swift, python, go');
    }
    return MongodbConfig(ClientLanguageConfig.fromJson(language),
        generateAdapters: (json['generateAdapters'] as bool?) ?? true,
        includeNulls: json['includeNulls'] as bool?);
  }
}

// ── Server config ─────────────────────────────────────────────────────────────

class ServerConfig {
  final ServerLanguageConfig language;
  final OpenApiConfig? openApi;

  ServerConfig(this.language, {this.openApi});

  factory ServerConfig.fromJson(Map<String, dynamic> json) => ServerConfig(
        ServerLanguageConfig.fromJson(json),
        openApi: json['openapi'] == null ? null : OpenApiConfig.fromJson(json['openapi']),
      );
}

class OpenApiConfig {
  final String? file;
  final bool serve;
  final String specPath;
  final String docsPath;
  final String title;
  final String version;
  final String serverUrl;

  const OpenApiConfig({
    this.file,
    this.serve = true,
    this.specPath = '/openapi.json',
    this.docsPath = '/docs',
    this.title = '',
    this.version = '0.0.0',
    this.serverUrl = '/',
  });

  factory OpenApiConfig.fromJson(Object? raw) {
    if (raw is! Map) throw ArgumentError('openapi must be an object, got $raw.');
    final config = OpenApiConfig(
      file: _optionalString(raw, 'file'),
      serve: _optionalBool(raw, 'serve') ?? true,
      specPath: _optionalPath(raw, 'specPath') ?? '/openapi.json',
      docsPath: _optionalPath(raw, 'docsPath') ?? '/docs',
      title: _optionalString(raw, 'title') ?? '',
      version: _optionalString(raw, 'version') ?? '0.0.0',
      serverUrl: _optionalString(raw, 'serverUrl') ?? '/',
    );
    if (config.serve && config.specPath == config.docsPath) {
      throw ArgumentError('openapi.specPath and openapi.docsPath must differ, both are ${config.specPath}.');
    }
    return config;
  }

  static String? _optionalString(Map raw, String key) {
    final value = raw[key];
    if (value == null) return null;
    if (value is! String || value.isEmpty) throw ArgumentError('openapi.$key must be a non-empty string, got $value.');
    return value;
  }

  static bool? _optionalBool(Map raw, String key) {
    final value = raw[key];
    if (value == null) return null;
    if (value is! bool) throw ArgumentError('openapi.$key must be a boolean, got $value.');
    return value;
  }

  static String? _optionalPath(Map raw, String key) {
    final value = _optionalString(raw, key);
    if (value == null) return null;
    if (!value.startsWith('/')) throw ArgumentError('openapi.$key must start with "/", got $value.');
    return value;
  }
}

abstract class TypeScriptApolloServerConfig extends ServerLanguageConfig {
  final int port;
  final String graphqlPath;
  final bool generateEntryPoint;
  final bool useResolveInfo;

  /// When `true`, every resolver/service method receives the `context`
  /// parameter. When `false`, only methods whose field carries
  /// `@glInjectContext` do. Mirrors `SpringServerConfigBase.injectContext`.
  final bool injectContext;

  TypeScriptApolloServerConfig({
    required this.port,
    required this.graphqlPath,
    required this.generateEntryPoint,
    required this.useResolveInfo,
    required this.injectContext,
  });
}

class ExpressApolloServerConfig extends TypeScriptApolloServerConfig {
  ExpressApolloServerConfig({
    super.port = 4000,
    super.graphqlPath = '/graphql',
    super.generateEntryPoint = true,
    super.useResolveInfo = false,
    super.injectContext = false,
  });

  factory ExpressApolloServerConfig.fromJson(Map<String, dynamic> json) {
    return ExpressApolloServerConfig(
      port: (json['port'] as int?) ?? 4000,
      graphqlPath: (json['graphqlPath'] as String?) ?? '/graphql',
      generateEntryPoint: (json['generateEntryPoint'] as bool?) ?? true,
      useResolveInfo: (json['useResolveInfo'] as bool?) ?? false,
      injectContext: (json['injectContext'] as bool?) ?? false,
    );
  }
}

class NestApolloServerConfig extends TypeScriptApolloServerConfig {
  NestApolloServerConfig({
    super.port = 3000,
    super.graphqlPath = '/graphql',
    super.generateEntryPoint = true,
    super.useResolveInfo = false,
    super.injectContext = false,
  });

  factory NestApolloServerConfig.fromJson(Map<String, dynamic> json) {
    return NestApolloServerConfig(
      port: (json['port'] as int?) ?? 3000,
      graphqlPath: (json['graphqlPath'] as String?) ?? '/graphql',
      generateEntryPoint: (json['generateEntryPoint'] as bool?) ?? true,
      useResolveInfo: (json['useResolveInfo'] as bool?) ?? false,
      injectContext: (json['injectContext'] as bool?) ?? false,
    );
  }
}

abstract class AriadneServerConfig extends ServerLanguageConfig {
  final int port;
  final String graphqlPath;
  final bool generateEntryPoint;

  /// When `true`, every service method receives the `context` parameter. When `false`, only methods whose field
  /// carries `@glInjectContext` do.
  final bool injectContext;

  /// When `true`, resolver-backed service and guard methods also receive the `GraphQLResolveInfo` (`info`), and the
  /// interceptor gets it as a last parameter (`None` for subscriptions, batch mappings and REST).
  final bool useResolveInfo;

  AriadneServerConfig({
    this.port = 8000,
    this.graphqlPath = '/graphql',
    this.generateEntryPoint = true,
    this.injectContext = false,
    this.useResolveInfo = false,
  });
}

class FastapiAriadneServerConfig extends AriadneServerConfig {
  FastapiAriadneServerConfig({
    super.port,
    super.graphqlPath,
    super.generateEntryPoint,
    super.injectContext,
    super.useResolveInfo,
  });

  factory FastapiAriadneServerConfig.fromJson(Map<String, dynamic> json) {
    return FastapiAriadneServerConfig(
      port: (json['port'] as int?) ?? 8000,
      graphqlPath: (json['graphqlPath'] as String?) ?? '/graphql',
      generateEntryPoint: (json['generateEntryPoint'] as bool?) ?? true,
      injectContext: (json['injectContext'] as bool?) ?? false,
      useResolveInfo: (json['useResolveInfo'] as bool?) ?? false,
    );
  }
}

class DjangoAriadneServerConfig extends AriadneServerConfig {
  DjangoAriadneServerConfig({
    super.port,
    super.graphqlPath,
    super.generateEntryPoint,
    super.injectContext,
    super.useResolveInfo,
  });

  factory DjangoAriadneServerConfig.fromJson(Map<String, dynamic> json) {
    return DjangoAriadneServerConfig(
      port: (json['port'] as int?) ?? 8000,
      graphqlPath: (json['graphqlPath'] as String?) ?? '/graphql',
      generateEntryPoint: (json['generateEntryPoint'] as bool?) ?? true,
      injectContext: (json['injectContext'] as bool?) ?? false,
      useResolveInfo: (json['useResolveInfo'] as bool?) ?? false,
    );
  }
}

/// Shared config for Spring Boot server generation, common across JVM
/// languages (Java, Kotlin). Language-specific options (e.g. record vs.
/// data class, reactive/security toggles) live on the subclasses.
abstract class SpringServerConfigBase extends ServerLanguageConfig {
  final String basePackage;
  final bool generateControllers;
  final bool generateRepositories;
  final bool generateSchema;
  final String? schemaTargetPath;
  final bool immutableInputFields;
  final bool immutableTypeFields;
  final bool injectContext;

  SpringServerConfigBase({
    required this.basePackage,
    required this.generateControllers,
    required this.generateRepositories,
    required this.generateSchema,
    required this.immutableInputFields,
    required this.immutableTypeFields,
    required this.injectContext,
    this.schemaTargetPath,
  }) : assert(
          !generateSchema ||
              (schemaTargetPath != null &&
                  (schemaTargetPath.endsWith('.graphql') ||
                      schemaTargetPath.endsWith('.graphqls'))),
          'schemaTargetPath must be a non-null path ending with .graphql or .graphqls when generateSchema is true',
        );
}

class SpringServerConfig extends SpringServerConfigBase {
  final bool inputAsRecord;
  final bool typeAsRecord;
  final bool reactive;
  final bool useSpringSecurity;
  final bool jspecify;

  SpringServerConfig({
    required super.basePackage,
    required super.generateControllers,
    required super.generateRepositories,
    required this.inputAsRecord,
    required this.typeAsRecord,
    required super.generateSchema,
    required super.injectContext,
    required this.reactive,
    required this.useSpringSecurity,
    required super.immutableInputFields,
    required super.immutableTypeFields,
    this.jspecify = false,
    super.schemaTargetPath,
  });

  factory SpringServerConfig.fromJson(Map<String, dynamic> json) {
    return SpringServerConfig(
      basePackage: json['basePackage'] as String,
      generateControllers: (json['generateControllers'] as bool?) ?? true,
      generateRepositories: (json['generateRepositories'] as bool?) ?? false,
      inputAsRecord: (json['inputAsRecord'] as bool?) ?? false,
      typeAsRecord: (json['typeAsRecord'] as bool?) ?? false,
      generateSchema: (json['generateSchema'] as bool?) ?? false,
      immutableInputFields: (json['immutableInputFields'] as bool?) ?? true,
      immutableTypeFields: (json['immutableTypeFields'] as bool?) ?? false,
      jspecify: (json['jspecify'] as bool?) ?? false,
      schemaTargetPath: json['schemaTargetPath'] as String?,
      injectContext: (json['injectContext'] as bool?) ?? false,
      reactive: (json['reactive'] as bool?) ?? false,
      useSpringSecurity: (json['useSpringSecurity'] as bool?) ?? false,
    );
  }
}

class KotlinSpringServerConfig extends SpringServerConfigBase {
  final bool inputAsDataClass;
  final bool typeAsDataClass;

  /// Whether the generated `*Service` interfaces are implemented by blocking
  /// (JPA/JDBC) code. When `true`, controller methods wrap their service call
  /// in `withContext(Dispatchers.IO + SecurityCoroutineContext()) { ... }` —
  /// offloading blocking work and propagating `SecurityContextHolder` across
  /// the dispatcher switch. When `false`, the service layer is assumed to be
  /// coroutine-native/non-blocking and methods are emitted with no wrapping.
  final bool blockingServices;

  KotlinSpringServerConfig({
    required super.basePackage,
    required super.generateControllers,
    required super.generateRepositories,
    required this.inputAsDataClass,
    required this.typeAsDataClass,
    required this.blockingServices,
    required super.generateSchema,
    required super.injectContext,
    required super.immutableInputFields,
    required super.immutableTypeFields,
    super.schemaTargetPath,
  });

  factory KotlinSpringServerConfig.fromJson(Map<String, dynamic> json) {
    return KotlinSpringServerConfig(
      basePackage: json['basePackage'] as String,
      generateControllers: (json['generateControllers'] as bool?) ?? true,
      generateRepositories: (json['generateRepositories'] as bool?) ?? false,
      inputAsDataClass: (json['inputAsDataClass'] as bool?) ?? false,
      typeAsDataClass: (json['typeAsDataClass'] as bool?) ?? false,
      blockingServices: (json['blockingServices'] as bool?) ?? true,
      generateSchema: (json['generateSchema'] as bool?) ?? false,
      immutableInputFields: (json['immutableInputFields'] as bool?) ?? true,
      immutableTypeFields: (json['immutableTypeFields'] as bool?) ?? false,
      schemaTargetPath: json['schemaTargetPath'] as String?,
      injectContext: (json['injectContext'] as bool?) ?? false,
    );
  }
}

// ── Client configs ────────────────────────────────────────────────────────────

class ClientConfig {
  final ClientLanguageConfig language;

  ClientConfig(this.language);

  factory ClientConfig.fromJson(Map<String, dynamic> json) =>
      ClientConfig(ClientLanguageConfig.fromJson(json));
}

enum BooleanWidget { tristate, checkbox, switchWidget }

enum NullableBooleanWidget { tristate, checkbox }

enum ListWidget { chips, checkboxes }

enum LabelPosition { beside, above, floatingLabel }
enum FormLayout { column, twoColumn }
enum RequiredIndicator { none, asterisk, requiredText, optionalText }
enum StepperOrientation { vertical, horizontal }
enum TypeLayout { labeledRow, listTile, listTileReversed, expandable }
enum DateFieldMode { dialog, inline }
enum DecimalSeparator { either, dot, comma }
enum FlutterLabelStyle { bold, muted }

enum FlutterDesignLibrary { flutter, standalone }

class FlutterConfig {
  final List<String> typesToSkip;
  final List<String> inputsToSkip;
  final bool generateTypes;
  final bool generateInputs;
  final double defaultGap;
  final BooleanWidget booleanWidget;
  final NullableBooleanWidget nullableBooleanWidget;
  final ListWidget listWidget;
  final LabelPosition defaultLabelPosition;
  final double defaultLabelWidth;
  final FormLayout defaultFormLayout;
  final RequiredIndicator defaultRequiredIndicator;
  final int defaultDebounceDuration;
  final StepperOrientation defaultStepperOrientation;
  final TypeLayout defaultTypeLayout;
  final TypeLayout defaultGroupLayout;
  final FlutterLabelStyle labelStyle;
  final String defaultDatePattern;
  final int defaultDateFirstYear;
  final int defaultDateLastYear;
  final DateFieldMode defaultDateMode;
  final DecimalSeparator defaultDecimalSeparator;
  final bool defaultClearButton;
  final bool persistDrafts;
  final String? sdkVersion;
  final FlutterDesignLibrary designLibrary;

  const FlutterConfig({
    this.typesToSkip = const [],
    this.inputsToSkip = const [],
    this.generateTypes = true,
    this.generateInputs = false,
    this.defaultGap = 16,
    this.booleanWidget = BooleanWidget.switchWidget,
    this.nullableBooleanWidget = NullableBooleanWidget.checkbox,
    this.listWidget = ListWidget.chips,
    this.defaultLabelPosition = LabelPosition.floatingLabel,
    this.defaultLabelWidth = 120,
    this.defaultFormLayout = FormLayout.column,
    this.defaultRequiredIndicator = RequiredIndicator.asterisk,
    this.defaultDebounceDuration = 300,
    this.defaultStepperOrientation = StepperOrientation.vertical,
    this.defaultTypeLayout = TypeLayout.labeledRow,
    this.defaultGroupLayout = TypeLayout.labeledRow,
    this.labelStyle = FlutterLabelStyle.bold,
    this.defaultDatePattern = 'yyyy-MM-dd',
    this.defaultDateFirstYear = 1900,
    this.defaultDateLastYear = 2100,
    this.defaultDateMode = DateFieldMode.dialog,
    this.defaultDecimalSeparator = DecimalSeparator.either,
    this.defaultClearButton = false,
    this.persistDrafts = false,
    this.sdkVersion,
    this.designLibrary = FlutterDesignLibrary.flutter,
  });

  factory FlutterConfig.fromJson(Map<String, dynamic> json) {
    final nullableBoolStr = json['nullableBooleanWidget'] as String? ?? 'checkbox';
    if (nullableBoolStr == 'switch') {
      throw ArgumentError('nullableBooleanWidget cannot be "switch": Switch cannot represent null. Use "checkbox" or "tristate".');
    }
    final sdkVersion = json['sdkVersion']?.toString();
    if (sdkVersion != null && !RegExp(r'^\d+\.\d+(\.\d+)?$').hasMatch(sdkVersion)) {
      throw ArgumentError('sdkVersion must look like "3.35" or "3.35.0", got "$sdkVersion".');
    }
    return FlutterConfig(
      typesToSkip: List<String>.from(json['typesToSkip'] ?? []),
      inputsToSkip: List<String>.from(json['inputsToSkip'] ?? []),
      generateTypes: (json['generateTypes'] as bool?) ?? true,
      generateInputs: (json['generateInputs'] as bool?) ?? false,
      defaultGap: (json['defaultGap'] as num?)?.toDouble() ?? 16,
      booleanWidget: BooleanWidget.values.firstWhere(
        (e) => e.name == (json['booleanWidget'] as String? ?? 'switchWidget'),
        orElse: () => BooleanWidget.switchWidget,
      ),
      nullableBooleanWidget: NullableBooleanWidget.values.firstWhere(
        (e) => e.name == nullableBoolStr,
        orElse: () => NullableBooleanWidget.checkbox,
      ),
      listWidget: ListWidget.values.firstWhere(
        (e) => e.name == (json['listWidget'] as String? ?? 'chips'),
        orElse: () => ListWidget.chips,
      ),
      defaultLabelPosition: LabelPosition.values.firstWhere(
        (e) => e.name == (json['defaultLabelPosition'] as String? ?? 'floatingLabel'),
        orElse: () => LabelPosition.floatingLabel,
      ),
      defaultLabelWidth: (json['defaultLabelWidth'] as num?)?.toDouble() ?? 120,
      defaultFormLayout: FormLayout.values.firstWhere(
        (e) => e.name == (json['defaultFormLayout'] as String? ?? 'column'),
        orElse: () => FormLayout.column,
      ),
      defaultRequiredIndicator: RequiredIndicator.values.firstWhere(
        (e) => e.name == (json['defaultRequiredIndicator'] as String? ?? 'asterisk'),
        orElse: () => RequiredIndicator.asterisk,
      ),
      defaultDebounceDuration: (json['defaultDebounceDuration'] as int?) ?? 300,
      defaultStepperOrientation: StepperOrientation.values.firstWhere(
        (e) => e.name == (json['defaultStepperOrientation'] as String? ?? 'vertical'),
        orElse: () => StepperOrientation.vertical,
      ),
      defaultTypeLayout: TypeLayout.values.firstWhere(
        (e) => e.name == (json['defaultTypeLayout'] as String? ?? 'labeledRow'),
        orElse: () => TypeLayout.labeledRow,
      ),
      defaultGroupLayout: TypeLayout.values.firstWhere(
        (e) => e.name == (json['defaultGroupLayout'] as String? ?? 'labeledRow'),
        orElse: () => TypeLayout.labeledRow,
      ),
      labelStyle: FlutterLabelStyle.values.firstWhere(
        (e) => e.name == (json['labelStyle'] as String? ?? 'bold'),
        orElse: () => FlutterLabelStyle.bold,
      ),
      defaultDatePattern: (json['defaultDatePattern'] as String?) ?? 'yyyy-MM-dd',
      defaultDateFirstYear: (json['defaultDateFirstYear'] as int?) ?? 1900,
      defaultDateLastYear: (json['defaultDateLastYear'] as int?) ?? 2100,
      defaultDateMode: DateFieldMode.values.firstWhere(
        (e) => e.name == (json['defaultDateMode'] as String? ?? 'dialog'),
        orElse: () => DateFieldMode.dialog,
      ),
      defaultDecimalSeparator: DecimalSeparator.values.firstWhere(
        (e) => e.name == (json['defaultDecimalSeparator'] as String? ?? 'either'),
        orElse: () => DecimalSeparator.either,
      ),
      defaultClearButton: (json['defaultClearButton'] as bool?) ?? false,
      persistDrafts: (json['persistDrafts'] as bool?) ?? false,
      sdkVersion: sdkVersion,
      designLibrary: FlutterDesignLibrary.values.firstWhere(
        (e) => e.name == (json['designLibrary'] as String? ?? 'flutter'),
        orElse: () => FlutterDesignLibrary.flutter,
      ),
    );
  }
}

class DartClientConfig extends ClientLanguageConfig {
  @override final bool generateAllFieldsFragments;
  @override final bool nullableFieldsRequired;
  @override final bool autoGenerateQueries;
  @override final bool operationNameAsParameter;
  @override final bool immutableTypeFields;
  @override final bool captureErrors;
  @override final bool strictEnums;
  @override final bool generateMappers;
  @override final PersistedQueriesMode persistedQueries;
  @override final bool persistedQueriesUseGet;
  @override final String? defaultAlias;
  @override final int? autoGenerateQueriesArgumentLimit;
  @override final int? maxFragmentBodySize;

  final String? autoGenerateQueriesDefaultAlias;
  final String? packageName;
  final String? appLocalizationsImport;
  final FlutterConfig? flutter;
  final bool immutableInputFields;
  final bool generateAdapters;
  final DartHttpAdapter httpAdapter;
  final DartHttpAdapter? restHttpAdapter;
  final RestQueryListStyle queryListStyle;
  final RestFormNesting formNesting;
  @override final AutoGenerateQueriesFor? autoGenerateQueriesFor;

  DartHttpAdapter get effectiveRestHttpAdapter => restHttpAdapter ?? httpAdapter;

  DartClientConfig({
    required this.generateAllFieldsFragments,
    required this.nullableFieldsRequired,
    required this.autoGenerateQueries,
    this.autoGenerateQueriesDefaultAlias,
    required this.operationNameAsParameter,
    this.captureErrors = false,
    this.strictEnums = false,
    this.generateMappers = false,
    this.persistedQueries = PersistedQueriesMode.off,
    this.persistedQueriesUseGet = false,
    this.defaultAlias,
    this.packageName,
    this.appLocalizationsImport,
    this.flutter,
    this.immutableInputFields = true,
    this.immutableTypeFields = true,
    this.generateAdapters = true,
    this.httpAdapter = DartHttpAdapter.http,
    this.restHttpAdapter,
    this.queryListStyle = RestQueryListStyle.repeat,
    this.formNesting = RestFormNesting.dot,
    this.autoGenerateQueriesFor,
    this.autoGenerateQueriesArgumentLimit = 200,
    this.maxFragmentBodySize = 8192,
  });

  factory DartClientConfig.fromJson(Map<String, dynamic> json) {
    return DartClientConfig(
      generateAllFieldsFragments: (json['generateAllFieldsFragments'] as bool?) ?? true,
      nullableFieldsRequired: (json['nullableFieldsRequired'] as bool?) ?? false,
      autoGenerateQueries: (json['autoGenerateQueries'] as bool?) ?? true,
      autoGenerateQueriesDefaultAlias: json['autoGenerateQueriesDefaultAlias'] as String?,
      operationNameAsParameter: (json['operationNameAsParameter'] as bool?) ?? false,
      captureErrors: (json['captureErrors'] as bool?) ?? false,
      strictEnums: (json['strictEnums'] as bool?) ?? false,
      generateMappers: (json['generateMappers'] as bool?) ?? false,
      persistedQueries: persistedQueriesModeFromJson(json),
      persistedQueriesUseGet: persistedQueriesUseGetFromJson(json),
      defaultAlias: json['defaultAlias'] as String?,
      packageName: json['packageName'] as String?,
      appLocalizationsImport: json['appLocalizationsImport'] as String?,
      flutter: json['flutter'] != null
          ? FlutterConfig.fromJson(json['flutter'] as Map<String, dynamic>)
          : null,
      immutableInputFields: (json['immutableInputFields'] as bool?) ?? true,
      immutableTypeFields: (json['immutableTypeFields'] as bool?) ?? true,
      generateAdapters: (json['generateAdapters'] as bool?) ?? true,
      httpAdapter: DartHttpAdapter.values.firstWhere(
        (e) => e.name == json['httpAdapter'],
        orElse: () => DartHttpAdapter.http,
      ),
      restHttpAdapter: json['restHttpAdapter'] == null
          ? null
          : _enumFromJson(DartHttpAdapter.values, json['restHttpAdapter'], DartHttpAdapter.http),
      queryListStyle: _enumFromJson(RestQueryListStyle.values, json['queryListStyle'], RestQueryListStyle.repeat),
      formNesting: _enumFromJson(RestFormNesting.values, json['formNesting'], RestFormNesting.dot),
      autoGenerateQueriesFor: json['autoGenerateQueriesFor'] != null
          ? AutoGenerateQueriesFor.fromJson(json['autoGenerateQueriesFor'] as Map<String, dynamic>)
          : null,
      autoGenerateQueriesArgumentLimit: json['autoGenerateQueriesArgumentLimit'] as int? ?? 200,
      maxFragmentBodySize: json['maxFragmentBodySize'] as int? ?? 8192,
    );
  }
}

class JavaClientConfig extends ClientLanguageConfig {
  @override final bool generateAllFieldsFragments;
  @override final bool nullableFieldsRequired;
  @override final bool autoGenerateQueries;
  @override final bool operationNameAsParameter;
  @override final bool immutableTypeFields;
  @override final bool captureErrors;
  @override final bool strictEnums;
  @override final bool generateMappers;
  @override final PersistedQueriesMode persistedQueries;
  @override final bool persistedQueriesUseGet;
  @override final String? defaultAlias;
  @override final int? autoGenerateQueriesArgumentLimit;
  @override final int? maxFragmentBodySize;

  final String packageName;
  final bool immutableInputFields;
  final bool inputAsRecord;
  final bool typeAsRecord;
  final bool jspecify;
  final JavaWsAdapter wsAdapter;
  final JavaJsonCodec jsonCodec;
  final JavaAsyncStyle asyncStyle;
  final JavaReactiveHttpClient reactiveHttpClient;
  final JavaRestHttpAdapter restHttpAdapter;
  final RestQueryListStyle queryListStyle;
  final RestFormNesting formNesting;
  @override final AutoGenerateQueriesFor? autoGenerateQueriesFor;

  JavaClientConfig({
    required this.packageName,
    this.generateAllFieldsFragments = true,
    this.nullableFieldsRequired = false,
    this.autoGenerateQueries = true,
    this.operationNameAsParameter = false,
    this.captureErrors = false,
    this.strictEnums = false,
    this.generateMappers = false,
    this.persistedQueries = PersistedQueriesMode.off,
    this.persistedQueriesUseGet = false,
    this.immutableInputFields = true,
    this.immutableTypeFields = true,
    this.inputAsRecord = false,
    this.typeAsRecord = false,
    this.jspecify = false,
    this.wsAdapter = JavaWsAdapter.java11,
    this.jsonCodec = JavaJsonCodec.jackson,
    this.asyncStyle = JavaAsyncStyle.blocking,
    this.reactiveHttpClient = JavaReactiveHttpClient.jdk,
    this.restHttpAdapter = JavaRestHttpAdapter.jdk,
    this.queryListStyle = RestQueryListStyle.repeat,
    this.formNesting = RestFormNesting.dot,
    this.defaultAlias,
    this.autoGenerateQueriesFor,
    this.autoGenerateQueriesArgumentLimit = 200,
    this.maxFragmentBodySize = 8192,
  });

  factory JavaClientConfig.fromJson(Map<String, dynamic> json) {
    return JavaClientConfig(
      packageName: json['packageName'] as String,
      generateAllFieldsFragments: (json['generateAllFieldsFragments'] as bool?) ?? true,
      nullableFieldsRequired: (json['nullableFieldsRequired'] as bool?) ?? false,
      autoGenerateQueries: (json['autoGenerateQueries'] as bool?) ?? true,
      operationNameAsParameter: (json['operationNameAsParameter'] as bool?) ?? false,
      captureErrors: (json['captureErrors'] as bool?) ?? false,
      strictEnums: (json['strictEnums'] as bool?) ?? false,
      generateMappers: (json['generateMappers'] as bool?) ?? false,
      persistedQueries: persistedQueriesModeFromJson(json),
      persistedQueriesUseGet: persistedQueriesUseGetFromJson(json),
      immutableInputFields: (json['immutableInputFields'] as bool?) ?? true,
      immutableTypeFields: (json['immutableTypeFields'] as bool?) ?? true,
      inputAsRecord: (json['inputAsRecord'] as bool?) ?? false,
      typeAsRecord: (json['typeAsRecord'] as bool?) ?? false,
      jspecify: (json['jspecify'] as bool?) ?? false,
      defaultAlias: json['defaultAlias'] as String?,
      wsAdapter: JavaWsAdapter.values.firstWhere(
        (e) => e.name == json['wsAdapter'],
        orElse: () => JavaWsAdapter.java11,
      ),
      jsonCodec: JavaJsonCodec.values.firstWhere(
        (e) => e.name == json['jsonCodec'],
        orElse: () => JavaJsonCodec.jackson,
      ),
      asyncStyle: JavaAsyncStyle.values.firstWhere(
        (e) => e.name == json['asyncStyle'],
        orElse: () => JavaAsyncStyle.blocking,
      ),
      reactiveHttpClient: JavaReactiveHttpClient.values.firstWhere(
        (e) => e.name == json['reactiveHttpClient'],
        orElse: () => JavaReactiveHttpClient.jdk,
      ),
      restHttpAdapter: _enumFromJson(JavaRestHttpAdapter.values, json['restHttpAdapter'], JavaRestHttpAdapter.jdk),
      queryListStyle: _enumFromJson(RestQueryListStyle.values, json['queryListStyle'], RestQueryListStyle.repeat),
      formNesting: _enumFromJson(RestFormNesting.values, json['formNesting'], RestFormNesting.dot),
      autoGenerateQueriesFor: json['autoGenerateQueriesFor'] != null
          ? AutoGenerateQueriesFor.fromJson(json['autoGenerateQueriesFor'] as Map<String, dynamic>)
          : null,
      autoGenerateQueriesArgumentLimit: json['autoGenerateQueriesArgumentLimit'] as int? ?? 200,
      maxFragmentBodySize: json['maxFragmentBodySize'] as int? ?? 8192,
    );
  }
}

class TypeScriptClientConfig extends ClientLanguageConfig {
  @override final bool generateAllFieldsFragments;
  @override final bool autoGenerateQueries;
  @override final bool operationNameAsParameter;
  @override final bool immutableTypeFields;
  @override final bool captureErrors;
  @override final bool strictEnums;
  @override final bool generateMappers;
  @override final PersistedQueriesMode persistedQueries;
  @override final bool persistedQueriesUseGet;
  @override final String? defaultAlias;
  @override final int? autoGenerateQueriesArgumentLimit;
  @override final int? maxFragmentBodySize;

  final bool optionalNullableInputFields;
  final bool generateDefaultWsAdapter;
  final bool observables;
  final TypeScriptHttpAdapter httpAdapter;
  final TypeScriptHttpAdapter? restHttpAdapter;
  final RestQueryListStyle queryListStyle;
  final RestFormNesting formNesting;
  @override final AutoGenerateQueriesFor? autoGenerateQueriesFor;

  TypeScriptHttpAdapter get effectiveRestHttpAdapter => restHttpAdapter ?? httpAdapter;

  TypeScriptClientConfig({
    this.generateAllFieldsFragments = true,
    this.autoGenerateQueries = true,
    this.operationNameAsParameter = false,
    this.immutableTypeFields = true,
    this.captureErrors = false,
    this.strictEnums = false,
    this.generateMappers = false,
    this.persistedQueries = PersistedQueriesMode.off,
    this.persistedQueriesUseGet = false,
    this.optionalNullableInputFields = true,
    this.generateDefaultWsAdapter = true,
    this.observables = false,
    this.httpAdapter = TypeScriptHttpAdapter.fetch,
    this.restHttpAdapter,
    this.queryListStyle = RestQueryListStyle.repeat,
    this.formNesting = RestFormNesting.dot,
    this.defaultAlias,
    this.autoGenerateQueriesFor,
    this.autoGenerateQueriesArgumentLimit = 200,
    this.maxFragmentBodySize = 8192,
  });

  factory TypeScriptClientConfig.fromJson(Map<String, dynamic> json) {
    return TypeScriptClientConfig(
      generateAllFieldsFragments: (json['generateAllFieldsFragments'] as bool?) ?? true,
      autoGenerateQueries: (json['autoGenerateQueries'] as bool?) ?? true,
      operationNameAsParameter: (json['operationNameAsParameter'] as bool?) ?? false,
      immutableTypeFields: (json['immutableTypeFields'] as bool?) ?? true,
      captureErrors: (json['captureErrors'] as bool?) ?? false,
      strictEnums: (json['strictEnums'] as bool?) ?? false,
      generateMappers: (json['generateMappers'] as bool?) ?? false,
      persistedQueries: persistedQueriesModeFromJson(json),
      persistedQueriesUseGet: persistedQueriesUseGetFromJson(json),
      optionalNullableInputFields: (json['optionalNullableInputFields'] as bool?) ?? true,
      generateDefaultWsAdapter: (json['generateDefaultWsAdapter'] as bool?) ?? true,
      observables: (json['observables'] as bool?) ?? false,
      httpAdapter: TypeScriptHttpAdapter.values.firstWhere(
        (e) => e.name == json['httpAdapter'],
        orElse: () => TypeScriptHttpAdapter.fetch,
      ),
      restHttpAdapter: json['restHttpAdapter'] == null
          ? null
          : _enumFromJson(TypeScriptHttpAdapter.values, json['restHttpAdapter'], TypeScriptHttpAdapter.fetch),
      queryListStyle: _enumFromJson(RestQueryListStyle.values, json['queryListStyle'], RestQueryListStyle.repeat),
      formNesting: _enumFromJson(RestFormNesting.values, json['formNesting'], RestFormNesting.dot),
      defaultAlias: json['defaultAlias'] as String?,
      autoGenerateQueriesFor: json['autoGenerateQueriesFor'] != null
          ? AutoGenerateQueriesFor.fromJson(json['autoGenerateQueriesFor'] as Map<String, dynamic>)
          : null,
      autoGenerateQueriesArgumentLimit: json['autoGenerateQueriesArgumentLimit'] as int? ?? 200,
      maxFragmentBodySize: json['maxFragmentBodySize'] as int? ?? 8192,
    );
  }
}

class KotlinClientConfig extends ClientLanguageConfig {
  @override final bool generateAllFieldsFragments;
  @override final bool nullableFieldsRequired;
  @override final bool autoGenerateQueries;
  @override final bool operationNameAsParameter;
  @override final bool immutableTypeFields;
  @override final bool captureErrors;
  @override final bool strictEnums;
  @override final bool generateMappers;
  @override final PersistedQueriesMode persistedQueries;
  @override final bool persistedQueriesUseGet;
  @override final String? defaultAlias;
  @override final int? autoGenerateQueriesArgumentLimit;

  final String packageName;
  final bool inputAsDataClass;
  final bool typeAsDataClass;
  final KotlinWsAdapter wsAdapter;
  final KotlinWsAdapter? restHttpAdapter;
  final RestQueryListStyle queryListStyle;
  final RestFormNesting formNesting;

  KotlinWsAdapter get effectiveRestHttpAdapter => restHttpAdapter ?? wsAdapter;
  @override final AutoGenerateQueriesFor? autoGenerateQueriesFor;
  @override final int? maxFragmentBodySize;

  KotlinClientConfig({
    required this.packageName,
    this.generateAllFieldsFragments = true,
    this.nullableFieldsRequired = false,
    this.autoGenerateQueries = true,
    this.operationNameAsParameter = false,
    this.captureErrors = false,
    this.strictEnums = false,
    this.generateMappers = false,
    this.persistedQueries = PersistedQueriesMode.off,
    this.persistedQueriesUseGet = false,
    this.immutableTypeFields = true,
    this.inputAsDataClass = true,
    this.typeAsDataClass = true,
    this.wsAdapter = KotlinWsAdapter.okhttp,
    this.restHttpAdapter,
    this.queryListStyle = RestQueryListStyle.repeat,
    this.formNesting = RestFormNesting.dot,
    this.defaultAlias,
    this.autoGenerateQueriesFor,
    this.autoGenerateQueriesArgumentLimit = 200,
    this.maxFragmentBodySize = 8192,
  });

  factory KotlinClientConfig.fromJson(Map<String, dynamic> json) {
    return KotlinClientConfig(
      packageName: json['packageName'] as String,
      generateAllFieldsFragments: (json['generateAllFieldsFragments'] as bool?) ?? true,
      nullableFieldsRequired: (json['nullableFieldsRequired'] as bool?) ?? false,
      autoGenerateQueries: (json['autoGenerateQueries'] as bool?) ?? true,
      operationNameAsParameter: (json['operationNameAsParameter'] as bool?) ?? false,
      captureErrors: (json['captureErrors'] as bool?) ?? false,
      strictEnums: (json['strictEnums'] as bool?) ?? false,
      generateMappers: (json['generateMappers'] as bool?) ?? false,
      persistedQueries: persistedQueriesModeFromJson(json),
      persistedQueriesUseGet: persistedQueriesUseGetFromJson(json),
      immutableTypeFields: (json['immutableTypeFields'] as bool?) ?? true,
      inputAsDataClass: (json['inputAsDataClass'] as bool?) ?? true,
      typeAsDataClass: (json['typeAsDataClass'] as bool?) ?? true,
      defaultAlias: json['defaultAlias'] as String?,
      wsAdapter: KotlinWsAdapter.values.firstWhere(
        (e) => e.name == json['wsAdapter'],
        orElse: () => KotlinWsAdapter.okhttp,
      ),
      restHttpAdapter: json['restHttpAdapter'] == null
          ? null
          : _enumFromJson(KotlinWsAdapter.values, json['restHttpAdapter'], KotlinWsAdapter.okhttp),
      queryListStyle: _enumFromJson(RestQueryListStyle.values, json['queryListStyle'], RestQueryListStyle.repeat),
      formNesting: _enumFromJson(RestFormNesting.values, json['formNesting'], RestFormNesting.dot),
      autoGenerateQueriesFor: json['autoGenerateQueriesFor'] != null
          ? AutoGenerateQueriesFor.fromJson(json['autoGenerateQueriesFor'] as Map<String, dynamic>)
          : null,
      autoGenerateQueriesArgumentLimit: json['autoGenerateQueriesArgumentLimit'] as int? ?? 200,
      maxFragmentBodySize: json['maxFragmentBodySize'] as int? ?? 8192,
    );
  }
}

class SwiftClientConfig extends ClientLanguageConfig {
  @override final bool generateAllFieldsFragments;
  @override final bool nullableFieldsRequired;
  @override final bool autoGenerateQueries;
  @override final bool operationNameAsParameter;
  @override final bool immutableTypeFields;
  @override final bool captureErrors;
  @override final bool strictEnums;
  @override final bool generateMappers;
  @override final PersistedQueriesMode persistedQueries;
  @override final bool persistedQueriesUseGet;
  @override final String? defaultAlias;
  @override final int? autoGenerateQueriesArgumentLimit;
  @override final int? maxFragmentBodySize;

  /// Used only in doc comments / generated `Package.swift` (if emitted);
  /// generated files have no module declaration of their own.
  final String moduleName;
  final SwiftWsAdapter wsAdapter;
  final SwiftWsAdapter? restHttpAdapter;
  final RestQueryListStyle queryListStyle;
  final RestFormNesting formNesting;
  @override final AutoGenerateQueriesFor? autoGenerateQueriesFor;

  SwiftWsAdapter get effectiveRestHttpAdapter => restHttpAdapter ?? wsAdapter;

  SwiftClientConfig({
    required this.moduleName,
    this.generateAllFieldsFragments = true,
    this.nullableFieldsRequired = false,
    this.autoGenerateQueries = true,
    this.operationNameAsParameter = false,
    this.captureErrors = false,
    this.strictEnums = false,
    this.generateMappers = false,
    this.persistedQueries = PersistedQueriesMode.off,
    this.persistedQueriesUseGet = false,
    this.immutableTypeFields = true,
    this.wsAdapter = SwiftWsAdapter.urlsession,
    this.restHttpAdapter,
    this.queryListStyle = RestQueryListStyle.repeat,
    this.formNesting = RestFormNesting.dot,
    this.defaultAlias,
    this.autoGenerateQueriesFor,
    this.autoGenerateQueriesArgumentLimit = 200,
    this.maxFragmentBodySize = 8192,
  });

  factory SwiftClientConfig.fromJson(Map<String, dynamic> json) {
    return SwiftClientConfig(
      moduleName: json['moduleName'] as String,
      generateAllFieldsFragments: (json['generateAllFieldsFragments'] as bool?) ?? true,
      nullableFieldsRequired: (json['nullableFieldsRequired'] as bool?) ?? false,
      autoGenerateQueries: (json['autoGenerateQueries'] as bool?) ?? true,
      operationNameAsParameter: (json['operationNameAsParameter'] as bool?) ?? false,
      captureErrors: (json['captureErrors'] as bool?) ?? false,
      strictEnums: (json['strictEnums'] as bool?) ?? false,
      generateMappers: (json['generateMappers'] as bool?) ?? false,
      persistedQueries: persistedQueriesModeFromJson(json),
      persistedQueriesUseGet: persistedQueriesUseGetFromJson(json),
      immutableTypeFields: (json['immutableTypeFields'] as bool?) ?? true,
      defaultAlias: json['defaultAlias'] as String?,
      wsAdapter: SwiftWsAdapter.values.firstWhere(
        (e) => e.name == json['wsAdapter'],
        orElse: () => SwiftWsAdapter.urlsession,
      ),
      restHttpAdapter: json['restHttpAdapter'] == null
          ? null
          : _enumFromJson(SwiftWsAdapter.values, json['restHttpAdapter'], SwiftWsAdapter.urlsession),
      queryListStyle: _enumFromJson(RestQueryListStyle.values, json['queryListStyle'], RestQueryListStyle.repeat),
      formNesting: _enumFromJson(RestFormNesting.values, json['formNesting'], RestFormNesting.dot),
      autoGenerateQueriesFor: json['autoGenerateQueriesFor'] != null
          ? AutoGenerateQueriesFor.fromJson(json['autoGenerateQueriesFor'] as Map<String, dynamic>)
          : null,
      autoGenerateQueriesArgumentLimit: json['autoGenerateQueriesArgumentLimit'] as int? ?? 200,
      maxFragmentBodySize: json['maxFragmentBodySize'] as int? ?? 8192,
    );
  }
}

class PythonClientConfig extends ClientLanguageConfig {
  @override final bool generateAllFieldsFragments;
  @override final bool nullableFieldsRequired;
  @override final bool autoGenerateQueries;
  @override final bool operationNameAsParameter;
  @override final bool immutableTypeFields;
  @override final bool captureErrors;
  @override final bool strictEnums;
  @override final bool generateMappers;
  @override final PersistedQueriesMode persistedQueries;
  @override final bool persistedQueriesUseGet;
  @override final String? defaultAlias;
  @override final int? autoGenerateQueriesArgumentLimit;
  @override final int? maxFragmentBodySize;
  @override final AutoGenerateQueriesFor? autoGenerateQueriesFor;

  final PythonHttpAdapter httpAdapter;
  final PythonWsAdapter wsAdapter;
  final PythonHttpAdapter? restHttpAdapter;
  final RestQueryListStyle queryListStyle;
  final RestFormNesting formNesting;

  PythonHttpAdapter get effectiveRestHttpAdapter => restHttpAdapter ?? httpAdapter;

  PythonClientConfig({
    this.generateAllFieldsFragments = true,
    this.nullableFieldsRequired = false,
    this.autoGenerateQueries = true,
    this.operationNameAsParameter = false,
    this.captureErrors = false,
    this.strictEnums = false,
    this.generateMappers = false,
    this.persistedQueries = PersistedQueriesMode.off,
    this.persistedQueriesUseGet = false,
    this.immutableTypeFields = true,
    this.httpAdapter = PythonHttpAdapter.httpx,
    this.wsAdapter = PythonWsAdapter.websockets,
    this.restHttpAdapter,
    this.queryListStyle = RestQueryListStyle.repeat,
    this.formNesting = RestFormNesting.dot,
    this.defaultAlias,
    this.autoGenerateQueriesFor,
    this.autoGenerateQueriesArgumentLimit = 200,
    this.maxFragmentBodySize = 8192,
  });

  factory PythonClientConfig.fromJson(Map<String, dynamic> json) {
    return PythonClientConfig(
      generateAllFieldsFragments: (json['generateAllFieldsFragments'] as bool?) ?? true,
      nullableFieldsRequired: (json['nullableFieldsRequired'] as bool?) ?? false,
      autoGenerateQueries: (json['autoGenerateQueries'] as bool?) ?? true,
      operationNameAsParameter: (json['operationNameAsParameter'] as bool?) ?? false,
      captureErrors: (json['captureErrors'] as bool?) ?? false,
      strictEnums: (json['strictEnums'] as bool?) ?? false,
      generateMappers: (json['generateMappers'] as bool?) ?? false,
      persistedQueries: persistedQueriesModeFromJson(json),
      persistedQueriesUseGet: persistedQueriesUseGetFromJson(json),
      immutableTypeFields: (json['immutableTypeFields'] as bool?) ?? true,
      defaultAlias: json['defaultAlias'] as String?,
      httpAdapter: PythonHttpAdapter.values.firstWhere(
        (e) => e.name == json['httpAdapter'],
        orElse: () => PythonHttpAdapter.httpx,
      ),
      wsAdapter: PythonWsAdapter.values.firstWhere(
        (e) => e.name == json['wsAdapter'],
        orElse: () => PythonWsAdapter.websockets,
      ),
      restHttpAdapter: json['restHttpAdapter'] == null
          ? null
          : _enumFromJson(PythonHttpAdapter.values, json['restHttpAdapter'], PythonHttpAdapter.httpx),
      queryListStyle: _enumFromJson(RestQueryListStyle.values, json['queryListStyle'], RestQueryListStyle.repeat),
      formNesting: _enumFromJson(RestFormNesting.values, json['formNesting'], RestFormNesting.dot),
      autoGenerateQueriesFor: json['autoGenerateQueriesFor'] != null
          ? AutoGenerateQueriesFor.fromJson(json['autoGenerateQueriesFor'] as Map<String, dynamic>)
          : null,
      autoGenerateQueriesArgumentLimit: json['autoGenerateQueriesArgumentLimit'] as int? ?? 200,
      maxFragmentBodySize: json['maxFragmentBodySize'] as int? ?? 8192,
    );
  }
}

class GoClientConfig extends ClientLanguageConfig {
  @override final bool generateAllFieldsFragments;
  @override final bool nullableFieldsRequired;
  @override final bool autoGenerateQueries;
  @override final bool operationNameAsParameter;
  @override final bool immutableTypeFields;
  @override final bool captureErrors;
  @override final bool strictEnums;
  @override final bool generateMappers;
  @override final PersistedQueriesMode persistedQueries;
  @override final bool persistedQueriesUseGet;
  @override final String? defaultAlias;
  @override final int? autoGenerateQueriesArgumentLimit;
  @override final int? maxFragmentBodySize;
  @override final AutoGenerateQueriesFor? autoGenerateQueriesFor;

  final String packageName;
  final GoHttpAdapter httpAdapter;
  final GoWsAdapter wsAdapter;
  final GoHttpAdapter? restHttpAdapter;
  final RestQueryListStyle queryListStyle;
  final RestFormNesting formNesting;

  GoHttpAdapter get effectiveRestHttpAdapter => restHttpAdapter ?? httpAdapter;

  GoClientConfig({
    this.packageName = 'graphlink',
    this.generateAllFieldsFragments = true,
    this.nullableFieldsRequired = false,
    this.autoGenerateQueries = true,
    this.operationNameAsParameter = false,
    this.captureErrors = false,
    this.strictEnums = false,
    this.generateMappers = false,
    this.persistedQueries = PersistedQueriesMode.off,
    this.persistedQueriesUseGet = false,
    this.immutableTypeFields = true,
    this.httpAdapter = GoHttpAdapter.nethttp,
    this.wsAdapter = GoWsAdapter.coder,
    this.restHttpAdapter,
    this.queryListStyle = RestQueryListStyle.repeat,
    this.formNesting = RestFormNesting.dot,
    this.defaultAlias,
    this.autoGenerateQueriesFor,
    this.autoGenerateQueriesArgumentLimit = 200,
    this.maxFragmentBodySize = 8192,
  });

  factory GoClientConfig.fromJson(Map<String, dynamic> json) {
    return GoClientConfig(
      packageName: (json['packageName'] as String?) ?? 'graphlink',
      generateAllFieldsFragments: (json['generateAllFieldsFragments'] as bool?) ?? true,
      nullableFieldsRequired: (json['nullableFieldsRequired'] as bool?) ?? false,
      autoGenerateQueries: (json['autoGenerateQueries'] as bool?) ?? true,
      operationNameAsParameter: (json['operationNameAsParameter'] as bool?) ?? false,
      captureErrors: (json['captureErrors'] as bool?) ?? false,
      strictEnums: (json['strictEnums'] as bool?) ?? false,
      generateMappers: (json['generateMappers'] as bool?) ?? false,
      persistedQueries: persistedQueriesModeFromJson(json),
      persistedQueriesUseGet: persistedQueriesUseGetFromJson(json),
      immutableTypeFields: (json['immutableTypeFields'] as bool?) ?? true,
      defaultAlias: json['defaultAlias'] as String?,
      httpAdapter: GoHttpAdapter.values.firstWhere(
        (e) => e.name == json['httpAdapter'],
        orElse: () => GoHttpAdapter.nethttp,
      ),
      wsAdapter: GoWsAdapter.values.firstWhere(
        (e) => e.name == json['wsAdapter'],
        orElse: () => GoWsAdapter.coder,
      ),
      restHttpAdapter: json['restHttpAdapter'] == null
          ? null
          : _enumFromJson(GoHttpAdapter.values, json['restHttpAdapter'], GoHttpAdapter.nethttp),
      queryListStyle: _enumFromJson(RestQueryListStyle.values, json['queryListStyle'], RestQueryListStyle.repeat),
      formNesting: _enumFromJson(RestFormNesting.values, json['formNesting'], RestFormNesting.dot),
      autoGenerateQueriesFor: json['autoGenerateQueriesFor'] != null
          ? AutoGenerateQueriesFor.fromJson(json['autoGenerateQueriesFor'] as Map<String, dynamic>)
          : null,
      autoGenerateQueriesArgumentLimit: json['autoGenerateQueriesArgumentLimit'] as int? ?? 200,
      maxFragmentBodySize: json['maxFragmentBodySize'] as int? ?? 8192,
    );
  }
}
