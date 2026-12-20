import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_input_definition.dart';
import 'package:graphlink/src/model/gl_interface_definition.dart';
import 'package:graphlink/src/model/gl_token_with_fields.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_storage_extension.dart';
import 'package:graphlink/src/serializers/code_generation_mode.dart';

extension GLGrammarNullPresenceExtension on GLParser {
  /// The nullable fields of [def] whose generated class tells an omitted value from an explicit null.
  List<GLField> nullTrackedFields(GLTokenWithFields def) {
    if (mode == CodeGenerationMode.server || def is GLInterfaceDefinition || (def is GLInputDefinition && def.isOneOf)) return const [];
    return [
      for (final field in def.getSerializableFields(mode))
        if (field.type.nullable) field,
    ];
  }

  List<String> columnKeysOf(GLField field) {
    final prefix = columnsPrefixOf(field);
    if (prefix == null) return const [];
    return [for (final key in storedKeysOf(types[field.type.token]!).keys) '$prefix$key'];
  }
}
