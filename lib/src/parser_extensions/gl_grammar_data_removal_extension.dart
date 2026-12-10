import 'package:graphlink/src/serializers/code_generation_mode.dart';
import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/model/built_in_dirctive_definitions.dart';
import 'package:graphlink/src/model/gl_directive.dart';
import 'package:graphlink/src/model/gl_directives_mixin.dart';
import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_input_definition.dart';
import 'package:graphlink/src/model/gl_input_mapping.dart';
import 'package:graphlink/src/model/gl_queries.dart';
import 'package:graphlink/src/model/gl_token_with_fields.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_data_extension.dart';

extension GLGrammarDataRemovalExtension on GLParser {
  /// Takes the data layer out of client and server output: data types, the inputs and enums only they use, the `@glData`
  /// fields and the operations and fragments on them. Runs after validation, so a shared schema is checked whole.
  void removeDataDeclarations() {
    if (storeSerialization) return;
    final data = dataTypeNames;
    if (!_hasDataDeclarations(data)) return;
    _rejectServerWithoutQueries();
    final documentInputs = _documentInputsOfDataOperations();
    _removeDataOperations();
    final removedInputs = _dataOnlyInputs(data, documentInputs);
    final dataEnums = _enumsUsedBy([
      ...types.values.where((t) => data.contains(t.token)),
      ...interfaces.values.where((i) => data.contains(i.token)),
      ...removedInputs,
    ]);
    for (final interface in interfaces.values) {
      data.forEach(interface.removeImplementation);
    }
    types.removeWhere((name, _) => data.contains(name));
    interfaces.removeWhere((name, _) => data.contains(name));
    inputs.removeWhere((_, input) => removedInputs.contains(input));
    fragments.removeWhere((_, fragment) => data.contains(fragment.onTypeName.token));
    final appEnums = _enumsUsedBy([...types.values, ...interfaces.values, ...inputs.values]);
    enums.removeWhere((name, _) => dataEnums.contains(name) && !appEnums.contains(name));
    for (final source in <GLTokenWithFields>[...types.values, ...inputs.values]) {
      _dropMappingsTo(source, data);
    }
    _removeEmptyRoots();
  }

  void _rejectServerWithoutQueries() {
    if (mode != CodeGenerationMode.server) return;
    final root = types[schema.getByQueryType(GLQueryType.query)];
    if (root == null || root.fields.isEmpty || !root.fields.every((f) => f.hasDirective(glData))) return;
    throw ParseException(
        'Every field of ${root.token} is $glData, which leaves the server without a query: declare at least one '
        'field without $glData',
        info: root.tokenInfo);
  }

  bool _hasDataDeclarations(Set<String> data) =>
      data.any(types.containsKey) || inputs.values.any(_isFilterOrPatch);

  bool _isFilterOrPatch(GLInputDefinition input) => input.hasDirective(glFilter) || input.hasDirective(glPatch);

  void _removeDataOperations() {
    queries.removeWhere((_, query) {
      final root = types[schema.getByQueryType(query.type)];
      return query.elements.any((e) => root?.getFieldByName(e.token)?.hasDirective(glData) ?? false);
    });
    for (final queryType in GLQueryType.values) {
      final root = types[schema.getByQueryType(queryType)];
      if (root == null) continue;
      for (final field in root.fields.where((f) => f.hasDirective(glData)).toList()) {
        root.removeField(field.name.token);
      }
    }
  }

  /// The inputs, other than filters and patches, that data operations take, and the inputs nested in them or in any filter
  /// or patch, taken by an operation or not.
  Set<GLInputDefinition> _documentInputsOfDataOperations() {
    final found = <GLInputDefinition>{};
    final pending = <GLInputDefinition>[];
    final walked = <GLInputDefinition>{};
    void add(String name) {
      final input = inputs[name];
      if (input == null) return;
      final added = _isFilterOrPatch(input) ? walked.add(input) : found.add(input);
      if (added) pending.add(input);
    }

    for (final input in inputs.values.where(_isFilterOrPatch)) {
      add(input.token);
    }
    for (final queryType in GLQueryType.values) {
      final root = types[schema.getByQueryType(queryType)];
      for (final field in root?.fields.where((f) => f.hasDirective(glData)) ?? const <GLField>[]) {
        for (final argument in field.arguments) {
          add(argument.type.firstType.token);
        }
      }
    }
    while (pending.isNotEmpty) {
      pending.removeLast().fields.forEach((f) => add(f.type.firstType.token));
    }
    return found;
  }

  /// Filters and patches, and the document inputs only data operations take, that nothing left in the schema takes.
  Set<GLInputDefinition> _dataOnlyInputs(Set<String> data, Set<GLInputDefinition> documents) {
    bool mappedToData(GLInputDefinition input) => documents.contains(input);
    final used = <GLInputDefinition>{};
    final pending = <GLInputDefinition>[];
    void use(String name) {
      final input = inputs[name];
      if (input != null && !_isFilterOrPatch(input) && used.add(input)) pending.add(input);
    }

    for (final type in [...types.values, ...interfaces.values].where((t) => !data.contains(t.token))) {
      for (final field in type.fields) {
        for (final argument in field.arguments) {
          use(argument.type.firstType.token);
        }
      }
    }
    for (final input in inputs.values.where((i) => !mappedToData(i))) {
      use(input.token);
    }
    while (pending.isNotEmpty) {
      for (final field in pending.removeLast().fields) {
        use(field.type.firstType.token);
      }
    }
    return inputs.values.where((i) => _isFilterOrPatch(i) || (mappedToData(i) && !used.contains(i))).toSet();
  }

  Set<String> _enumsUsedBy(Iterable<GLTokenWithFields> declarations) => {
        for (final declaration in declarations)
          for (final field in declaration.fields) ...[
            if (enums.containsKey(field.type.firstType.token)) field.type.firstType.token,
            for (final argument in field.arguments)
              if (enums.containsKey(argument.type.firstType.token)) argument.type.firstType.token,
          ]
      };

  /// An API declaration mapped to a data type has nothing left to map to.
  void _dropMappingsTo(GLTokenWithFields source, Set<String> data) {
    final declaration = source as GLDirectivesMixin;
    if (!source.mapsTo.any((m) => data.contains(m.targetName))) return;
    final kept = _without(declaration, glMapsTo, glMapsToType, data);
    for (final field in source.fields) {
      if (kept) {
        _without(field, glMapField, glMapFieldTarget, data);
      } else {
        field.removeDirectiveByName(glMapField);
      }
    }
  }

  /// Removes the repeatable [directive]s whose [argument] names a data type; true when some are left.
  bool _without(GLDirectivesMixin element, String directive, String argument, Set<String> data) {
    final List<GLDirectiveValue> kept = [
      for (final value in element.getDirectivesByName(directive))
        if (!data.contains(value.getArgValueAsString(argument))) value
    ];
    element.removeDirectiveByName(directive);
    kept.forEach(element.addDirective);
    return kept.isNotEmpty;
  }

  void _removeEmptyRoots() {
    for (final queryType in GLQueryType.values) {
      final name = schema.getByQueryType(queryType);
      if (types[name]?.fields.isEmpty ?? false) types.remove(name);
    }
  }
}
