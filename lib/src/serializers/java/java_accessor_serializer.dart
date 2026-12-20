import 'package:graphlink/src/serializers/java/java_imports.dart';
import 'package:graphlink/src/extensions.dart';
import 'package:graphlink/src/utils.dart';
import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_input_definition.dart';
import 'package:graphlink/src/model/gl_type.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_builder_extension.dart';
import 'package:graphlink/src/model/gl_token.dart';
import 'package:graphlink/src/model/gl_token_with_fields.dart';
import 'package:graphlink/src/model/gl_type_definition.dart';
import 'package:graphlink/src/serializers/java/java_json_codec.dart';
import 'package:graphlink/src/serializers/java/java_serializer.dart';

class JavaAccessorSerializer {
  final JavaSerializer _owner;
  const JavaAccessorSerializer(this._owner);

  String generateContructor(String name, List<GLField> fields, String? modifier, GLToken context,
      {bool checkForNulls = false, bool isTypeField = false, List<GLField> tracked = const []}) {
    final nullCheck = checkForNulls ? requiredChecks(fields, context, owner: isTypeField ? name : null).join('\n') : '';

    if (fields.isNotEmpty) {
      // Add Arrays import if any field has a list-type default value.
      final hasListDefault = fields.any((e) => !isTypeField && e.initialValue != null && e.type.isList);
      if (hasListDefault) {
        context.addImport(JavaImports.arrays);
      }
    }
    final trackedNames = tracked.map((f) => f.codeName).toSet();
    if (trackedNames.isNotEmpty) {
      context
        ..addImport(JavaImports.set)
        ..addImport(JavaImports.hashSet);
    }
    final utils = _owner.codeGenUtils;
    const nullSet = JavaJsonCodec.nullSet;
    final arguments = fields.map((e) => _owner.serializeArgumentField(e, isTypeField: isTypeField)).toList();
    final assignments = fields.map((e) {
      if (!isTypeField && e.initialValue != null) {
        final lit = _owner.serializeDefaultLiteral(e.type, e.initialValue);
        if (trackedNames.contains(e.codeName)) {
          return utils.ifStatement(
              condition: '${e.codeName} == null && !$nullSet.contains(${JavaJsonCodec.nullName(e)})',
              ifBlockStatements: ['this.${e.codeName} = $lit;'],
              elseBlockStatements: ['this.${e.codeName} = ${e.codeName};']);
        }
        return "this.${e.codeName} = ${e.codeName} != null ? ${e.codeName} : $lit;";
      }
      return "this.${e.codeName} = ${e.codeName};";
    }).toList();
    if (trackedNames.isEmpty) {
      return utils.createMethod(
        returnType: modifier,
        methodName: name,
        arguments: arguments,
        statements: [if (nullCheck.isNotEmpty) nullCheck, ...assignments],
      );
    }
    if (fields.isEmpty) {
      return utils.createMethod(returnType: modifier, methodName: name, statements: ['this.$nullSet = new HashSet<>();']);
    }
    final names = fields.map((e) => e.codeName).join(', ');
    return [
      utils.createMethod(returnType: modifier, methodName: name, arguments: arguments, statements: [
        'this($names, new HashSet<>());',
        for (final field in tracked)
          utils.ifStatement(condition: '${field.codeName} == null', ifBlockStatements: ['this.$nullSet.add(${JavaJsonCodec.nullName(field)});']),
      ]),
      utils.createMethod(returnType: 'private', methodName: name, arguments: [...arguments, 'Set<String> $nullSet'], statements: [
        if (nullCheck.isNotEmpty) nullCheck,
        ...assignments,
        'this.$nullSet = $nullSet;',
      ]),
    ].join('\n\n');
  }

  /// One `Objects.requireNonNull` per required field; with [owner], the failure names the field.
  List<String> requiredChecks(List<GLField> fields, GLToken context, {String? owner}) {
    final checks = [
      for (final e in fields)
        if (!e.type.nullable && e.initialValue == null && !_owner.isPrimitiveType(e.type))
          'Objects.requireNonNull(${e.codeName}${owner == null ? '' : ', "$owner.${e.name.token}"'});',
    ];
    if (checks.isNotEmpty) context.addImport(JavaImports.objects);
    return checks;
  }

