import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/help/help_topic.dart';

const _site = 'https://graphlink.dev';

HelpTopic buildHelpCatalog() => HelpTopic(
      name: 'glink',
      title: 'GraphLink',
      summary: 'Generates typed client and server code from .graphql files, and a typed MongoDB client (data layer).',
      options: _topLevelOptions,
      example: {
        'schemaPaths': ['schema/*.graphql'],
        'mode': 'client',
        'outputDir': 'lib/generated',
        'clientConfig': {
          'dart': {'packageName': 'my_app'}
        },
      },
      rules: _generalRules,
      docs: '$_site/configuration.html',
      children: [_clientTopic(), _serverTopic(), _mongoTopic()],
    );

const _generalRules = [
  'Never edit files in outputDir: every run overwrites them. Change the schema or glink.json and run glink again.',
  'Pick exactly one target per config: one language key under clientConfig, serverConfig or mongodbConfig.',
  'glink --print-directives prints the declaration of every GraphLink directive, for your IDE. Keep that file out of schemaPaths.',
  'Config files are JSON or YAML with the same keys. Without -c, glink walks up from the current directory looking for glink.json, glink.yaml or glink.yml.',
  'A null of a nullable field or argument is left out of what the generated code writes. Add @glIncludeNulls in the schema only where the receiver reads null as a value (clear this); "includeNulls": true writes every null.',
  '@glIncludeNulls(if: Boolean = true) goes on an argument, a variable of a hand-written operation, a field, or a whole input or type. Field wins over input or type, then config. A hand-written variable ignores the schema argument\'s directive.',
  'A marked field is written as null even when never set, unless it has a schema default. Using @glIncludeNulls on a "!" element or a @oneOf input is a generation error. In Java, your own Gson needs serializeNulls().',
  'Data layer: mongodbConfig.includeNulls decides for toStore alone (default: the top-level includeNulls). @glIncludeNulls wins over both and applies to toJson and toStore.',
];

const _topLevelOptions = [
  HelpOption('schemaPaths', 'string[]', 'Glob patterns of the schema files; every match is merged into one schema.', required: true),
  HelpOption('mode', 'string', 'Which generator runs.', values: ['client', 'server'], defaultValue: 'server'),
  HelpOption('outputDir', 'string', 'Directory the files are written to. Existing files are overwritten.', defaultValue: 'src/main/java'),
  HelpOption('typeMappings', 'object',
      'Custom scalar name to target type, e.g. {"DateTime": "String"}. An entry can be an object with type, fromJson and toJson templates.',
      defaultValue: '{}'),
  HelpOption('unknownScalarType', 'string', 'Target type for a custom scalar that has no mapping and no @glExternal.'),
  HelpOption('identityFields', 'string[]', 'Field names always used by equals/hashCode.', defaultValue: '[]'),
  HelpOption('disableCache', 'bool', 'Strip @glCache and @glCacheInvalidate from the generated client.', defaultValue: 'false'),
  HelpOption('includeNulls', 'bool',
      'Write the null of every nullable field and operation argument in toJson, toStore and variables. By default it is left out. @glIncludeNulls overrides it per argument, field, input or type.',
      defaultValue: 'false'),
  HelpOption('restNullable', 'bool', 'Every REST operation behaves as if it carried @glRestNullable.', defaultValue: 'false'),
  HelpOption('restNullableSuffix', 'string', 'Suffix of the nullable copy made for @glRestNullable (Product gives ProductRest).',
      defaultValue: defaultRestNullableSuffix),
  HelpOption('mapperStyle', 'string', 'Where @glMapsTo mappings go: methods on the source, or <Source>Mapper classes.',
      values: ['inline', 'class'], defaultValue: 'inline'),
  HelpOption('clientConfig', 'object', 'Client mode: one language key. See: glink -h client.'),
  HelpOption('serverConfig', 'object', 'Server mode: one framework key. See: glink -h server.'),
  HelpOption('mongodbConfig', 'object', 'Data layer: one language key, alone in the file. See: glink -h mongo.'),
];

