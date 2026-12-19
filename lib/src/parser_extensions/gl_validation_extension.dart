import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/model/gl_query_element.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/model/built_in_dirctive_definitions.dart';
import 'package:graphlink/src/model/gl_directive.dart';
import 'package:graphlink/src/model/gl_enum_definition.dart';
import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_fragment.dart';
import 'package:graphlink/src/model/gl_input_definition.dart';
import 'package:graphlink/src/model/gl_interface_definition.dart';
import 'package:graphlink/src/model/gl_queries.dart';
import 'package:graphlink/src/model/gl_repository.dart';
import 'package:graphlink/src/model/gl_scalar_definition.dart';
import 'package:graphlink/src/model/gl_schema.dart';
import 'package:graphlink/src/model/gl_token.dart';
import 'package:graphlink/src/model/gl_type.dart';
import 'package:graphlink/src/model/gl_type_definition.dart';
import 'package:graphlink/src/model/gl_union.dart';
import 'package:graphlink/src/model/token_info.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_member_conflict_extension.dart';

extension GLValidationExtension on GLParser {
  void validateInputReferences() {
    inputs.values.forEach(_validateInputRef);
    _validateSkippedInputDirectives();
    _validateSkippedInputNotReferenced();
  }

  void _validateInputRef(GLInputDefinition def) {
    for (var field in def.fields) {
      var typeToken = field.type.token;
      final geoGeometry = def.hasDirective(glFilter) && (types[typeToken]?.hasDirective(glGeo) ?? false);
      if (!scalars.containsKey(typeToken) &&
          !inputs.containsKey(typeToken) &&
          !enums.containsKey(typeToken) &&
          !geoGeometry) {
        throw ParseException("$typeToken is not a scalar, input or enum",
            info: field.name);
      }
      for (var directive in [glSkipOnClient, glSkipOnServer]) {
        if (field.getDirectiveByName(directive) != null) {
          throw ParseException(
              "$directive cannot be applied to an input field. Apply it to the input type itself instead.",
              info: field.name);
        }
      }
    }
  }

  void _validateSkippedInputDirectives() {
    for (final input in inputs.values) {
      final skipOnServer = input.getDirectiveByName(glSkipOnServer);
      if (skipOnServer != null &&
          skipOnServer.getArgValueAsString(glMapTo) != null) {
        throw ParseException(
            "$glSkipOnServer on input '${input.declaredName}' cannot have a '$glMapTo' argument: the input is not generated on the server",
            info: skipOnServer.tokenInfo);
      }
    }
  }

  void _validateSkippedInputNotReferenced() {
    final skippedOnServer = inputs.values
        .where((i) => i.getDirectiveByName(glSkipOnServer) != null)
        .map((i) => i.declaredName)
        .toSet();

    if (skippedOnServer.isEmpty) return;

    // Check other input fields
    for (final input in inputs.values) {
      if (skippedOnServer.contains(input.declaredName)) continue;
      for (final field in input.fields) {
        final typeName = field.type.token;
        if (skippedOnServer.contains(typeName)) {
          throw ParseException(
              "Input '${input.declaredName}' references '$typeName' which is marked $glSkipOnServer",
              info: field.name);
        }
      }
    }

    // Check type/interface field arguments
    for (final typeDef in [...types.values, ...interfaces.values]) {
      for (final field in typeDef.fields) {
        for (final arg in field.arguments) {
          final typeName = arg.type.token;
          if (skippedOnServer.contains(typeName)) {
            throw ParseException(
                "Argument '${arg.token}' of '${typeDef.token}.${field.name.token}' references '$typeName' which is marked $glSkipOnServer",
                info: arg.tokenInfo);
          }
        }
      }
    }
  }

  void validateSkipOnServerMapTo() {
    for (final typeDef in [...types.values, ...interfaces.values]) {
      final skipOnServer = typeDef.getDirectiveByName(glSkipOnServer);
      if (skipOnServer == null) continue;
      final mapTo = skipOnServer.getArgValueAsString(glMapTo);
      if (mapTo == null) continue;
      final target = types[mapTo] ?? interfaces[mapTo];
      if (target == null) {
        throw ParseException(
            "Cannot use '$glMapTo: \"$mapTo\"' on '${typeDef.token}': '$mapTo' is not a known type or interface",
            info: skipOnServer.tokenInfo);
      }
      if (target.getDirectiveByName(glSkipOnServer) != null) {
        throw ParseException(
            "Cannot use '$glMapTo: \"$mapTo\"' on '${typeDef.token}': '$mapTo' is also marked $glSkipOnServer",
            info: skipOnServer.tokenInfo);
      }
    }
  }

