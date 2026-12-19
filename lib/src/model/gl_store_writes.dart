import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_input_definition.dart';
import 'package:graphlink/src/model/gl_store_write.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_filter_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_geo_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_patch_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_storage_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_store_extension.dart';

const _plainOperators = {GLFilterOperator.size, GLFilterOperator.regex, GLFilterOperator.regexOptions};

/// What every member of a filter, a patch, a comparison or an update type writes to the store. The decisions are made
/// here, on the IR, once; a store only gives the template of each write, and refuses with [unsupported] one it cannot
/// express.
abstract class GLStoreWrites {
  final GLParser grammar;
  final _writes = <GLInputDefinition, List<GLStoreWrite>>{};

  GLStoreWrites(this.grammar);

  String get storeName;

  /// The writes of the members of [input], in order. Members that only hold another's operators have none of their own.
  List<GLStoreWrite> writesOf(GLInputDefinition input) {
    final kind = grammar.dataInputKindOf(input);
    if (kind == null) throw ArgumentError('${input.token} is not a filter, a patch or a generated comparison or update type');
    return _writes.putIfAbsent(input, () => List.unmodifiable(_build(kind, input)));
  }

  Never unsupported(GLField member, String what) =>
      throw ParseException('$storeName cannot write $what', info: member.name);

  GLWriteTemplate equality(GLField member);

  GLWriteTemplate filterOperator(GLField member, GLFilterOperator operator);

  GLWriteTemplate isNull(GLField member, bool isNull);

  GLWriteTemplate elementMatch(GLField member);

  GLWriteTemplate logical(GLField member, GLFilterMemberKind kind);

  GLWriteTemplate geoWrapper(GLField member, GLGeoFilterOperator operator, {required bool geoJson});

  GLWriteCombine geoCombine(GLGeoFilterOperator operator, {required bool geoJson, required int operands});

  GLWriteTemplate geoOperand(GLField member, GLGeoFilterOperator operator, {required bool geoJson, required bool first});

  GLWriteTemplate set(GLField member);

  GLWriteTemplate updateOperator(GLField member, GLPatchOperator operator);

  GLWriteTemplate elementPath(GLField member);

  GLWriteTemplate elementFilterOfAll(GLField member);

  GLWriteTemplate optionalListGuard(GLField member);

  List<GLStoreWrite> _build(GLDataInputKind kind, GLInputDefinition input) {
    switch (kind) {
      case GLDataInputKind.filter:
        return _filter(input);
      case GLDataInputKind.comparison:
        return _comparison(input);
      case GLDataInputKind.geoComparison:
        return _geoComparison(input);
      case GLDataInputKind.geoCompanion:
        return [_geoCompanion(input)];
      case GLDataInputKind.patch:
        return _patch(input);
      case GLDataInputKind.update:
        return _update(input);
      case GLDataInputKind.edit:
        return _edit(input);
    }
  }

  List<GLStoreWrite> Function() _of(GLInputDefinition? target) => () => target == null ? const [] : writesOf(target);

