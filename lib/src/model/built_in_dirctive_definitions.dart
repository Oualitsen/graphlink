///
/// Adds a code such as annotations as a prefix to the generated code
///
const glDecorators = "@glDecorators";

///
/// Skips generating on server
///
const glSkipOnServer = "@glSkipOnServer";
const glMapTo = "mapTo";

///
/// Argument to generate a batch mapping, defaults to true
///
const glBatch = "batch";

///
/// Skips generating on client
///
const glSkipOnClient = "@glSkipOnClient";


///
/// Adds methods to a Service with a given name.
/// By default, a service name is generated based the return type of the query/mutation/subscription
///
const glServiceName = "@glServiceName";
const glServiceNameArg = "name";

///
/// Applied only on client.
/// Generates a class with the given name if possible.
///
const glTypeNameDirective = "@glTypeName";

///
/// Generates equals and hashcode
///
const glEqualsHashcode = "@glEqualsHashcode";

const includeDirective = "@include";

const skipDirective = "@skip";

const deprecatedDirective = "@deprecated";
const oneOf = "@oneOf";

/// Writes a null of a field or argument; without it (and without `includeNulls`) the null is left out.
const glIncludeNulls = "@glIncludeNulls";
const glIncludeNullsIf = "if";

/// The store side of [glIncludeNulls], set by the parser only: a schema cannot write a `#` in a name.
const glStoreIncludeNulls = "@glIncludeNulls#store";

const specifiedByDirective = "@specifiedBy";

///
/// Generates a spring data jpa.
///
const glRepository = "@glRepository";
const glType = "glType";
const glIdType = "glIdType";
const glExternal = "@glExternal";
const glInterfaceFieldAsProperties = "@glInterfaceFieldAsProperties";

///
/// Used for internally generated objects
/// Any object with this decorator will be sikpped in all fields fragment generation, ui generation
/// and other stuff in the future
///
const glInternal = "@glInternal";

/// Forces (`true`) or drops (`false`) the generated `toJson` / `fromJson` of a type, input or interface.
const glJson = "@glJson";
const glJsonToArg = "toJson";
const glJsonFromArg = "fromJson";

///
/// When a method (from query/mutation/subscription) is decorated with this directive,
/// the controller will call a validation method named validateXXX before calling the service method.
///

const glValidate = "@glValidate";
const glValidateMethodPrefix = "validate";

const glExternalArg = glClass;
const glClass = "glClass";
const glImport = "glImport";

const glTypeNameDirectiveArgumentName = "name";
const glEqualsHashcodeArgumentName = "fields";
const glDecoratorsArgumentName = "value";

const glAnnotation = "glAnnotation";
const glApplyOnFields = "glApplyOnFields";
const glOnClient = "glOnClient";
const glOnServer = "glOnServer";

///
/// cache annotations
///
const glCache = "@glCache";
const glCacheTTL = "ttl";
const glNoCache = "@glNoCache";
const glCacheInvalidate = "@glCacheInvalidate";
const glCacheTagList = "tags";
const glCacheArgAll = "all";
const glCacheArgStaleIfOffline = "staleIfOffline";

/// Declared on a type or input (repeatable): generates a toXxx() method for each target type or input.
const glMapsTo = "@glMapsTo";
const glMapsToType = "type";

/// Aliases a field to a differently-named field on a mapping target (repeatable, one per target).
const glMapField = "@glMapField";
const glMapFieldTo = "to";
const glMapFieldTarget = "target";

/// Marks a scalar as a file upload type.
/// The generator will produce GLUpload (Dart) / GLUpload (Java) as the type,
/// and multipart/form-data transport for any mutation that uses it.
const glUpload = "@glUpload";

/// Controls inline expansion depth for cyclic types in all-fields fragment generation.
/// When a cycle is detected, the generator inlines the cyclic type's fields up to
/// [glExpandDepth] levels instead of emitting a fragment spread (which would be invalid).
/// Default depth is 1 (one level of inline expansion).
const glExpand = "@glExpand";
const glExpandDepth = "depth";

/// When applied to a query or mutation, errors are returned inline inside the response
/// object instead of being thrown. The method never throws for GraphQL-level errors.
/// The caller checks response.hasErrors instead of using try/catch.
const glCaptureErrors = "@glCaptureErrors";

/// Declares a domain error: the type becomes an exception class on the clients and is not a type of the API.
const glError = "@glError";
const glErrorFieldArg = "field";
const glErrorValueArg = "value";
const glErrorStatusArg = "status";
const glThrows = "@glThrows";
const glThrowsErrorsArg = "errors";

/// Data layer — see plans/data-layer-mongo.md.
const glEntity = "@glEntity";
const glEntityNameArg = "name";
const glId = "@glId";
const glField = "@glField";
const glFieldNameArg = "name";
const glFieldStorageArg = "storage";
const glFieldPrefixArg = "prefix";
const glFilter = "@glFilter";
const glFilterEntityArg = "entity";
const glPatch = "@glPatch";
const glPatchEntityArg = "entity";
const glAllowEmptyFilter = "@glAllowEmptyFilter";
const glResolved = "@glResolved";
const glResolvedByArg = "by";
const glResolvedByTypeArg = "byType";
const glResolvedInferArg = "infer";
const glData = "@glData";
const glDataEntityArg = "entity";
const glDataNativeArg = "native";
const glDataNativeFileArg = "nativeFile";
const glGroupBy = "@glGroupBy";
const glGroupByFieldArg = "field";
const glGroupByTruncArg = "trunc";
const glGroupByPartArg = "part";
const glAggregate = "@glAggregate";
const glAggregateFnArg = "fn";
const glAggregateFieldArg = "field";
const glGeo = "@glGeo";
const glGeoTypeArg = "type";

/// REST operations — see rest-client-specs.md.
const glRest = "@glRest";
const glRestPrefix = "@glRestPrefix";
const glRestPath = "@glRestPath";
const glRestParam = "@glRestParam";
const glRestHeader = "@glRestHeader";
const glRestBody = "@glRestBody";
const glRestField = "@glRestField";
const glRestPart = "@glRestPart";
const glRestDiscriminator = "@glRestDiscriminator";
const glRestNullable = "@glRestNullable";
const glDownload = "@glDownload";
const glVoid = "@glVoid";

const glRestPathArg = "path";
const glRestMethodArg = "method";
const glRestContentTypeArg = "contentType";
const glRestAcceptArg = "accept";
const glRestResponseArg = "response";
const glRestResponsePathArg = "responsePath";
const glRestNameArg = "name";
const glRestEncodingArg = "encoding";
const glRestDiscriminatorFieldArg = "field";
const glRestDiscriminatorValuesArg = "values";

///
/// Per-type opt-out from the default strict (real schema nullability) server generation.
/// A type marked @glServerLenient has its fields forced all-nullable on the server, exactly as
/// every type did before @glStrict (see plans/glstrict-consolidated.md). It still gets a
/// generated GL<Type>Projection interface and `implements` it — only its own field
/// nullability reverts to all-nullable.
const glServerLenient = "@glServerLenient";

///
/// Per-field opt-in to inject the request context into a resolver method.
/// On a query/mutation/subscription field (or a @glSkipOnServer relation
/// field), the generated service/controller method receives the target's
/// request-context parameter (Spring `GraphQLContext`, Apollo `context`).
/// Equivalent to enabling the global `injectContext` config for just that
/// field; the two are OR'd together.
///
const glInjectContext = "@glInjectContext";

const glIntercept = "@glIntercept";
const glInterceptTagArg = "tag";


var jspecifyNullable = '@Nullable';
var jspecifyNonNull = '@NonNull';