  void validateTypeFieldSkipOnServerDirectives() {
    for (final typeDef in [...types.values, ...interfaces.values]) {
      for (final field in typeDef.fields) {
        final skipOnServer = field.getDirectiveByName(glSkipOnServer);
        if (skipOnServer == null) continue;

        if (skipOnServer.getArgValueAsString(glMapTo) != null) {
          throw ParseException(
              "$glSkipOnServer on field '${typeDef.token}.${field.name.token}' cannot have a '$glMapTo' argument",
              info: field.name);
        }

        final fieldType = types[field.type.token] ?? interfaces[field.type.token];
        if (fieldType != null) {
          final typeSkipOnServer = fieldType.getDirectiveByName(glSkipOnServer);
          if (typeSkipOnServer != null &&
              typeSkipOnServer.getArgValueAsString(glMapTo) == null) {
            throw ParseException(
                "Field '${typeDef.token}.${field.name.token}' has $glSkipOnServer and its type '${field.type.token}' also has $glSkipOnServer — '$glMapTo' is required on '${field.type.token}'",
                info: field.name);
          }
        }
      }
    }
  }

  void validateTypeReferences() {
    [...types.values, ...interfaces.values].forEach(_validateTypeRef);
  }

  void _validateTypeRef(GLTypeDefinition def) {
    for (var field in def.fields) {
      var typeToken = field.type.token;
      if (!scalars.containsKey(typeToken) &&
          !types.containsKey(typeToken) &&
          !interfaces.containsKey(typeToken) &&
          !unions.containsKey(typeToken) &&
          !enums.containsKey(typeToken)) {
        throw ParseException(
            "$typeToken is not a scalar, enum, type, interface or union",
            info: field.name);
      }
      for (var arg in field.arguments) {
        var argToken = arg.type.token;
        if (!scalars.containsKey(argToken) &&
            !inputs.containsKey(argToken) &&
            !enums.containsKey(argToken)) {
          throw ParseException("$argToken is not a scalar, enum, or input",
              info: field.name);
        }
      }
    }
  }

  void validateProjections() {
    validateFragmentProjections();
    validateQueryDefinitionProjections();
  }

  void validateFragmentProjections() {
    fragments.forEach((key, fragment) {
      if (fragment.block.validated) return;
      fragment.block.projections.forEach((key, projection) {
        validateProjection(projection, fragment.onTypeName, fragment.token,
            checkMemberFields:
                fragment is GLFragmentDefinition && !fragment.token.startsWith(allFields));
      });
    });
  }

  void validateProjection(GLProjection projection, TokenInfo onTypeNameToken,
      String? fragmentName, {bool checkMemberFields = true}) {
    final typeName = onTypeNameToken.token;
    var type = getType(onTypeNameToken);
    if (projection is GLInlineFragmentsProjection) {
      //handl for interface
      projection.inlineFragments
          .map((e) => e.onTypeName)
          .map((e) => getType(e))
          .forEach((type) {
        if (!typesOverlap(type.token, typeName)) {
          throw ParseException(
              "Type '${type.tokenInfo}' does not implement '${typeName}'",
              info: onTypeNameToken);
        }
      });

      for (var inlineFrag in projection.inlineFragments) {
        inlineFrag.block.projections.forEach((key, proj) {
          validateProjection(proj, inlineFrag.onTypeName, null,
              checkMemberFields: checkMemberFields);
        });
      }
      if (checkMemberFields) _rejectConflictingMemberFields(projection);
      return;
    }
    if (projection.isFragmentReference) {
      GLFragmentDefinitionBase fragment =
          getFragment(projection.token, projection.tokenInfo, typeName);
      if (!typesOverlap(fragment.onTypeName.token, type.token)) {
        throw ParseException(
            "Fragment ${fragment.tokenInfo} cannot be applied to type ${type.tokenInfo}",
            info: fragment.tokenInfo);
      }
      if (projection.token == allFields) {
        _rejectAllFieldsOnConflictingType(typeName, projection);
        projection.fragmentName = '${allFields}_$typeName';
      }
    } else {
      var requiresProjection = fieldRequiresProjection(
          projection.tokenInfo, onTypeNameToken, projection.tokenInfo);

      if (requiresProjection && projection.block == null) {
        throw ParseException(
            "Field '${projection.tokenInfo}' of type '$typeName' must have a selection of subfield ${fragmentName == null ? "" : "Fragment: '$fragmentName'"}",
            info: projection.tokenInfo);
      }
      if (!requiresProjection && projection.block != null) {
        throw ParseException(
            "Field '${projection.tokenInfo}' of type '$typeName' should not have a selection of subfields ${fragmentName == null ? "" : "Fragment: '$fragmentName'"}",
            info: projection.tokenInfo);
      }
    }
    if (projection.block != null && !projection.block!.validated) {
      projection.block!.validated = true;
      var myType = getTypeFromFieldName(
          projection.actualName, typeName, projection.tokenInfo);
      for (var p in projection.block!.projections.values) {
        validateProjection(p, myType.tokenInfo, null,
            checkMemberFields: checkMemberFields);
      }
    }
  }