  List<GLStoreWrite> _filter(GLInputDefinition input) {
    final writes = <GLStoreWrite>[];
    for (final field in input.fields) {
      final member = grammar.filterMemberOf(field)!;
      final entityField = member.entityField;
      switch (member.kind) {
        case GLFilterMemberKind.operators:
          break;
        case GLFilterMemberKind.equality:
          final operators = input.fields.where((f) {
            final other = grammar.filterMemberOf(f)!;
            return other.kind == GLFilterMemberKind.operators && other.entityField == entityField;
          });
          final operatorsMember = operators.isEmpty ? null : operators.single;
          final merged = member.operatorType == null ? null : grammar.inputs[member.operatorType!.token];
          writes.add(GLStoreWrite(GLWriteKind.equality,
              member: field,
              entityField: entityField,
              path: member.storedName,
              tag: grammar.storeTagOf(entityField!),
              merge: operatorsMember == null && merged == null
                  ? GLWriteMerge.none
                  : grammar.isGeoValueField(entityField)
                      ? GLWriteMerge.replacedByOperators
                      : GLWriteMerge.withOperators,
              operatorsMember: operatorsMember,
              operatorsInput: merged,
              template: equality(field)));
          break;
        case GLFilterMemberKind.nested:
          final target = grammar.inputs[field.type.token];
          writes.add(member.elementMatch
              ? GLStoreWrite(GLWriteKind.elementMatch,
                  member: field,
                  entityField: entityField,
                  path: member.storedName,
                  target: target,
                  template: elementMatch(field),
                  children: _of(target))
              : GLStoreWrite(GLWriteKind.nested,
                  member: field,
                  entityField: entityField,
                  path: grammar.nestedStoredPrefixOf(entityField!),
                  target: target,
                  children: _of(target)));
          break;
        case GLFilterMemberKind.and:
        case GLFilterMemberKind.or:
        case GLFilterMemberKind.not:
          writes.add(GLStoreWrite(
              const {
                GLFilterMemberKind.and: GLWriteKind.and,
                GLFilterMemberKind.or: GLWriteKind.or,
                GLFilterMemberKind.not: GLWriteKind.not,
              }[member.kind]!,
              member: field,
              target: input,
              template: logical(field, member.kind),
              children: _of(input)));
          break;
      }
    }
    return writes;
  }

  List<GLStoreWrite> _comparison(GLInputDefinition input) {
    final writes = <GLStoreWrite>[];
    for (final field in input.fields) {
      final operator = grammar.filterOperatorOf(field)!;
      if (operator == GLFilterOperator.isNull) {
        for (final isNull in [true, false]) {
          writes.add(GLStoreWrite(GLWriteKind.operator,
              member: field,
              filterOperator: operator,
              condition: isNull ? GLWriteCondition.isTrue : GLWriteCondition.isFalse,
              value: GLWriteValue.none,
              template: this.isNull(field, isNull)));
        }
        continue;
      }
      final plain = _plainOperators.contains(operator);
      writes.add(GLStoreWrite(GLWriteKind.operator,
          member: field,
          filterOperator: operator,
          requiredWith: grammar.requiredMemberOf(input, field),
          tagged: !plain,
          value: plain ? GLWriteValue.plain : GLWriteValue.stored,
          template: filterOperator(field, operator)));
    }
    return writes;
  }

  List<GLStoreWrite> _geoComparison(GLInputDefinition input) {
    return [
      for (final field in input.fields)
        GLStoreWrite(GLWriteKind.geoMember,
            member: field,
            geoOperator: grammar.geoFilterOperatorOf(field),
            target: grammar.inputs[field.type.token],
            value: GLWriteValue.none,
            children: _of(grammar.inputs[field.type.token])),
    ];
  }

  GLStoreWrite _geoCompanion(GLInputDefinition input) {
    final operator = grammar.geoCompanionOperatorOf(input)!;
    final geoJson = grammar.isGeoJsonCompanion(input);
    final fields = input.fields.toList();
    final operands = [
      for (var i = 0; i < fields.length; i++)
        GLStoreWrite(GLWriteKind.geoOperand,
            member: fields[i],
            entityField: fields[i],
            condition: fields[i].type.nullable ? GLWriteCondition.notNull : GLWriteCondition.always,
            template: geoOperand(fields[i], operator, geoJson: geoJson, first: i == 0)),
    ];
    return GLStoreWrite(GLWriteKind.geo,
        member: fields.first,
        geoOperator: operator,
        condition: GLWriteCondition.always,
        value: GLWriteValue.none,
        combine: geoCombine(operator, geoJson: geoJson, operands: fields.length),
        template: geoWrapper(fields.first, operator, geoJson: geoJson),
        children: () => operands);
  }