// ── Client ───────────────────────────────────────────────────────────────────

Map<String, Object?> _clientExample(String language, Map<String, Object?> options, String outputDir) => {
      'schemaPaths': ['schema/*.graphql'],
      'mode': 'client',
      'outputDir': outputDir,
      'clientConfig': {language: options},
    };

HelpTopic _clientTopic() => HelpTopic(
      name: 'client',
      title: 'Client mode',
      summary: 'mode "client": a typed GraphQL client (and REST client for @glRest* operations) in one language.',
      configPath: 'clientConfig.<language>',
      rules: const [
        'Set "mode": "client" and exactly one language key under clientConfig.',
        'Operations are built from the schema: with autoGenerateQueries (default true) you write no query strings.',
        'Entry point is the generated GraphLinkClient; its adapters (HTTP, WebSocket) are generated unless you turn them off.',
      ],
      docs: '$_site/getting-started.html',
      children: [_dart(), _java(), _kotlin(), _typescript(), _swift(), _python(), _go()],
    );

List<HelpOption> _sharedClient(
  ClientLanguageConfig c, {
  bool nullableFieldsRequired = true,
}) =>
    [
      HelpOption.flag('generateAllFieldsFragments',
          'Generate a _all_fields_<Type> fragment per type. autoGenerateQueries needs it.', c.generateAllFieldsFragments),
      HelpOption.flag('autoGenerateQueries', 'Build the query string of every root field from those fragments.', c.autoGenerateQueries),
      const HelpOption('autoGenerateQueriesFor', 'object',
          'Only generate methods for the listed root fields: {"queries": [], "mutations": [], "subscriptions": []}.'),
      HelpOption('autoGenerateQueriesArgumentLimit', 'int|null',
          'Skip an auto-generated operation with more propagated arguments than this. null disables the cap.',
          defaultValue: '${c.autoGenerateQueriesArgumentLimit}'),
      HelpOption('maxFragmentBodySize', 'int|null',
          'Skip a fragment (and the operations using it) whose body is longer than this many characters. null disables the cap.',
          defaultValue: '${c.maxFragmentBodySize}'),
      const HelpOption('defaultAlias', 'string', 'Alias given to every generated query field that has none.'),
      HelpOption.flag('operationNameAsParameter', 'Pass the operation name to the HTTP adapter.', c.operationNameAsParameter),
      HelpOption.flag('captureErrors',
          'Every query and mutation returns the full response (data and errors) instead of throwing.', c.captureErrors),
      HelpOption.flag('strictEnums',
          'Throw on an enum value the schema does not declare. When false, enums get an unknownValue__ member.', c.strictEnums),
      HelpOption.flag('generateMappers', 'Generate @glMapsTo mappers (a server always does).', c.generateMappers),
      const HelpOption('persistedQueries', 'false|"apq"',
          'apq sends a hash first and retries with the text when the server has not seen it.',
          defaultValue: 'false'),
      HelpOption.flag('persistedQueriesUseGet', 'Send hash-only queries as GET. Needs persistedQueries: "apq".', c.persistedQueriesUseGet),
      HelpOption.flag('immutableTypeFields', 'Fields of response types are final / read-only.', c.immutableTypeFields),
      if (nullableFieldsRequired)
        HelpOption.flag('nullableFieldsRequired', 'Nullable fields are required constructor parameters.', c.nullableFieldsRequired),
    ];

HelpOption _queryListStyle(RestQueryListStyle value) => HelpOption.choice(
    'queryListStyle', RestQueryListStyle.values, value, 'How a list is sent in a REST query string: a=1&a=2 (repeat) or a=1,2 (comma).');

HelpOption _formNesting(RestFormNesting value) => HelpOption.choice(
    'formNesting', RestFormNesting.values, value, 'How nested inputs are keyed in REST queries, forms and multipart: a.b (dot) or a[b] (bracket).');

HelpOption _restHttpAdapter(List<Enum> values, String? current, String fallback) => HelpOption(
    'restHttpAdapter', 'string', 'HTTP adapter for @glRest* operations. none skips it and the factories take your own REST adapter.',
    values: [for (final v in values) v.name], defaultValue: current ?? fallback);