  void _rejectAllFieldsOnConflictingType(String typeName, GLProjection projection) {
    final conflict = typesReachingMemberConflicts[typeName];
    if (conflict == null) return;
    throw ParseException(
        "$allFields on '$typeName' reaches '${conflict.abstractType}', where ${conflict.description}, "
        "so the generated selection is rejected by GraphQL servers. Select the fields explicitly and give "
        "one of them an alias (for example '... on ${conflict.secondMember} { other: ${conflict.field} }'), "
        "or give the fields the same type in the schema",
        info: projection.tokenInfo);
  }

  void _rejectConflictingMemberFields(GLInlineFragmentsProjection projection) {
    final seen = <String, _SeenField>{};
    for (final inline in projection.inlineFragments) {
      final typeName = inline.onTypeName.token;
      for (final field in inline.block.projections.values) {
        if (field.isFragmentReference ||
            field is GLInlineFragmentsProjection ||
            field.tokenInfo.token == GLParser.typename) {
          continue;
        }
        final type = getFieldType(field.tokenInfo, typeName);
        final shape = responseShape(type);
        final previous = seen[field.actualName];
        if (previous != null && previous.typeName != typeName && previous.shape != shape) {
          throw ParseException(
              "Field '${field.actualName}' is '${serializer.serializeType(previous.type)}' on '${previous.typeName}' "
              "but '${serializer.serializeType(type)}' on '$typeName'. Select one of them under an alias, for example "
              "'other: ${field.tokenInfo}'",
              info: field.tokenInfo);
        }
        seen.putIfAbsent(field.actualName, () => _SeenField(typeName, shape, type));
      }
    }
  }

  void checkIfDefined(TokenInfo typeNameToken) {
    var typeName = typeNameToken.token;
    if (types.containsKey(typeName) ||
        interfaces.containsKey(typeName) ||
        enums.containsKey(typeName) ||
        scalars.containsKey(typeName)) {
      return;
    }
    throw ParseException("Type $typeName is not defined", info: typeNameToken);
  }

  bool fieldRequiresProjection(
      TokenInfo fieldNameToken, TokenInfo onTypeName, TokenInfo info) {
    checkIfDefined(onTypeName);
    GLType type = getFieldType(fieldNameToken, onTypeName.token);
    return typeRequiresProjection(type);
  }

  bool typeRequiresProjection(GLType type) {
    final name = type.inlineType.token;
    return types.containsKey(name) ||
        interfaces.containsKey(name) ||
        unions.containsKey(name);
  }

  bool inputTypeRequiresProjection(GLType type) {
    return inputs[type.token] != null;
  }

  void checkFragmentRefs() {
    fragments.forEach((key, typedFragment) {
      var refs = typedFragment.block.getFragmentReferences();
      for (var ref in refs) {
        getFragment(
            ref.fragmentName!, ref.tokenInfo, typedFragment.onTypeName.token);
      }
    });
  }

  void checkFragmentDefinition(GLFragmentDefinitionBase fragment) {
    if (fragments.containsKey(fragment.token)) {
      throw ParseException(
          "Fragment ${fragment.tokenInfo} has already been declared",
          info: fragment.tokenInfo);
    }
  }

