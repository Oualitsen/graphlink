import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/model/built_in_dirctive_definitions.dart';
import 'package:graphlink/src/model/gl_directives_mixin.dart';
import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_input_definition.dart';
import 'package:graphlink/src/model/gl_queries.dart';
import 'package:graphlink/src/model/gl_type_definition.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/model/token_info.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_entity_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_native_extension.dart';

const glUpdateResult = 'GLUpdateResult';
const glUpsertResult = 'GLUpsertResult';
const glDeleteResult = 'GLDeleteResult';
const glWriteResultTypes = {glUpdateResult, glUpsertResult, glDeleteResult};

const _skipDirectives = [glSkipOnClient, glSkipOnServer];

extension GLGrammarDataExtension on GLParser {
  /// Copies the `@glData` of a `Query` / `Mutation` block, `type` or `extend type`, onto the fields declared in that
  /// block. Runs before `mergeTokens()`, which would otherwise put the directive on the whole root type.
  void spreadDataDirective() {
    final roots = _rootNames;
    for (final blocks in extensibleTokens.values) {
      for (final block in blocks.data) {
        if (block is! GLDirectivesMixin) continue;
        final directive = (block as GLDirectivesMixin).getDirectiveByName(glData);
        if (directive == null) continue;
        if (block is! GLTypeDefinition || !roots.contains(block.token)) {
          throw ParseException('${block.token}: $glData goes on a root type, or on one of its fields',
              info: directive.tokenInfo);
        }
        if (directive.getArgValue(glDataNativeArg) != null || directive.getArgValue(glDataNativeFileArg) != null) {
          throw ParseException('${block.token}: $glDataNativeArg and $glDataNativeFileArg go on a field, not on a root type',
              info: directive.tokenInfo);
        }
        final entity = directive.getArgValue(glDataEntityArg);
        for (final field in block.fields) {
          final own = field.getDirectiveByName(glData);
          if (own != null && entity != null && own.getArgValue(glDataEntityArg) == null) {
            own.addArg(glDataEntityArg, entity);
          }
          field.addDirectiveIfAbsent(directive);
        }
        block.removeDirectiveByName(glData);
      }
    }
  }

  void validateDataFieldPlacement() {
    final roots = _rootNames;
    for (final type in [...types.values, ...interfaces.values]) {
      if (roots.contains(type.token)) continue;
      for (final field in type.fields) {
        _rejectDataDirective(field, '${type.token}.${field.name.token}', field.name);
      }
    }
    for (final input in inputs.values) {
      for (final field in input.fields) {
        _rejectDataDirective(field, '${input.token}.${field.name.token}', field.name);
      }
    }
  }

  /// Entities, everything reachable from their fields, the interfaces only those implement, and the write results.
  /// The other types belong to the app.
  Set<String> get dataTypeNames {
    final reached = {...entityTypes, ...nativeResultTypes};
    final pending = reached.toList();
    while (pending.isNotEmpty) {
      for (final field in pending.removeLast().fields) {
        final type = types[field.type.firstType.token];
        if (type != null && reached.add(type)) pending.add(type);
      }
    }
    final names = {for (final type in reached) type.token, ...glWriteResultTypes};
    for (final name in interfaces.keys) {
      final implementers = types.values.where((t) => t.interfaceNames.any((i) => i.token == name));
      if (implementers.isNotEmpty && implementers.every((t) => names.contains(t.token))) names.add(name);
    }
    return names;
  }

  /// Data types are never part of the app: only `@glData` operations touch them, and those return nothing of the app's.
  void separateDataFromApp() {
    final data = dataTypeNames;
    _checkRootFields(data);
    _rejectDataInAppDeclarations(data);
  }

  void _checkRootFields(Set<String> data) {
    for (final queryType in GLQueryType.values) {
      final root = types[schema.getByQueryType(queryType)];
      for (final field in root?.fields ?? const <GLField>[]) {
        final path = '${root!.token}.${field.name.token}';
        final returned = field.type.firstType.token;
        final dataInput = _dataInputOf(field);
        if (queryType == GLQueryType.subscription && !store.supportsSubscriptions) {
          if (field.hasDirective(glData) || data.contains(returned) || dataInput != null) {
            throw ParseException('$path: subscriptions are not supported by the ${store.name} data layer yet',
                info: field.name);
          }
          continue;
        }
        if (field.hasDirective(glData)) {
          if (_isObjectName(returned) && !data.contains(returned)) {
            throw ParseException('$path is $glData, so it cannot return the app type $returned', info: field.name);
          }
          continue;
        }
        if (data.contains(returned)) {
          throw ParseException(
              _isEntityOrResult(returned)
                  ? '$path returns $returned, so it must be marked $glData'
                  : '$path returns the data type $returned, which the app cannot serve',
              info: field.name);
        }
        if (dataInput != null) {
          throw ParseException('$path takes ${dataInput.token}, so it must be marked $glData', info: field.name);
        }
      }
    }
  }