const _clientRules = [
  'A schema with @glRest* operations also gets REST methods; GraphQL and REST share the same client class.',
  'Regenerate after every schema change. Use glink -w to regenerate on save.',
];

HelpTopic _dart() {
  final c = DartClientConfig.fromJson({});
  return HelpTopic(
    name: 'dart',
    aliases: const ['flutter'],
    title: 'Dart / Flutter client',
    summary: 'Dart client with optional Flutter widgets for types and input forms.',
    configPath: 'clientConfig.dart',
    options: [
      const HelpOption('packageName', 'string', 'Dart package used in the imports of generated files (package:<name>/...).', required: true),
      HelpOption.choice('httpAdapter', DartHttpAdapter.values, c.httpAdapter, 'HTTP adapter to generate: package:http, Dio, or none.'),
      _restHttpAdapter(DartHttpAdapter.values, c.restHttpAdapter?.name, 'same as httpAdapter'),
      HelpOption.flag('generateAdapters', 'false skips the HTTP and WebSocket adapter files, for adapters you maintain.', c.generateAdapters),
      const HelpOption('autoGenerateQueriesDefaultAlias', 'string', 'Alias prefix of auto-generated query fields.'),
      HelpOption.flag('immutableInputFields', 'Fields of input classes are final.', c.immutableInputFields),
      const HelpOption('appLocalizationsImport', 'string', 'Import of an AppLocalizations class injected into Flutter widgets.'),
      const HelpOption('flutter', 'object',
          'Enables Flutter widgets (generateTypes, generateInputs, typesToSkip, inputsToSkip, defaultGap, booleanWidget, listWidget, '
          'defaultLabelPosition, defaultFormLayout, defaultRequiredIndicator, defaultDatePattern, persistDrafts, sdkVersion, designLibrary, ...). '
          'Omit the key for a plain client.'),
      ..._sharedClient(c),
      _queryListStyle(c.queryListStyle),
      _formNesting(c.formNesting),
    ],
    example: _clientExample('dart', {'packageName': 'my_app'}, 'lib/generated'),
    rules: _clientRules,
    docs: '$_site/dart-client.html',
  );
}

HelpTopic _java() {
  final c = JavaClientConfig.fromJson({'packageName': 'x'});
  return HelpTopic(
    name: 'java',
    title: 'Java client',
    summary: 'Java client: blocking, or Reactor, RxJava 3 and Mutiny with asyncStyle.',
    configPath: 'clientConfig.java',
    options: [
      const HelpOption('packageName', 'string', 'Java package of the generated files.', required: true),
      HelpOption.choice('wsAdapter', JavaWsAdapter.values, c.wsAdapter, 'WebSocket adapter: java.net.http, OkHttp, or none.'),
      HelpOption.choice('jsonCodec', JavaJsonCodec.values, c.jsonCodec, 'JSON codec helper to generate.'),
      HelpOption.choice('asyncStyle', JavaAsyncStyle.values, c.asyncStyle, 'Return type of operations: plain values, or Mono/Single/Uni.'),
      HelpOption.choice('reactiveHttpClient', JavaReactiveHttpClient.values, c.reactiveHttpClient,
          'Transport of the default adapter when asyncStyle is not blocking.'),
      _restHttpAdapter(JavaRestHttpAdapter.values, c.restHttpAdapter.name, 'jdk'),
      HelpOption.flag('inputAsRecord', 'Inputs are records (Java 16+) instead of classes with builders.', c.inputAsRecord),
      HelpOption.flag('typeAsRecord', 'Response types are records (Java 16+).', c.typeAsRecord),
      HelpOption.flag('jspecify', 'Add @NonNull / @Nullable from org.jspecify to generated fields.', c.jspecify),
      HelpOption.flag('immutableInputFields', 'Fields of input classes are private final.', c.immutableInputFields),
      ..._sharedClient(c),
      _queryListStyle(c.queryListStyle),
      _formNesting(c.formNesting),
    ],
    example: _clientExample('java', {'packageName': 'com.example.generated'}, 'src/main/java/com/example/generated'),
    rules: [..._clientRules, 'Generated Java compiles on Java 8, except the java11 transports and records.'],
    docs: '$_site/java-client.html',
  );
}