  void checkQueryDefinition(TokenInfo tokenInfo, GLQueryType type) {
    if (queries.containsKey(GLOperationKey(tokenInfo.token, type))) {
      throw ParseException(
          "${type.name} ${tokenInfo.token} has already been declared",
          info: tokenInfo);
    }
  }

  void checkInputDefinition(GLInputDefinition input) {
    if (checkExtensionToken(input, input.declaredName, inputs)) {
      throw ParseException("Input ${input.tokenInfo} has already been declared",
          info: input.tokenInfo);
    }
  }

  void checkUnitionDefinition(GLUnionDefinition union) {
    if (checkExtensionToken(union, union.token, unions)) {
      throw ParseException("Union ${union.tokenInfo} has already been declared",
          info: union.tokenInfo);
    }
  }

  void validateQueryDefinitionProjections() {
    getAllElements().forEach((element) {
      var inlineType = element.returnType.inlineType;
      var requiresProjection = typeRequiresProjection(inlineType);
      //check if projection should be applied
      if (requiresProjection && element.block == null) {
        throw ParseException("A projection is need on ${inlineType.tokenInfo}",
            info: inlineType.tokenInfo);
      } else if (!requiresProjection && element.block != null) {
        throw ParseException(
            "A projection is not need on ${inlineType.tokenInfo}",
            info: inlineType.tokenInfo);
      }

      if (element.block != null) {
        //validate projections with return type
        validateQueryProjection(element);
      }
    });
  }

  void validateQueryProjection(GLQueryElement element) {
    var type = element.returnType;
    GLFragmentBlockDefinition? block = element.block;
    if (block == null) {
      return;
    }
    block.projections.forEach((key, projection) {
      var inlineType = type.inlineType;
      validateProjection(projection, inlineType.tokenInfo, null);
    });
  }

  void checkRepository(GLInterfaceDefinition interface) {
    var repo = interface.getDirectiveByName(glRepository)!;
    var typeName = repo.getArgValueAsString(glType);
    if (typeName == null) {
      throw ParseException("$glType is required on $glRepository directive",
          info: repo.tokenInfo);
    }

    var idType = repo.getArgValueAsString(glIdType);
    if (idType == null) {
      throw ParseException("$glIdType is required on $glRepository directive",
          info: repo.tokenInfo);
    }

    var type = types[typeName];
    if (type == null) {
      throw ParseException(
          "Type '$typeName' referenced by directive '$glRepository' is not defined or skipped",
          info: repo.tokenInfo);
    }
  }

  void checkEnumDefinition(GLEnumDefinition enumDefinition) {
    if (checkExtensionToken(enumDefinition, enumDefinition.token, enums)) {
      throw ParseException(
          "Enum ${enumDefinition.tokenInfo} has already been declared",
          info: enumDefinition.tokenInfo);
    }
  }

  bool checkExtensionToken(
      GLExtensibleToken token, String key, Map<String, GLExtensibleToken> map) {
    if (token.extension || !extensibleTokens.containsKey(key)) {
      return false;
    }
    // token is not an extension
    return extensibleTokens[key]!.parsedOriginal;
  }

  void checkSacalarDefinition(GLScalarDefinition scalar) {
    if (checkExtensionToken(scalar, scalar.token, scalars)) {
      throw ParseException("Scalar ${scalar.token} has already been declared",
          info: scalar.tokenInfo);
    }
  }

  void checkDirectiveDefinition(TokenInfo name) {
    if (directiveDefinitions.containsKey(name.token)) {
      throw ParseException("Directive $name has already been declared",
          info: name);
    }
  }

  void validateNonEmptyFieldLists() {
    for (final type in types.values) {
      if (type.fields.isEmpty) {
        throw ParseException(
            "Type '${type.token}' must have at least one field (declare a body or add an extend block)",
            info: type.tokenInfo);
      }
    }
    for (final interface in interfaces.values) {
      if (interface.fields.isEmpty && !interface.fromUnion) {
        throw ParseException(
            "Interface '${interface.token}' must have at least one field (declare a body or add an extend block)",
            info: interface.tokenInfo);
      }
    }
    for (final input in inputs.values) {
      if (input.fields.isEmpty) {
        throw ParseException(
            "Input '${input.token}' must have at least one field (declare a body or add an extend block)",
            info: input.tokenInfo);
      }
    }
  }

