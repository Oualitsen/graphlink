import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_input_definition.dart';
import 'package:graphlink/src/model/gl_token_with_fields.dart';
import 'package:graphlink/src/model/gl_type.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_patch_extension.dart';

class GLBuilderNames {
  final String factory;
  final String className;
  final String toBuilder;

  const GLBuilderNames({required this.factory, required this.className, required this.toBuilder});
}

extension GLGrammarBuilderExtension on GLParser {
  GLBuilderNames builderNamesOf(GLTokenWithFields owner) {
    final members = {for (final field in owner.fields) field.codeName};
    final typeNames = {
      ...scalars.keys,
      for (final type in types.values) type.codeName,
      for (final input in inputs.values) input.codeName,
      for (final enumeration in enums.values) enumeration.codeName,
      for (final interface in interfaces.values) interface.codeName,
      for (final union in unions.values) union.codeName,
    };
    return GLBuilderNames(
      factory: _freeName('builder', members),
      className: _freeName('Builder', typeNames),
      toBuilder: _freeName('toBuilder', members),
    );
  }

  /// The list fields of a data layer input that its builder also accepts as varargs: a list of a plain element type.
  List<GLField> builderVarargFieldsOf(GLInputDefinition input) {
    if (dataInputKindOf(input) == null) return const [];
    return [
      for (final field in input.fields)
        if (_hasPlainElements(field.type)) field,
    ];
  }

  bool _hasPlainElements(GLType type) {
    if (type is! GLListType) return false;
    final element = type.type;
    return element is! GLListType && element is! GLMapType;
  }

  String _freeName(String base, Set<String> taken) {
    if (!taken.contains(base)) return base;
    var index = 1;
    while (taken.contains('$base$index')) {
      index++;
    }
    return '$base$index';
  }
}