HelpTopic _kotlin() {
  final c = KotlinClientConfig.fromJson({'packageName': 'x'});
  return HelpTopic(
    name: 'kotlin',
    title: 'Kotlin client',
    summary: 'Kotlin client on coroutines and Flow.',
    configPath: 'clientConfig.kotlin',
    options: [
      const HelpOption('packageName', 'string', 'Kotlin package of the generated files.', required: true),
      HelpOption.choice('wsAdapter', KotlinWsAdapter.values, c.wsAdapter, 'WebSocket adapter: OkHttp, or none.'),
      _restHttpAdapter(KotlinWsAdapter.values, c.restHttpAdapter?.name, 'same as wsAdapter'),
      HelpOption.flag('inputAsDataClass', 'Inputs are data classes.', c.inputAsDataClass),
      HelpOption.flag('typeAsDataClass', 'Response types are data classes.', c.typeAsDataClass),
      ..._sharedClient(c),
      _queryListStyle(c.queryListStyle),
      _formNesting(c.formNesting),
    ],
    example: _clientExample('kotlin', {'packageName': 'com.example.generated'}, 'src/main/kotlin/com/example/generated'),
    rules: _clientRules,
    docs: '$_site/kotlin-client.html',
  );
}

HelpTopic _typescript() {
  final c = TypeScriptClientConfig.fromJson({});
  return HelpTopic(
    name: 'typescript',
    aliases: const ['ts'],
    title: 'TypeScript client',
    summary: 'TypeScript client on fetch or axios, promises or RxJS observables.',
    configPath: 'clientConfig.typescript',
    options: [
      HelpOption.choice('httpAdapter', TypeScriptHttpAdapter.values, c.httpAdapter, 'HTTP adapter: fetch, axios, or none.'),
      _restHttpAdapter(TypeScriptHttpAdapter.values, c.restHttpAdapter?.name, 'same as httpAdapter'),
      HelpOption.flag('generateDefaultWsAdapter', 'Generate the default WebSocket adapter.', c.generateDefaultWsAdapter),
      HelpOption.flag('observables', 'Subscriptions and operations use RxJS observables instead of promises.', c.observables),
      HelpOption.flag('optionalNullableInputFields', 'Nullable input fields are optional (?:).', c.optionalNullableInputFields),
      ..._sharedClient(c, nullableFieldsRequired: false),
      _queryListStyle(c.queryListStyle),
      _formNesting(c.formNesting),
    ],
    example: _clientExample('typescript', {}, 'src/generated'),
    rules: _clientRules,
    docs: '$_site/typescript-client.html',
  );
}

HelpTopic _swift() {
  final c = SwiftClientConfig.fromJson({'moduleName': 'x'});
  return HelpTopic(
    name: 'swift',
    title: 'Swift client',
    summary: 'Swift client on URLSession with async/await.',
    configPath: 'clientConfig.swift',
    options: [
      const HelpOption('moduleName', 'string', 'Swift module name of the generated files.', required: true),
      HelpOption.choice('wsAdapter', SwiftWsAdapter.values, c.wsAdapter, 'WebSocket adapter: URLSessionWebSocketTask, or none.'),
      _restHttpAdapter(SwiftWsAdapter.values, c.restHttpAdapter?.name, 'same as wsAdapter'),
      ..._sharedClient(c),
      _queryListStyle(c.queryListStyle),
      _formNesting(c.formNesting),
    ],
    example: _clientExample('swift', {'moduleName': 'MyApp'}, 'Sources/MyApp/Generated'),
    rules: _clientRules,
    docs: '$_site/swift-client.html',
  );
}