  void checkInterfaceDefinition(GLInterfaceDefinition interface) {
    if (checkExtensionToken(interface, interface.token, interfaces)) {
      throw ParseException(
          "Interface ${interface.tokenInfo} has already been declared",
          info: interface.tokenInfo);
    }
  }

  void checkTypeDefinition(GLTypeDefinition type) {
    var queryTypes =
        GLQueryType.values.map((e) => schema.getByQueryType(e)).toList();
    if (queryTypes.contains(type.token)) {
      return;
    }
    if (checkExtensionToken(type, type.token, types)) {
      throw ParseException("Type ${type.tokenInfo} has already been declared",
          info: type.tokenInfo);
    }
  }

  bool isNonProjectableType(String token) {
    return isEnum(token) || isScalar(token);
  }

  bool isProjectableType(String token) {
    return !isNonProjectableType(token);
  }

  bool isEnum(String token) {
    return enums.containsKey(token);
  }

  /// Maps a GraphQL enum value (the wire name, e.g. from a default literal) to
  /// the keyword-safe constant identifier emitted in generated code. Falls back
  /// to the wire name when the enum/value is unknown.
  String enumConstantName(String enumToken, String wireValue) {
    final def = enums[enumToken];
    if (def == null) return wireValue;
    for (final v in def.values) {
      if (v.value.token == wireValue) return v.codeName;
    }
    return wireValue;
  }

  bool isInput(String token) {
    return inputs.containsKey(token);
  }

  bool isScalar(String token) {
    return scalars.containsKey(token);
  }

  bool isInterface(String token) {
    return getTokenByKey(token) is GLInterfaceDefinition;
  }

  void addDirectiveValue(GLDirectiveValue value) {
    directiveValues.add(value);
  }

  void addScalarDefinition(GLScalarDefinition scalar) {
    checkSacalarDefinition(scalar);
    _addOrMerge(scalar, scalar.token, scalars);
  }

  void _addOrMerge(
      GLExtensibleToken token, String key, Map<String, GLExtensibleToken> map) {
    /// if not found in map, then add it!
    /// if the currently found in map is an extension and key is not an extension then add it,
    /// the goal here is to keep in map only non extension token when possible.

    if (!map.containsKey(key) || (!token.extension && !map[key]!.extension)) {
      map[key] = token;
    }
    _addExtensibleToken(token);
  }

  void _addExtensibleToken(GLExtensibleToken token) {
    var list = extensibleTokens[token.token];
    if (list == null) {
      list = GLExtensibleTokenList();
      extensibleTokens[token.token] = list;
    }
    list.addToken(token);
  }

  void addDirectiveDefinition(GLDirectiveDefinition directive) {
    checkDirectiveDefinition(directive.name);
    directiveDefinitions[directive.name.token] = directive;
  }

  void addFragmentDefinition(GLFragmentDefinitionBase fragment) {
    checkFragmentDefinition(fragment);
    fragments[fragment.token] = fragment;
  }

  void addUnionDefinition(GLUnionDefinition union) {
    checkUnitionDefinition(union);
    _addOrMerge(union, union.token, unions);
  }

  void addInputDefinition(GLInputDefinition input) {
    checkInputDefinition(input);
    _addOrMerge(input, input.declaredName, inputs);
  }

  void addTypeDefinition(GLTypeDefinition type) {
    checkTypeDefinition(type);
    _addOrMerge(type, type.token, types);
  }

  void addInterfaceDefinition(GLInterfaceDefinition interface) {
    checkInterfaceDefinition(interface);
    _addOrMerge(interface, interface.token, interfaces);
  }

  void addEnumDefinition(GLEnumDefinition enumDefinition) {
    checkEnumDefinition(enumDefinition);
    _addOrMerge(enumDefinition, enumDefinition.token, enums);
  }

  void addQueryDefinition(GLQueryDefinition definition) {
    checkQueryDefinition(definition.tokenInfo, definition.type);
    queries[GLOperationKey.of(definition)] = definition;
  }

  void handleRepositories([bool check = true]) {
    interfaces.forEach((k, v) {
      var repo = v.getDirectiveByName(glRepository);
      if (repo != null) {
        if (check) {
          checkRepository(v);
        }
        repositories[k] = GLRepository.of(v);
      }
    });
    interfaces.removeWhere((k, _) => repositories.containsKey(k));
  }