  String generateBuilder(GLTokenWithFields owner, String name, List<GLField> fields, bool forInput, {List<GLField> tracked = const []}) {
    if (fields.isEmpty) {
      return "";
    }

    final utils = _owner.codeGenUtils;
    final names = _owner.grammar.builderNamesOf(owner);
    final varargs = owner is GLInputDefinition ? _owner.grammar.builderVarargFieldsOf(owner).where(fields.contains).toList() : <GLField>[];
    if (varargs.isNotEmpty) owner.addImport(JavaImports.arrays);

    final copyChain = fields.map((e) => '.${e.codeName}(${e.codeName})').join('\n').ident();
    final trackedNames = tracked.map((f) => f.codeName).toSet();
    const nullSet = JavaJsonCodec.nullSet;
    if (trackedNames.isNotEmpty) {
      owner
        ..addImport(JavaImports.set)
        ..addImport(JavaImports.hashSet);
    }
    var buffer = StringBuffer();
    buffer.writeln(utils.createMethod(
      returnType: "public static ${names.className}",
      methodName: names.factory,
      statements: ['return new ${names.className}();'],
    ));

    buffer.writeln();
    buffer.writeln(utils.createMethod(
      returnType: "public ${names.className}",
      methodName: names.toBuilder,
      statements: trackedNames.isEmpty
          ? ['return ${utils.callExpression(names.factory, [])}\n$copyChain;']
          : [
              '${names.className} glBuilder_ = ${utils.callExpression(names.factory, [])}\n$copyChain;',
              'glBuilder_.$nullSet.clear();',
              'glBuilder_.$nullSet.addAll($nullSet);',
              'return glBuilder_;',
            ],
    ));

    buffer.writeln();
    buffer.writeln(utils.createClass(staticClass: true, className: names.className, statements: [
      ...fields.map((field) {
        final annotation = _owner.isPrimitiveType(field.type) ? null : _owner.getJSpecifyAnnoation(field);
        final copy = GLField(name: field.name, type: field.type, arguments: field.arguments, directives: [])..codeName = field.codeName;
        final serialized = _owner.serializeField(copy, false, !forInput);
        return annotation != null ? '$annotation\n$serialized' : serialized;
      }),
      if (trackedNames.isNotEmpty) 'private final Set<String> $nullSet = new HashSet<>();',
      "",
      ...fields.map((e) {
        final annotation = _owner.isPrimitiveType(e.type) ? null : _owner.getJSpecifyAnnoation(e);
        return utils.createMethod(
            returnType: 'public ${names.className}',
            methodName: e.codeName,
            arguments: ['${annotation != null ? "$annotation " : ""}${_owner.serializeArgumentField(e)}'],
            statements: [
              'this.${e.codeName} = ${e.codeName};',
              if (trackedNames.contains(e.codeName)) trackPresence(e),
              'return this;'
            ]);
      }),
      for (final e in varargs)
        utils.createMethod(
            returnType: 'public ${names.className}',
            methodName: e.codeName,
            arguments: ['${_owner.serializeType((e.type as GLListType).type).toBoxedType}... values'],
            statements: [
              'this.${e.codeName} = Arrays.asList(values);',
              if (trackedNames.contains(e.codeName)) 'this.$nullSet.remove(${JavaJsonCodec.nullName(e)});',
              'return this;'
            ]),
      "",
      utils.createMethod(
          returnType: 'public $name', methodName: 'build', statements: [
            'return new $name(${[...fields.map((e) => e.codeName), if (trackedNames.isNotEmpty) 'new HashSet<>($nullSet)'].join(", ")});'
          ]),
    ]));

    return buffer.toString();
  }

  String serializeGetter(GLField field, GLTokenWithFields context, {bool checkForNulls = false, bool isTypeField = false, bool isOverride = false}) {
    if (checkForNulls) {
      context.addImport(JavaImports.objects);
    }
    var returnType = _owner.serializeType(field.type);
    // Java's override rules require a primitive return type to match the
    // superinterface's exactly — a non-null `Boolean!` narrowing a nullable
    // `Boolean` produces a primitive `boolean` getter that neither compiles
    // against nor satisfies a `Boolean`-returning interface method (and would
    // wrongly rename to `isAlive`). Reference-type narrowing (including list
    // element types, e.g. `[Lion!]!` narrowing `[Animal!]!`) is legal Java
    // covariance and must NOT be rewritten here — for lists that covariance is
    // made to type-check by widening the *interface's own* declaration to
    // `List<? extends X>` (see wildcardListReturnType), not by changing the
    // implementer's getter.
    final interfaceField = isOverride && context is GLTypeDefinition ? context.getInterfaceField(field) : null;
    if (interfaceField != null && !interfaceField.type.isList) {
      final interfaceType = _owner.serializeType(interfaceField.type);
      if (javaPrimitives.contains(returnType) && !javaPrimitives.contains(interfaceType)) {
        returnType = interfaceType;
      }
    }
    var jspecifyAnnotation = _owner.isPrimitiveType(field.type) ? null : _owner.getJSpecifyAnnoation(field);
    var result = _owner.codeGenUtils.createMethod(
        returnType: "public ${returnType}",
        methodName: _owner.getterName(context, field.name.token),
        statements: [
          if (checkForNulls && !field.type.nullable && !_owner.isPrimitiveType(field.type)) 'Objects.requireNonNull(${field.codeName});',
          'return ${field.codeName};'
        ]);
    var buffer = StringBuffer();
    if (isOverride) {
      buffer.writeln("@Override");
    }
    if (jspecifyAnnotation != null) {
      buffer.writeln(jspecifyAnnotation);
    }
    buffer.write(result);
    return buffer.toString();
  }

  String _setterName(String propertyName) {
    return _accessorName(propertyName, true, false);
  }

  String _accessorName(String name, bool setter, bool isBoolean) => JavaSerializer.accessorName(name, setter: setter, isBoolean: isBoolean);

  String serializeSetter(GLField field, GLToken context, {bool checkForNulls = false, bool tracked = false}) {
    if (checkForNulls) {
      context.addImport(JavaImports.objects);
    }
    final annotation = _owner.isPrimitiveType(field.type) ? null : _owner.getJSpecifyAnnoation(field);
    return _owner.codeGenUtils.createMethod(returnType: 'public void', methodName: _setterName(field.codeName), arguments: [
      '${annotation != null ? "$annotation " : ""}${_owner.serializeArgumentField(field)}'
    ], statements: [
      if (checkForNulls && !field.type.nullable && !_owner.isPrimitiveType(field.type)) 'Objects.requireNonNull(${field.codeName});',
      "this.${field.codeName} = ${field.codeName};",
      if (tracked) trackPresence(field),
    ]);
  }

  String trackPresence(GLField field) => _owner.codeGenUtils.ifStatement(
        condition: '${field.codeName} == null',
        ifBlockStatements: ['this.${JavaJsonCodec.nullSet}.add(${JavaJsonCodec.nullName(field)});'],
        elseBlockStatements: ['this.${JavaJsonCodec.nullSet}.remove(${JavaJsonCodec.nullName(field)});'],
      );
}