HelpTopic _python() {
  final c = PythonClientConfig.fromJson({});
  return HelpTopic(
    name: 'python',
    aliases: const ['py'],
    title: 'Python client',
    summary: 'Python client: pydantic v2 models, httpx and websockets.',
    configPath: 'clientConfig.python',
    options: [
      HelpOption.choice('httpAdapter', PythonHttpAdapter.values, c.httpAdapter, 'HTTP adapter: httpx, or none.'),
      HelpOption.choice('wsAdapter', PythonWsAdapter.values, c.wsAdapter, 'WebSocket adapter: websockets, or none.'),
      _restHttpAdapter(PythonHttpAdapter.values, c.restHttpAdapter?.name, 'same as httpAdapter'),
      ..._sharedClient(c),
      _queryListStyle(c.queryListStyle),
      _formNesting(c.formNesting),
    ],
    example: _clientExample('python', {}, 'generated'),
    rules: _clientRules,
    docs: '$_site/python-client.html',
  );
}

HelpTopic _go() {
  final c = GoClientConfig.fromJson({});
  return HelpTopic(
    name: 'go',
    aliases: const ['golang'],
    title: 'Go client',
    summary: 'Go client: one flat package, net/http and a WebSocket adapter.',
    configPath: 'clientConfig.go',
    options: [
      HelpOption('packageName', 'string', 'Go package name of the generated files.', defaultValue: c.packageName),
      HelpOption.choice('httpAdapter', GoHttpAdapter.values, c.httpAdapter, 'HTTP adapter: net/http, or none.'),
      HelpOption.choice('wsAdapter', GoWsAdapter.values, c.wsAdapter, 'WebSocket adapter: coder/websocket, or none.'),
      _restHttpAdapter(GoHttpAdapter.values, c.restHttpAdapter?.name, 'same as httpAdapter'),
      ..._sharedClient(c),
      _queryListStyle(c.queryListStyle),
      _formNesting(c.formNesting),
    ],
    example: _clientExample('go', {'packageName': 'graphlink'}, 'graphlink'),
    rules: _clientRules,
    docs: '$_site/go-client.html',
  );
}

// ── Server ───────────────────────────────────────────────────────────────────

Map<String, Object?> _serverExample(String framework, Map<String, Object?> options, String outputDir) => {
      'schemaPaths': ['schema/*.graphql'],
      'mode': 'server',
      'outputDir': outputDir,
      'serverConfig': {framework: options},
    };

HelpTopic _serverTopic() => HelpTopic(
      name: 'server',
      title: 'Server mode',
      summary: 'mode "server": types, service interfaces and resolvers for a GraphQL server; you implement the services.',
      configPath: 'serverConfig.<framework>',
      rules: const [
        'Set "mode": "server" (the default) and exactly one framework key under serverConfig.',
        'The generator writes the service interfaces and the wiring; the business logic lives in your implementations of those services.',
        '@glRest* operations are served too, next to the GraphQL endpoint.',
        'serverConfig.openapi serves the OpenAPI spec of the REST operations. See: glink -h server openapi.',
      ],
      docs: '$_site/spring-server.html',
      children: [_spring(), _kotlinSpring(), _express(), _nest(), _fastapi(), _django(), _openapi()],
    );

List<HelpOption> _entryPointOptions(
        {required int port, required String graphqlPath, String entryDescription = 'Generate the ready-to-call entry point.'}) =>
    [
      HelpOption('port', 'int', 'Port recorded for the entry point.', defaultValue: '$port'),
      HelpOption('graphqlPath', 'string', 'HTTP and WebSocket path of the GraphQL endpoint.', defaultValue: graphqlPath),
      HelpOption.flag('generateEntryPoint', entryDescription, true),
      HelpOption.flag('injectContext', 'Every service method gets the GraphLink context. Otherwise only @glInjectContext fields do.', false),
      HelpOption.flag('useResolveInfo', 'Service methods of resolver-backed fields get the resolve info.', false),
    ];

