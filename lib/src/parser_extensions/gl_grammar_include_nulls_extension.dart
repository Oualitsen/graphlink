import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/model/built_in_dirctive_definitions.dart';
import 'package:graphlink/src/model/gl_argument.dart';
import 'package:graphlink/src/model/gl_directive.dart';
import 'package:graphlink/src/model/gl_directives_mixin.dart';
import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_queries.dart';
import 'package:graphlink/src/model/gl_type.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/model/token_info.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_upload_extension.dart';
import 'package:graphlink/src/serializers/gl_graphql_serializer.dart';

extension GLIncludeNulls on GLDirectivesMixin {
  /// True when the null of this field or operation variable is written to JSON; false when it is left out.
  /// Meaningful once the schema is validated, and always false for a required one, which is never null.
  bool get includesNulls => hasDirective(glIncludeNulls);

  /// [includesNulls] for the stored document (`toStore`).
  bool get includesStoredNulls => hasDirective(glStoreIncludeNulls);

  /// The `if` of the directive written here, null without one.
  bool? get declaredIncludeNulls {
    final directive = getDirectiveByName(glIncludeNulls);
    if (directive == null) {
      return null;
    }
    return directive.getArgumentByName(glIncludeNullsIf) == null ? true : directive.getArgValue(glIncludeNullsIf) as bool?;
  }

  void inheritIncludeNulls(GLDirectivesMixin source) {
    final directive = source.getDirectiveByName(glIncludeNulls);
    if (directive != null) {
      addDirectiveIfAbsent(directive);
    }
  }
}

extension GLFieldIncludeNulls on GLField {
  /// True when `toStore` ([storing]) or `toJson` leaves this field out while it is null.
  bool leavesNullOut({required bool storing}) => type.nullable && !(storing ? includesStoredNulls : includesNulls);

  /// True when the schema default applies only to a field the caller left out: a null it gives is kept and written.
  bool get keepsNullOverDefault => initialValue != null && includesNulls;
}

extension GLArgumentIncludeNulls on GLArgumentDefinition {
  /// True when a null passed for this argument means its default value; false when the null itself is sent.
  bool get defaultReplacesNull => defaultValue != null && !includesNulls;
}

extension GLGrammarIncludeNullsExtension on GLParser {
  /// True when an operation leaves [argument] out of its variables while it is null. An upload keeps its null
  /// placeholder: the multipart `map` points at it.
  bool leavesNullVariableOut(GLArgumentDefinition argument) =>
      argument.type.nullable && !argument.includesNulls && !uploadScalarNames.contains(argument.type.firstType.token);

  /// The names of the variables [query] may leave out of its variables map, grouped field arguments included.
  Set<String> omittableVariablesOf(GLQueryDefinition query) {
    final names = <String>{};
    for (final argument in query.arguments) {
      final grouped = argument.hoistArgsInput;
      if (grouped == null) {
        if (leavesNullVariableOut(argument)) {
          names.add(argument.bareName);
        }
        continue;
      }
      for (final field in grouped.fields) {
        if (argument.type.nullable || field.leavesNullOut(storing: false)) {
          names.add(field.name.token);
        }
      }
    }
    return names;
  }

  /// Validates the written directives and copies the one of an input or type onto its fields, so that the fields
  /// derived from them later (projections, REST copies) carry it.
  void spreadIncludeNullsDirectives() {
    for (final input in inputs.values) {
      _spreadIncludeNulls(input.token, input, input.fields, oneOfInput: input.isOneOf);
    }
    for (final type in [...types.values, ...interfaces.values, ...errorTypeDefinitions]) {
      _spreadIncludeNulls(type.token, type, type.fields);
    }
    for (final query in queries.values) {
      for (final argument in query.arguments) {
        _checkArgumentDirective('${query.token}(${argument.token}:)', argument);
      }
    }
  }

  void _spreadIncludeNulls(String name, GLDirectivesMixin owner, Iterable<GLField> fields, {bool oneOfInput = false}) {
    final declared = owner.getDirectiveByName(glIncludeNulls);
    if (declared != null) {
      _checkIncludeNullsIf(declared);
      if (oneOfInput) {
        throw _oneOfError(name, declared.tokenInfo);
      }
    }
    for (final field in fields) {
      _checkFieldDirective(name, field, oneOfInput);
      if (declared != null) {
        field.addDirectiveIfAbsent(declared);
      }
    }
  }