  List<GLStoreWrite> _patch(GLInputDefinition input) {
    final writes = <GLStoreWrite>[];
    for (final field in input.fields) {
      final member = grammar.patchMemberOf(field)!;
      final entityField = member.entityField;
      final alternativeType = member.alternativeType;
      final alternative = member.alternative == null
          ? null
          : _updateMember(field, member.alternative!, grammar.inputs[alternativeType!.token]);
      switch (member.kind) {
        case GLPatchMemberKind.set:
          writes.add(_set(field, member, alternative));
          break;
        case GLPatchMemberKind.replace:
          writes.add(member.columnKeys.isEmpty
              ? _set(field, member, alternative)
              : GLStoreWrite(GLWriteKind.replaceColumns,
                  member: field,
                  entityField: entityField,
                  path: grammar.nestedStoredPrefixOf(entityField),
                  value: GLWriteValue.document,
                  columnKeys: member.columnKeys,
                  alternative: alternative,
                  template: set(field),
                  absentTemplate: updateOperator(field, GLPatchOperator.unset)));
          break;
        case GLPatchMemberKind.nested:
          final target = grammar.inputs[field.type.token];
          writes.add(GLStoreWrite(GLWriteKind.nested,
              member: field,
              entityField: entityField,
              path: grammar.nestedStoredPrefixOf(entityField),
              alternative: alternative,
              target: target,
              children: _of(target)));
          break;
        case GLPatchMemberKind.update:
        case GLPatchMemberKind.unset:
          writes.add(_updateMember(field, member, grammar.inputs[field.type.token]));
          break;
      }
    }
    return writes;
  }

  GLStoreWrite _set(GLField field, GLPatchMember member, GLStoreWrite? alternative) => GLStoreWrite(GLWriteKind.set,
      member: field,
      entityField: member.entityField,
      path: member.storedName,
      tag: grammar.storeTagOf(member.entityField),
      alternative: alternative,
      template: set(field));

  GLStoreWrite _updateMember(GLField field, GLPatchMember member, GLInputDefinition? target) => GLStoreWrite(
      GLWriteKind.update,
      member: field,
      entityField: member.entityField,
      path: member.columnKeys.isEmpty ? member.storedName : grammar.nestedStoredPrefixOf(member.entityField),
      columnKeys: member.columnKeys,
      value: GLWriteValue.none,
      target: target,
      children: _of(target));

  List<GLStoreWrite> _update(GLInputDefinition input) {
    final writes = <GLStoreWrite>[];
    for (final field in input.fields) {
      final operator = grammar.patchOperatorOf(field)!;
      final target = grammar.inputs[field.type.token];
      if (operator.isElementEdit) {
        final all = operator == GLPatchOperator.updateAll;
        writes.add(GLStoreWrite(all ? GLWriteKind.elementEditAll : GLWriteKind.elementEdit,
            member: field,
            patchOperator: operator,
            value: GLWriteValue.none,
            target: target,
            template: all ? elementPath(field) : null,
            elementFilter: all ? elementFilterOfAll(field) : null,
            guard: grammar.optionalListUpdates.contains(input) ? optionalListGuard(field) : null,
            children: _of(target)));
        continue;
      }
      final unset = operator == GLPatchOperator.unset;
      writes.add(GLStoreWrite(GLWriteKind.updateOperator,
          member: field,
          patchOperator: operator,
          condition: unset ? GLWriteCondition.isTrue : GLWriteCondition.notNull,
          tagged: !unset && operator != GLPatchOperator.pop,
          value: unset
              ? GLWriteValue.none
              : operator == GLPatchOperator.pop
                  ? GLWriteValue.popPosition
                  : grammar.inputs.containsKey(field.type.firstType.token)
                      ? GLWriteValue.document
                      : GLWriteValue.stored,
          template: updateOperator(field, operator)));
    }
    return writes;
  }

  List<GLStoreWrite> _edit(GLInputDefinition input) {
    final selector = input.getFieldByName('filter')!;
    final patch = input.getFieldByName('patch')!;
    final selectorTarget = grammar.inputs[selector.type.token];
    final patchTarget = grammar.inputs[patch.type.token];
    return [
      GLStoreWrite(GLWriteKind.elementSelect,
          member: selector,
          condition: GLWriteCondition.always,
          value: GLWriteValue.none,
          target: selectorTarget,
          children: _of(selectorTarget)),
      GLStoreWrite(GLWriteKind.elementPatch,
          member: patch,
          condition: GLWriteCondition.always,
          value: GLWriteValue.none,
          target: patchTarget,
          template: elementPath(patch),
          children: _of(patchTarget)),
    ];
  }
}