HelpTopic _spring() {
  final c = SpringServerConfig.fromJson({'basePackage': 'x'});
  return HelpTopic(
    name: 'spring',
    aliases: const ['springboot', 'java'],
    title: 'Spring Boot server (Java)',
    summary: 'Spring for GraphQL: types, service interfaces and @Controller classes. Blocking, or WebFlux with reactive.',
    configPath: 'serverConfig.spring',
    options: [
      const HelpOption('basePackage', 'string', 'Java base package of the generated files.', required: true),
      HelpOption.flag('generateControllers', 'Generate @Controller classes with the @QueryMapping / @MutationMapping methods.', c.generateControllers),
      HelpOption.flag('generateRepositories', 'Generate JPA repositories for types marked @glRepository.', c.generateRepositories),
      HelpOption.flag('reactive', 'WebFlux: services return Mono and Flux.', c.reactive),
      HelpOption.flag('useSpringSecurity', 'Propagate the Spring Security context to services (MVC).', c.useSpringSecurity),
      HelpOption.flag('injectContext', 'Pass the GraphLink context to every service method.', c.injectContext),
      HelpOption.flag('inputAsRecord', 'Inputs are records.', c.inputAsRecord),
      HelpOption.flag('typeAsRecord', 'Types are records.', c.typeAsRecord),
      HelpOption.flag('jspecify', 'Add @NonNull / @Nullable from org.jspecify.', c.jspecify),
      HelpOption.flag('immutableInputFields', 'Input fields are final.', c.immutableInputFields),
      HelpOption.flag('immutableTypeFields', 'Type fields are final. Spring GraphQL sets fields through setters, so keep false.', c.immutableTypeFields),
      HelpOption.flag('generateSchema', 'Copy the schema to schemaTargetPath.', c.generateSchema),
      const HelpOption('schemaTargetPath', 'string', 'Where the schema is copied. Required with generateSchema.'),
    ],
    example: _serverExample('spring', {'basePackage': 'com.example.generated'}, 'src/main/java/com/example/generated'),
    rules: const ['Implement each generated service interface and register it as a Spring bean.'],
    docs: '$_site/spring-server.html',
  );
}

HelpTopic _kotlinSpring() {
  final c = KotlinSpringServerConfig.fromJson({'basePackage': 'x'});
  return HelpTopic(
    name: 'kotlinSpring',
    aliases: const ['kotlin'],
    title: 'Spring Boot server (Kotlin)',
    summary: 'Spring for GraphQL in Kotlin: suspend or blocking services.',
    configPath: 'serverConfig.kotlinSpring',
    options: [
      const HelpOption('basePackage', 'string', 'Kotlin base package of the generated files.', required: true),
      HelpOption.flag('generateControllers', 'Generate @Controller classes.', c.generateControllers),
      HelpOption.flag('generateRepositories', 'Generate JPA repositories for types marked @glRepository.', c.generateRepositories),
      HelpOption.flag('blockingServices', 'Blocking services run on Dispatchers.IO; false makes them suspend functions.', c.blockingServices),
      HelpOption.flag('injectContext', 'Pass the GraphLink context to every service method.', c.injectContext),
      HelpOption.flag('inputAsDataClass', 'Inputs are data classes.', c.inputAsDataClass),
      HelpOption.flag('typeAsDataClass', 'Types are data classes.', c.typeAsDataClass),
      HelpOption.flag('immutableInputFields', 'Input fields are val.', c.immutableInputFields),
      HelpOption.flag('immutableTypeFields', 'Type fields are val.', c.immutableTypeFields),
      HelpOption.flag('generateSchema', 'Copy the schema to schemaTargetPath.', c.generateSchema),
      const HelpOption('schemaTargetPath', 'string', 'Where the schema is copied. Required with generateSchema.'),
    ],
    example: _serverExample('kotlinSpring', {'basePackage': 'com.example.generated'}, 'src/main/kotlin/com/example/generated'),
    rules: const ['Implement each generated service interface and register it as a Spring bean.'],
    docs: '$_site/spring-server.html',
  );
}