  List<GLField> getUnionFields(GLUnionDefinition def) {
    final members = def.typeNames.map((e) => getType(e)).toList();
    if (members.isEmpty) {
      return [];
    }
    // A field is only promoted onto the union supertype when EVERY member
    // declares a field with the same name, identical type, and identical
    // argument signature. Matching by name alone would lift fields whose types
    // diverge across members (e.g. `value: Boolean` vs `value: Int`), producing
    // a getter contract that the members cannot satisfy — uncompilable output.
    final result = <GLField>[];
    for (final candidate in members.first.getFields()) {
      final sharedByAll = members.skip(1).every((member) =>
          member.getFields().any((f) => _unionFieldsMatch(candidate, f)));
      if (sharedByAll) {
        result.add(candidate);
      }
    }
    return result;
  }

  /// Two fields are mergeable onto a union supertype only if name, type, and
  /// argument signature all match. Type comparison is done both ways because
  /// `GLType == GLListType` is asymmetric (a scalar can spuriously equal a list
  /// in one direction).
  bool _unionFieldsMatch(GLField a, GLField b) {
    if (a.name.token != b.name.token) return false;
    if (!(a.type == b.type && b.type == a.type)) return false;
    if (a.arguments.length != b.arguments.length) return false;
    for (final argA in a.arguments) {
      final argB = b.getArgumentByName(argA.token);
      if (argB == null) return false;
      if (!(argA.type == argB.type && argB.type == argA.type)) return false;
    }
    return true;
  }

  void defineSchema(GLSchema schema) {
    if (schemaInitialized && !schema.extension) {
      throw ParseException("A schema has already been defined",
          info: schema.tokenInfo);
    }
    schemaInitialized = true;
    if (schema.extension) {
      this.schema.merge(schema);
    } else {
      this.schema = schema;
    }
  }

  GLTypeDefinition? getTypeByName(String name) {
    return types[name] ?? interfaces[name];
  }

  GLTypeDefinition getType(TokenInfo info) {
    var name = info.token;
    final type = getTypeByName(name);
    if (type == null) {
      throw ParseException("No type or interface '$name' defined", info: info);
    }
    return type;
  }

  GLFragmentDefinitionBase? getFragmentByName(String name, [String? typeName]) {
    String fragmentName;
    if (name == allFields && typeName != null) {
      fragmentName = '${allFields}_$typeName';
    } else {
      fragmentName = name;
    }
    return fragments[fragmentName];
  }

  GLFragmentDefinitionBase getFragment(String name, TokenInfo info,
      [String? typeName]) {
    var frag = getFragmentByName(name, typeName);
    if (frag == null) {
      throw ParseException("Fragment '$name' is not defined", info: info);
    }
    return frag;
  }

  GLInterfaceDefinition getInterface(String name, TokenInfo info) {
    final type = interfaces[name];
    if (type == null) {
      throw ParseException("Interface $name is not found", info: info);
    }
    return type;
  }

  void checkInterfaceInheritance() {
    var myTypes = <String, Set<GLTypeDefinition>>{};
    types.values.where((type) => type.interfaceNames.isNotEmpty).forEach((t) {
      for (var ifname in t.interfaceNames) {
        var myType = myTypes[ifname.token] ?? <GLTypeDefinition>{};
        myType.add(t);
        myTypes[ifname.token] = myType;
      }
    });
    for (var interface in interfaces.values) {
      var typeSet = myTypes[interface.token];
      if (typeSet != null) {
        for (var type in typeSet) {
          for (var f in interface.fields) {
            var typeField = type.getFieldByName(f.name.token);
            if (typeField == null) {
              throw ParseException(
                  "Type ${type.tokenInfo} implements ${interface.tokenInfo} but does not declare field ${f.name}",
                  info: type.tokenInfo);
            }
          }
        }
      }
    }
  }

  void checkGLCaptureErrorsDirectives() {
    final queryType = schema.getByQueryType(GLQueryType.query);
    final mutationType = schema.getByQueryType(GLQueryType.mutation);
    final subscriptionType = schema.getByQueryType(GLQueryType.subscription);

    final subscriptionFields = types[subscriptionType]?.fields ?? [];
    for (final field in subscriptionFields) {
      if (field.getDirectiveByName(glCaptureErrors) != null) {
        throw ParseException(
            "$glCaptureErrors cannot be applied to subscription field '${field.name.token}'",
            info: field.name);
      }
    }

    for (final queryTypeName in [queryType, mutationType]) {
      final fields = types[queryTypeName]?.fields ?? [];
      for (final field in fields) {
        final directive = field.getDirectiveByName(glCaptureErrors);
        if (directive == null) continue;
        if (field.type.isList) {
          throw ParseException(
              "$glCaptureErrors cannot be applied to field '${field.name.token}' because its return type is a list",
              info: field.name);
        }
      }
    }
  }

