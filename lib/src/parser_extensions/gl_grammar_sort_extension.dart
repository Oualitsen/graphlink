import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/extensions.dart';
import 'package:graphlink/src/model/built_in_dirctive_definitions.dart';
import 'package:graphlink/src/model/gl_enum_definition.dart';
import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_type_definition.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/model/token_info.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_aggregate_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_entity_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_resolved_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_storage_extension.dart';

enum GLSortOrder { ascending, descending }

const sortDirectionEnumName = 'GLSortDirection';

const _sortableBuiltIns = {'ID', 'Boolean', 'String', 'Int', 'Long', 'Float', 'Date', 'DateTime', 'BigDecimal'};

const _sortDirections = {'ASC': GLSortOrder.ascending, 'DESC': GLSortOrder.descending};

class _SortKey {
  final String valueName;
  final String fieldPath;
  final String storedPath;

  const _SortKey(this.valueName, this.fieldPath, this.storedPath);
}

extension GLGrammarSortExtension on GLParser {
  String sortFieldEnumName(GLTypeDefinition entity) => 'GL${entity.token}SortField';

  /// The dotted stored path a value of a sort field enum stands for.
  String? sortPathOf(GLEnumValue value) => sortPaths[value];

  GLSortOrder? sortOrderOf(GLEnumValue value) => sortOrders[value];

  /// Adds a sort field enum per entity and the shared direction enum, for database output.
  void generateSortEnums() {
    if (!storeSerialization || entityTypes.isEmpty) return;
    for (final entity in entityTypes.toList()) {
      final keys = <String, _SortKey>{};
      final name = sortFieldEnumName(entity);
      for (final key in _sortKeys(entity, const [], '', {entity})) {
        final other = keys[key.valueName];
        if (other != null) {
          throw ParseException(
              "$name: '${other.fieldPath}' and '${key.fieldPath}' both need the value ${key.valueName}",
              info: entity.tokenInfo);
        }
        keys[key.valueName] = key;
      }
      final values = {for (final key in keys.values) _value(key.valueName): key.storedPath};
      sortPaths.addAll(values);
      _addSortEnum(name, entity.tokenInfo, values.keys);
    }
    for (final result in aggregateResultTypes) {
      final values = {
        for (final field in result.fields)
          if (!(_aggregateFnOf(field)?.collects ?? false)) _value(field.name.token.toScreamingSnakeCase()): field.name.token
      };
      if (values.isEmpty) continue;
      sortPaths.addAll(values);
      _addSortEnum(sortFieldEnumName(result), result.tokenInfo, values.keys);
    }
    final directions = {for (final entry in _sortDirections.entries) _value(entry.key): entry.value};
    sortOrders.addAll(directions);
    _addSortEnum(sortDirectionEnumName, entityTypes.first.tokenInfo, directions.keys);
  }

  GLAggregateFn? _aggregateFnOf(GLField field) {
    final name = field.getDirectiveByName(glAggregate)?.getArgValueAsString(glAggregateFnArg);
    return name == null ? null : GLAggregateFn.values.firstWhere((fn) => fn.directiveName == name);
  }

  Iterable<_SortKey> _sortKeys(
      GLTypeDefinition type, List<String> fieldPath, String storedPrefix, Set<GLTypeDefinition> visited) sync* {
    for (final field in storedFieldsOf(type)) {
      if (field.type.isList) continue;
      final names = [...fieldPath, field.name.token];
      final embedded = types[field.type.token];
      if (embedded != null) {
        if (!visited.contains(embedded)) {
          yield* _sortKeys(embedded, names, '$storedPrefix${nestedStoredPrefixOf(field)}', {...visited, embedded});
        }
      } else if (_isSortable(field)) {
        yield _SortKey(names.map((n) => n.toScreamingSnakeCase()).join('_'), names.join('.'), '$storedPrefix${storedNameOf(field)}');
      }
    }
  }

  bool _isSortable(GLField field) {
    final token = field.type.token;
    if (field.hasDirective(glId) || enums.containsKey(token)) return true;
    return scalarCodecs[token]?.db?.ordered ?? _sortableBuiltIns.contains(token);
  }

  GLEnumValue _value(String name) => GLEnumValue(value: TokenInfo.ofString(name), documentation: null, directives: []);

  void _addSortEnum(String name, TokenInfo origin, Iterable<GLEnumValue> values) {
    final declared = getTokenByKey(name);
    if (declared != null) {
      throw ParseException("'$name' is the name of a generated type", info: declared.tokenInfo);
    }
    final definition = GLEnumDefinition(token: origin.ofNewName(name), values: values, directives: [], extension: false);
    generatedStoreOnlyEnums.add(definition);
    enums[name] = definition;
  }
}
