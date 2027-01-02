import 'package:graphlink/src/serializers/java/java_imports.dart';
import 'package:graphlink/src/extensions.dart';
import 'package:graphlink/src/utils.dart';
import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_input_definition.dart';
import 'package:graphlink/src/model/gl_type.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_builder_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_include_nulls_extension.dart';
import 'package:graphlink/src/model/gl_token.dart';
import 'package:graphlink/src/model/gl_token_with_fields.dart';
import 'package:graphlink/src/model/gl_type_definition.dart';
import 'package:graphlink/src/serializers/java/java_serializer.dart';

class JavaAccessorSerializer {
  final JavaSerializer _owner;
  const JavaAccessorSerializer(this._owner);

  String generateContructor(String name, List<GLField> fields, String? modifier, GLToken context,
      {bool checkForNulls = false, bool isTypeField = false}) {
    final nullCheck = checkForNulls ? requiredChecks(fields, context, owner: isTypeField ? name : null).join('\n') : '';

    if (fields.isNotEmpty) {
      // Add Arrays import if any field has a list-type default value.
      final hasListDefault = fields.any((e) => !isTypeField && e.initialValue != null && e.type.isList);
      if (hasListDefault) {
        context.addImport(JavaImports.arrays);
      }
    }
    return _owner.codeGenUtils.createMethod(
      returnType: modifier,
      methodName: name,
      arguments: fields.map((e) => _owner.serializeArgumentField(e, isTypeField: isTypeField)).toList(),
      statements: [
        if (nullCheck.isNotEmpty) nullCheck,
        ...fields.map((e) {
          if (!isTypeField && e.initialValue != null && !e.keepsNullOverDefault) {
            final lit = _owner.serializeDefaultLiteral(e.type, e.initialValue);
            return "this.${e.codeName} = ${e.codeName} != null ? ${e.codeName} : $lit;";
          }
          return "this.${e.codeName} = ${e.codeName};";
        }),
      ],
    );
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

  String generateBuilder(GLTokenWithFields owner, String name, List<GLField> fields, bool forInput) {
    if (fields.isEmpty) {
      return "";
    }

    final utils = _owner.codeGenUtils;
    final names = _owner.grammar.builderNamesOf(owner);
    final varargs = owner is GLInputDefinition ? _owner.grammar.builderVarargFieldsOf(owner).where(fields.contains).toList() : <GLField>[];
    if (varargs.isNotEmpty || (forInput && fields.any((f) => f.keepsNullOverDefault && f.type.isList))) {
      owner.addImport(JavaImports.arrays);
    }

    final copyChain = fields.map((e) => '.${e.codeName}(${e.codeName})').join('\n').ident();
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
      statements: ['return ${utils.callExpression(names.factory, [])}\n$copyChain;'],
    ));

    buffer.writeln();
    buffer.writeln(utils.createClass(staticClass: true, className: names.className, statements: [
      ...fields.map((field) {
        final annotation = _owner.isPrimitiveType(field.type) ? null : _owner.getJSpecifyAnnoation(field);
        final initialValue = forInput && field.keepsNullOverDefault ? field.initialValue : null;
        final copy = GLField(name: field.name, type: field.type, arguments: field.arguments, directives: [], initialValue: initialValue)
          ..codeName = field.codeName;
        final serialized = _owner.serializeField(copy, false, !forInput);
        return annotation != null ? '$annotation\n$serialized' : serialized;
      }),
      "",
      ...fields.map((e) {
        final annotation = _owner.isPrimitiveType(e.type) ? null : _owner.getJSpecifyAnnoation(e);
        return utils.createMethod(
            returnType: 'public ${names.className}',
            methodName: e.codeName,
            arguments: ['${annotation != null ? "$annotation " : ""}${_owner.serializeArgumentField(e)}'],
            statements: ['this.${e.codeName} = ${e.codeName};', 'return this;']);
      }),
      for (final e in varargs)
        utils.createMethod(
            returnType: 'public ${names.className}',
            methodName: e.codeName,
            arguments: ['${_owner.serializeType((e.type as GLListType).type).toBoxedType}... values'],
            statements: ['this.${e.codeName} = Arrays.asList(values);', 'return this;']),
      "",
      utils.createMethod(
          returnType: 'public $name', methodName: 'build', statements: ['return new $name(${fields.map((e) => e.codeName).join(", ")});']),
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

  String serializeSetter(GLField field, GLToken context, {bool checkForNulls = false}) {
    if (checkForNulls) {
      context.addImport(JavaImports.objects);
    }
    final annotation = _owner.isPrimitiveType(field.type) ? null : _owner.getJSpecifyAnnoation(field);
    return _owner.codeGenUtils.createMethod(returnType: 'public void', methodName: _setterName(field.codeName), arguments: [
      '${annotation != null ? "$annotation " : ""}${_owner.serializeArgumentField(field)}'
    ], statements: [
      if (checkForNulls && !field.type.nullable && !_owner.isPrimitiveType(field.type)) 'Objects.requireNonNull(${field.codeName});',
      "this.${field.codeName} = ${field.codeName};"
    ]);
  }
}