HelpTopic _express() => HelpTopic(
      name: 'expressApollo',
      aliases: const ['express', 'apollo'],
      title: 'Express + Apollo server (TypeScript)',
      summary: 'Express with Apollo Server 5: service interfaces and createServer(services).',
      configPath: 'serverConfig.expressApollo',
      options: _entryPointOptions(
          port: 4000, graphqlPath: '/graphql', entryDescription: 'Write src/generated/index.ts with createServer(services).'),
      example: _serverExample('expressApollo', {'port': 4000}, 'src/generated'),
      rules: const ['Implement the generated service interfaces and pass them to createServer.'],
      docs: '$_site/express-apollo.html',
    );

HelpTopic _nest() => HelpTopic(
      name: 'nestApollo',
      aliases: const ['nest', 'nestjs'],
      title: 'NestJS + Apollo server (TypeScript)',
      summary: 'NestJS: abstract-class services, resolvers and GraphLinkModule.',
      configPath: 'serverConfig.nestApollo',
      options: _entryPointOptions(
          port: 3000, graphqlPath: '/graphql', entryDescription: 'Write graphlink.module.ts and index.ts.'),
      example: _serverExample('nestApollo', {}, 'src/generated'),
      rules: const ['Provide each generated abstract service in a module and import GraphLinkModule.'],
      docs: '$_site/nestjs-apollo.html',
    );

HelpTopic _fastapi() => HelpTopic(
      name: 'fastapiAriadne',
      aliases: const ['fastapi', 'ariadne'],
      title: 'FastAPI + Ariadne server (Python)',
      summary: 'FastAPI with Ariadne: Protocol services, pydantic models and create_app.',
      configPath: 'serverConfig.fastapiAriadne',
      options: _entryPointOptions(
          port: 8000, graphqlPath: '/graphql', entryDescription: 'Write app.py with GraphLinkServices and create_app.'),
      example: _serverExample('fastapiAriadne', {}, 'generated'),
      rules: const ['Implement the generated Protocol services and pass them to create_app.', 'Keep graphql-core below 3.2.14.'],
      docs: '$_site/fastapi-ariadne.html',
    );

HelpTopic _django() => HelpTopic(
      name: 'djangoAriadne',
      aliases: const ['django'],
      title: 'Django + Ariadne server (Python)',
      summary: 'Django with Ariadne: the same services as FastAPI, served through urlpatterns.',
      configPath: 'serverConfig.djangoAriadne',
      options: _entryPointOptions(
          port: 8000, graphqlPath: '/graphql', entryDescription: 'Write the entry point with create_urlpatterns.'),
      example: _serverExample('djangoAriadne', {}, 'generated'),
      rules: const ['Same options as fastapiAriadne.', 'Keep graphql-core below 3.2.14.'],
      docs: '$_site/django-ariadne.html',
    );

HelpTopic _openapi() {
  const c = OpenApiConfig();
  return HelpTopic(
    name: 'openapi',
    title: 'OpenAPI for REST operations',
    summary: 'Writes and serves an OpenAPI 3.1 spec and a Swagger UI page for the @glRest* operations.',
    configPath: 'serverConfig.openapi',
    options: [
      const HelpOption('file', 'string', 'Where to write the spec, relative to the working directory.'),
      HelpOption.flag('serve', 'Generate the routes that serve the spec and the docs page. false writes the file only.', c.serve),
      HelpOption('specPath', 'string', 'Route serving the spec. Starts with /.', defaultValue: c.specPath),
      HelpOption('docsPath', 'string', 'Route serving Swagger UI. Starts with /, differs from specPath.', defaultValue: c.docsPath),
      const HelpOption('title', 'string', 'info.title of the spec and the page title.', defaultValue: '""'),
      HelpOption('version', 'string', 'info.version of the spec.', defaultValue: c.version),
      HelpOption('serverUrl', 'string', 'servers[0].url of the spec.', defaultValue: c.serverUrl),
    ],
    example: {
      'serverConfig': {
        'spring': {'basePackage': 'com.example.generated'},
        'openapi': {'file': 'build/openapi.json', 'title': 'My API', 'version': '1.0.0'},
      },
    },
    docs: '$_site/openapi.html',
  );
}

// ── Data layer ───────────────────────────────────────────────────────────────