  void validateDefaultValues() {
    for (final input in inputs.values) {
      for (final field in input.fields) {
        if (field.initialValue != null) {
          validateConstValue(field.type, field.initialValue, field.name);
        }
      }
    }
    for (final query in queries.values) {
      for (final arg in query.arguments) {
        if (arg.defaultValue != null) {
          validateConstValue(arg.type, arg.defaultValue!.value, arg.tokenInfo);
        }
      }
    }
    for (final typeDef in types.values) {
      for (final field in typeDef.fields) {
        for (final arg in field.arguments) {
          if (arg.defaultValue != null) {
            validateConstValue(arg.type, arg.defaultValue!.value, arg.tokenInfo);
          }
        }
      }
    }
  }

  static const _builtInScalars = {'String', 'ID', 'Int', 'Long', 'Float', 'Boolean'};

  void validateConstValue(GLType type, Object? value, TokenInfo info,
      {String context = 'default value'}) {
    if (value == null) {
      if (!type.nullable) {
        throw ParseException(
            "${_capitalized(context)} null is not valid for non-null type '${type.token}'",
            info: info);
      }
      return;
    }
    if (type is GLListType) {
      final items = value is List ? value : [value];
      for (final item in items) {
        validateConstValue(type.inlineType, item, info, context: context);
      }
      return;
    }
    final token = type.token;
    if (_builtInScalars.contains(token)) {
      if (!_isValidBuiltInScalar(token, value)) _throwInvalid(context, value, "type '$token'", info);
      return;
    }
    final enumDef = enums[token];
    if (enumDef != null) {
      _validateEnumValue(enumDef, value, context, info);
      return;
    }
    final inputDef = inputs[token];
    if (inputDef != null) {
      if (value is! Map) _throwInvalid(context, value, "input type '$token'", info);
      _validateInputObject(inputDef, value, context, info);
    }
  }

  bool _isValidBuiltInScalar(String scalar, Object value) {
    final isQuoted = value is String && value.length >= 2 && value.startsWith('"') && value.endsWith('"');
    switch (scalar) {
      case 'String':
        return isQuoted;
      case 'ID':
        return isQuoted || value is int;
      case 'Int':
      case 'Long':
        return value is int;
      case 'Float':
        return value is num;
      case 'Boolean':
        return value is bool;
      default:
        return true;
    }
  }

  void _validateEnumValue(GLEnumDefinition def, Object value, String context, TokenInfo info) {
    final isBareName = value is String && !value.startsWith('"');
    if (!isBareName) {
      _throwInvalid(context, value, "enum type '${def.token}' (enum values are written without quotes)", info);
    }
    if (!def.values.any((v) => v.value.token == value)) {
      throw ParseException("${_capitalized(context)} $value is not a value of enum '${def.token}'", info: info);
    }
  }

  void _validateInputObject(GLInputDefinition def, Map value, String context, TokenInfo info) {
    for (final entry in value.entries) {
      final field = def.getFieldByName(entry.key);
      if (field == null) {
        throw ParseException(
            "Unknown field '${entry.key}' in $context for input type '${def.token}'",
            info: info);
      }
      validateConstValue(field.type, entry.value, field.name, context: context);
    }
    for (final field in def.fields) {
      if (!field.type.nullable && field.initialValue == null && !value.containsKey(field.name.token)) {
        throw ParseException(
            "Missing required field '${field.name.token}' in $context for input type '${def.token}'",
            info: info);
      }
    }
  }

  String _capitalized(String text) => text[0].toUpperCase() + text.substring(1);

  Never _throwInvalid(String context, Object value, String expected, TokenInfo info) {
    throw ParseException("${_capitalized(context)} $value is not valid for $expected", info: info);
  }
}

class _SeenField {
  final String typeName;
  final String shape;
  final GLType type;

  _SeenField(this.typeName, this.shape, this.type);
}