  GLInputDefinition? _dataInputOf(GLField field) {
    for (final argument in field.arguments) {
      final input = inputs[argument.type.firstType.token];
      if (input != null && _isDataInput(input)) return input;
    }
    return null;
  }

  /// An operation, batched or not, belongs to the database or to the API.
  void rejectMixedOperations() {
    for (final query in queries.values) {
      final root = types[schema.getByQueryType(query.type)];
      String? dataField;
      String? apiField;
      for (final element in query.elements) {
        final field = root?.getFieldByName(element.token);
        if (field == null || element.token == GLParser.typename) continue;
        if (field.hasDirective(glData)) {
          dataField ??= element.token;
        } else {
          apiField ??= element.token;
        }
      }
      if (dataField != null && apiField != null) {
        throw ParseException('${query.tokenInfo.token}: mixes the database field $dataField with the API field $apiField',
            info: query.tokenInfo);
      }
    }
  }

  void _rejectDataInAppDeclarations(Set<String> data) {
    final roots = _rootNames;
    final appTypes = types.values.where((t) => !roots.contains(t.token) && !data.contains(t.token));
    final dataInterfaces = {
      for (final type in types.values.where((t) => data.contains(t.token))) ...type.interfaceNames.map((n) => n.token)
    };
    for (final type in [...appTypes, ...interfaces.values.where((i) => !dataInterfaces.contains(i.token))]) {
      for (final field in type.fields) {
        final token = field.type.firstType.token;
        if (data.contains(token)) {
          throw ParseException('${type.token}.${field.name.token}: $token is a data type, which an app type cannot hold',
              info: field.name);
        }
      }
    }
    for (final type in [...appTypes, ...interfaces.values]) {
      final target = type.getDirectiveByName(glSkipOnServer)?.getArgValueAsString(glMapTo);
      if (target != null && data.contains(target)) {
        throw ParseException('${type.token}: $target is a data type, which an app type cannot map to', info: type.tokenInfo);
      }
    }
    for (final union in unions.values) {
      for (final member in union.typeNames) {
        if (data.contains(member.token)) {
          throw ParseException('${union.token}: ${member.token} is a data type, which a union cannot include',
              info: member);
        }
      }
    }
    for (final input in inputs.values.where((i) => !_isDataInput(i))) {
      for (final field in input.fields) {
        final nested = inputs[field.type.firstType.token];
        if (nested != null && _isDataInput(nested)) {
          throw ParseException(
              '${input.token}.${field.name.token}: ${nested.token} is a data input, which an app input cannot hold',
              info: field.name);
        }
      }
    }
  }

  bool _isDataInput(GLInputDefinition input) => input.hasDirective(glFilter) || input.hasDirective(glPatch);

  bool _isEntityOrResult(String name) =>
      glWriteResultTypes.contains(name) || (types[name] != null && isEntity(types[name]!));

  bool _isObjectName(String name) =>
      types.containsKey(name) || interfaces.containsKey(name) || unions.containsKey(name);

  /// The data layer stores every field it is given, so the API's skip directives have no meaning on what it reads and
  /// writes: accepting them would silently drop data.
  void rejectSkipOnDataDeclarations() {
    final storeTypes = {...entityTypes, ...embeddedTypes};
    final storedEnums = <String>{};
    for (final type in storeTypes) {
      _rejectSkip(type, type.token, type.tokenInfo);
      for (final field in type.fields) {
        _rejectSkip(field, '${type.token}.${field.name.token}', field.name);
        storedEnums.add(field.type.firstType.token);
      }
    }
    for (final definition in enums.values.where((e) => storedEnums.contains(e.token))) {
      _rejectSkip(definition, definition.token, definition.tokenInfo);
      for (final value in definition.values) {
        _rejectSkip(value, '${definition.token}.${value.value.token}', value.value);
      }
    }
    for (final input in inputs.values.where((i) => i.hasDirective(glFilter) || i.hasDirective(glPatch))) {
      _rejectSkip(input, input.token, input.tokenInfo);
    }
    for (final rootName in _rootNames) {
      for (final field in types[rootName]?.fields.where((f) => f.hasDirective(glData)) ?? const <GLField>[]) {
        _rejectSkip(field, '$rootName.${field.name.token}', field.name);
      }
    }
  }

  Set<String> get _rootNames => {for (final type in GLQueryType.values) schema.getByQueryType(type)};

  void _rejectDataDirective(GLDirectivesMixin element, String path, TokenInfo info) {
    if (element.hasDirective(glData)) {
      throw ParseException('$path: $glData only applies to the fields of the root types', info: info);
    }
  }

  void _rejectSkip(GLDirectivesMixin element, String path, TokenInfo info) {
    for (final directive in _skipDirectives) {
      if (element.hasDirective(directive)) {
        throw ParseException('$path: $directive is not allowed on what the data layer reads or writes', info: info);
      }
    }
  }
}