HelpTopic _mongoTopic() => const HelpTopic(
      name: 'mongo',
      aliases: ['mongodb', 'data', 'datalayer', 'db'],
      title: 'Data layer: a generated MongoDB client (alpha)',
      summary: 'Entities, filters, patches and operations declared in GraphQL become a typed MongoDB client. '
          'No ORM and no migrations: a method builds a command, hands it to an adapter and decodes the result.',
      configPath: 'mongodbConfig.<language>',
      options: [
        HelpOption('java', 'object', 'Java client of the database. Options of clientConfig.java (packageName, ...). Adapter: org.mongodb:mongodb-driver-sync.'),
        HelpOption('kotlin', 'object', 'Kotlin client. Options of clientConfig.kotlin. Adapter: org.mongodb:mongodb-driver-kotlin-coroutine.'),
        HelpOption('typescript', 'object', 'TypeScript client. Options of clientConfig.typescript. Adapter: mongodb.'),
        HelpOption('python', 'object', 'Python client. Options of clientConfig.python. Adapter: pymongo (and pydantic).'),
        HelpOption('go', 'object', 'Go client. Options of clientConfig.go. Adapter: go.mongodb.org/mongo-driver/v2.'),
        HelpOption('dart', 'object', 'Dart client. Options of clientConfig.dart. Adapter: mongo_dart.'),
        HelpOption('swift', 'object', 'Swift gets the entity classes (toStore / fromStore) and no client.'),
        HelpOption('generateAdapters', 'bool', 'Write the reference adapter on the official driver. false: write your own GLDbAdapter.',
            defaultValue: 'true'),
        HelpOption('includeNulls', 'bool',
            'Write the null of nullable fields in toStore. Default: the top-level includeNulls, which toJson always follows.'),
      ],
      example: {
        'schemaPaths': ['schema/*.graphql'],
        'typeMappings': {'DateTime': 'String'},
        'outputDir': 'src/main/java/com/example/db',
        'mongodbConfig': {
          'java': {'packageName': 'com.example.db'}
        },
      },
      notes: [
        'A config with only mongodbConfig (no clientConfig, no serverConfig, no mode) generates the data layer and nothing else.',
        'Entities, embedded types and operation inputs get toStore / fromStore, not toJson / fromJson. @glJson asks for them.',
        'A null member of a filter drops its condition; a null member of a patch leaves the field untouched.',
        'includeNulls changes toStore only. {f: null} matches missing and null in MongoDB; \$exists, validators and sparse unique indexes tell them apart.',
        'Java replaces a null input field by its schema default before toStore, unless the top-level includeNulls or @glIncludeNulls writes the null.',
        'Writes are checked at generation time: a native write that would leave a document unreadable is refused.',
      ],
      rules: [
        'Entity: type X @glEntity(name: "collection") with exactly one @glId field. @glField(name:, storage: COLUMNS) renames or flattens a field.',
        'Filter: input XFilter @glFilter(entity: "X"). Patch: input XPatch @glPatch(entity: "X"). Operators are members like totalFilter and totalUpdate.',
        'Operations: fields of extend type Query / Mutation @glData(entity: "X") become methods. The return type says what they do: [X!]! reads many, X reads one, Long! counts, ID! inserts, GLUpdateResult updates, GLUpsertResult upserts, GLDeleteResult deletes, X with a filter and a patch is findAndModify.',
        'An update or delete whose filter is empty throws before the database is called, unless the field has @glAllowEmptyFilter.',
        'A DateTime is RFC 3339 with an offset and at most milliseconds; an ObjectId is 24 hex digits; NaN and infinities are refused in a Float.',
        'Aggregations: a result type whose fields carry @glGroupBy(field:, trunc:, part:) or @glAggregate(fn:, field:).',
        'Resolved fields: @glResolved fills a field when selected. Native: @glData(native: "...") or nativeFile: runs a hand-written command with {"\$gl": "arg"} slots.',
        'List elements: the update member of a list of embedded objects has update (matching elements) and updateAll.',
        'Run glink -c glink.json again after every schema change; never edit the generated client.',
      ],
      docs: '$_site/data-layer.html',
    );