  void _checkFieldDirective(String owner, GLField field, bool oneOfInput) {
    final name = '$owner.${field.name.token}';
    final directive = field.getDirectiveByName(glIncludeNulls);
    if (directive != null) {
      _checkIncludeNullsIf(directive);
      if (oneOfInput) {
        throw _oneOfError(name, directive.tokenInfo);
      }
      if (!field.type.nullable) {
        throw _requiredError(name, field.type, directive.tokenInfo);
      }
    }
    for (final argument in field.arguments) {
      _checkArgumentDirective('$name(${argument.bareName}:)', argument);
    }
  }

  void _checkArgumentDirective(String name, GLArgumentDefinition argument) {
    final directive = argument.getDirectiveByName(glIncludeNulls);
    if (directive == null) {
      return;
    }
    _checkIncludeNullsIf(directive);
    if (!argument.type.nullable) {
      throw _requiredError(name, argument.type, directive.tokenInfo);
    }
  }

  void _checkIncludeNullsIf(GLDirectiveValue directive) {
    final value = directive.getArgumentByName(glIncludeNullsIf);
    if (value != null && value.value is! bool) {
      throw ParseException("Argument '$glIncludeNullsIf' of $glIncludeNulls must be true or false", info: value.tokenInfo);
    }
  }

  ParseException _requiredError(String name, GLType type, TokenInfo info) => ParseException(
      "$glIncludeNulls on $name? It is '${GLGraphqlSerializer(this).serializeType(type)}': it can never be null, "
      "that is the whole point of the '!'. Human or AI, whoever wrote this owes the schema an apology. "
      "Remove the directive, or remove the '!' if you meant it.",
      info: info);

  ParseException _oneOfError(String name, TokenInfo info) =>
      ParseException('$glIncludeNulls cannot be used on $name: a @oneOf input always leaves nulls out', info: info);

  /// Refuses one variable filling two schema arguments that disagree on writing its null.
  void checkSameIncludeNulls(String variable, GLArgumentDefinition first, GLArgumentDefinition second) {
    if ((first.declaredIncludeNulls ?? includeNulls) == (second.declaredIncludeNulls ?? includeNulls)) {
      return;
    }
    throw ParseException(
        'Variable $variable fills arguments that disagree on $glIncludeNulls: give them the same $glIncludeNulls, '
        'or use a differently named variable',
        info: second.tokenInfo);
  }

  /// Leaves [glIncludeNulls] on exactly the nullable fields and operation variables whose null is written to JSON,
  /// and [glStoreIncludeNulls] on the fields whose null is stored.
  void resolveIncludeNulls() {
    final resolved = Set<GLDirectivesMixin>.identity();
    void resolve(GLDirectivesMixin element, GLType type, {bool neverWritten = false}) {
      if (!resolved.add(element)) {
        return;
      }
      final declared = element.declaredIncludeNulls;
      final canBeWritten = !neverWritten && type.nullable;
      element.removeDirectiveByName(glIncludeNulls);
      if (canBeWritten && (declared ?? includeNulls)) {
        element.addDirective(GLDirectiveValue.createDirectiveValue(directiveName: glIncludeNulls, generated: true));
      }
      if (canBeWritten && (declared ?? storeIncludeNulls)) {
        element.addDirective(GLDirectiveValue.createDirectiveValue(directiveName: glStoreIncludeNulls, generated: true));
      }
    }

    for (final input in inputs.values) {
      for (final field in input.fields) {
        resolve(field, field.type, neverWritten: input.isOneOf);
      }
    }
    final declared = [
      ...types.values,
      ...interfaces.values,
      ...projectedTypes.values,
      ...projectedInterfaces.values,
      ...errorTypeDefinitions,
    ];
    for (final type in declared) {
      for (final field in type.fields) {
        resolve(field, field.type);
      }
    }
    for (final GLQueryDefinition query in queries.values) {
      for (final argument in query.arguments.where((a) => a.hoistArgsInput == null)) {
        resolve(argument, argument.type);
      }
    }
  }
}
