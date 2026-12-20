import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_input_definition.dart';
import 'package:graphlink/src/model/gl_mongo_dialect.dart';
import 'package:graphlink/src/model/gl_store_tree.dart';
import 'package:graphlink/src/model/mongo/gl_mongo_tree.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_filter_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_patch_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_storage_extension.dart';

const _dialect = GLMongoDialect();
const _plainOperators = {GLFilterOperator.size, GLFilterOperator.regex, GLFilterOperator.regexOptions};

class _Gate {
  final GLMongoValue on;
  final GLMongoChoiceTest test;
  final bool passes;

  const _Gate(this.on, this.test, this.passes);
}

class _Run {
  final checks = <GLStoreCheck>[];
  final owners = <GLMongoDocument, Map<String, GLStoreMember>>{};
  final claims = <String, List<GLStoreMember>>{};
  final stack = <GLInputDefinition>[];
  final filters = <GLMongoNode>[];
  final filterGuards = <int, GLMongoArray>{};
  final guard = GLMongoArray();
  final refused = <GLStoreMember>[];
  final collectors = <List<GLMongoNode>>[];
  final checked = GLMongoArray();
  final gates = <_Gate>[];
  var elements = 0;
  var inElement = 0;
}

/// Builds the document tree of MongoDB for every kind of filter and patch input.
class GLMongoTreeBuilder extends GLStoreTreeBuilder<GLMongoTree> {
  final GLParser grammar;

  GLMongoTreeBuilder(this.grammar);

  GLMongoDialect get _d => _dialect;

  @override
  GLMongoTree treeOf(GLInputDefinition input) {
    final kind = grammar.dataInputKindOf(input);
    if (kind == null) throw ArgumentError('${input.token} is not a filter, a patch or a generated comparison or update type');
    final run = _Run();
    final root = GLMongoDocument();
    switch (kind) {
      case GLDataInputKind.filter:
        _filter(run, root, input, const [], '');
        break;
      case GLDataInputKind.comparison:
        _comparison(run, root, input, const [], null);
        break;
      case GLDataInputKind.geoComparison:
        _geoComparison(run, root, input, const []);
        break;
      case GLDataInputKind.geoCompanion:
        _geo(run, root, input, const []);
        break;
      case GLDataInputKind.patch:
        run.collectors.add([]);
        _patch(run, root, input, const [], '');
        run.checked.items.add(GLMongoNonEmpty(GLMongoArray(run.collectors.removeLast()), 'The patch changes nothing'));
        break;
      case GLDataInputKind.update:
        _update(run, root, input, const [], [glMongoOwnPath], null);
        break;
      case GLDataInputKind.edit:
        _element(run, root, glMongoOwnPath, const [], GLPatchOperator.update, input, false);
        break;
    }
    _conflicts(run);
    if (run.refused.isNotEmpty) run.checks.add(GLRefusedInUpsert(run.refused));
    return GLMongoTree(input, run.checks, kind, root,
        arrayFilters: run.filters.isEmpty ? null : GLMongoArray(run.filters),
        guard: run.guard.items.isEmpty ? null : run.guard,
        checked: run.checked.items.isEmpty ? null : run.checked);
  }

  void _enter(_Run run, GLInputDefinition input) {
    if (run.stack.contains(input)) {
      throw ParseException('${input.token}: its nesting contains itself', info: input.tokenInfo);
    }
    run.stack.add(input);
  }

  void _put(_Run run, GLMongoDocument doc, String key, GLMongoNode node, GLStoreMember member) {
    final owners = run.owners.putIfAbsent(doc, () => {});
    final owner = owners[key];
    if (owner != null) {
      run.checks.add(GLConflicts(owner, member));
      return;
    }
    doc.entries[key] = node;
    owners[key] = member;
  }

  GLStoreMember _member(List<GLField> path, [GLField? last]) => GLStoreMember([...path, if (last != null) last]);

  void _filter(_Run run, GLMongoDocument doc, GLInputDefinition input, List<GLField> path, String prefix) {
    _enter(run, input);
    for (final field in input.fields) {
      final member = grammar.filterMemberOf(field)!;
      final self = [...path, field];
      switch (member.kind) {
        case GLFilterMemberKind.operators:
          break;
        case GLFilterMemberKind.equality:
          _equality(run, doc, input, field, member, path, prefix);
          break;
        case GLFilterMemberKind.nested:
          final target = grammar.inputs[field.type.token]!;
          if (member.elementMatch) {
            final inner = GLMongoDocument();
            _filter(run, inner, target, self, '');
            _put(run, doc, prefix + member.storedName!, GLMongoDocument({_d.elementMatch: inner}), _member(self));
          } else {
            _filter(run, doc, target, self, prefix + grammar.nestedStoredPrefixOf(member.entityField!));
          }
          break;
        case GLFilterMemberKind.and:
          _logical(doc, _d.logicalOperator(member.kind),
              GLMongoEach(self, input, prefix, single: false, ifEmptyItem: GLEmptyItem.dropItem));
          break;
        case GLFilterMemberKind.or:
          final each = GLMongoEach(self, input, prefix, single: false, ifEmptyItem: GLEmptyItem.dropNode);
          final or = _d.logicalOperator(member.kind);
          final alternatives = GLMongoChoice(GLMongoValue(self), GLMongoChoiceTest.isEmpty,
              GLMongoConstant.whole([_d.matchNothing]), GLMongoArray([each]));
          if (doc.entries.containsKey(or)) {
            _logical(doc, _d.logicalOperator(GLFilterMemberKind.and), GLMongoDocument({or: alternatives}));
          } else {
            doc.entries[or] = alternatives;
          }
          break;
        case GLFilterMemberKind.not:
          _logical(doc, _d.logicalOperator(member.kind),
              GLMongoEach(self, input, prefix, single: true, ifEmptyItem: GLEmptyItem.keep));
          break;
      }
    }
    run.stack.removeLast();
  }

  void _logical(GLMongoDocument doc, String key, GLMongoNode item) {
    (doc.entries.putIfAbsent(key, () => GLMongoArray()) as GLMongoArray).items.add(item);
  }

  void _equality(_Run run, GLMongoDocument doc, GLInputDefinition input, GLField field, GLFilterMember member,
      List<GLField> path, String prefix) {
    final entity = member.entityField!;
    final self = [...path, field];
    final value = GLMongoValue(self, entityField: entity);
    final operators = input.fields.where((f) {
      final other = grammar.filterMemberOf(f)!;
      return other.kind == GLFilterMemberKind.operators && other.entityField == entity;
    });
    final GLMongoNode node;
    if (member.operatorType != null) {
      final comparison = GLMongoDocument();
      _operatorsInto(run, comparison, grammar.inputs[member.operatorType!.token]!, self, entity);
      node = GLMongoChoice(GLMongoValue(self), GLMongoChoiceTest.holdsObject, comparison, value);
    } else if (operators.isEmpty) {
      node = value;
    } else {
      final merged = GLMongoDocument();
      _put(run, merged, _d.filterOperator(GLFilterOperator.eq), value, _member(self));
      _operatorsInto(run, merged, grammar.inputs[operators.single.type.token]!, [...path, operators.single], entity);
      node = merged;
    }
    _put(run, doc, prefix + member.storedName!, node, _member(self));
  }

  void _operatorsInto(_Run run, GLMongoDocument doc, GLInputDefinition input, List<GLField> path, GLField entity) {
    if (grammar.dataInputKindOf(input) == GLDataInputKind.geoComparison) {
      _geoComparison(run, doc, input, path);
    } else {
      _comparison(run, doc, input, path, entity);
    }
  }

  void _comparison(_Run run, GLMongoDocument doc, GLInputDefinition input, List<GLField> path, GLField? entity) {
    for (final field in input.fields) {
      final operator = grammar.filterOperatorOf(field)!;
      final self = [...path, field];
      final on = GLMongoValue(self);
      final GLMongoNode node;
      final String key;
      if (operator == GLFilterOperator.isNull) {
        key = _d.isNullKey;
        GLMongoNode condition(bool isNull) => GLMongoDocument({
              for (final entry in _d.isNullCondition(isNull).entries)
                entry.key: entry.value == null ? const GLMongoConstant.explicitNull() : GLMongoConstant(entry.value)
            });
        node = GLMongoChoice(on, GLMongoChoiceTest.isTrue, condition(true), condition(false));
      } else {
        key = _d.filterOperator(operator);
        final value = GLMongoValue(self, entityField: _plainOperators.contains(operator) ? null : entity);
        node = _emptyListMeaning(operator, on, value);
      }
      final needed = grammar.requiredMemberOf(input, field);
      if (needed != null) run.checks.add(GLRequires(_member(self), _member(path, needed)));
      _put(run, doc, key, node, _member(self));
    }
  }

  GLMongoNode _emptyListMeaning(GLFilterOperator operator, GLMongoValue on, GLMongoValue value) {
    switch (operator) {
      case GLFilterOperator.notIn:
        return GLMongoChoice(on, GLMongoChoiceTest.isEmpty, GLMongoConstant.absent, value);
      case GLFilterOperator.isIn:
      case GLFilterOperator.all:
        return GLMongoChoice(on, GLMongoChoiceTest.isEmpty, GLMongoConstant.whole(_d.matchNothingOperand), value);
      default:
        return value;
    }
  }

  void _geoComparison(_Run run, GLMongoDocument doc, GLInputDefinition input, List<GLField> path) {
    for (final field in input.fields) {
      _geo(run, doc, grammar.inputs[field.type.token]!, [...path, field]);
    }
  }

  void _geo(_Run run, GLMongoDocument doc, GLInputDefinition companion, List<GLField> path) {
    final operator = grammar.geoCompanionOperatorOf(companion)!;
    final key = _d.geoOperatorKey(operator);
    final shape = _d.geoWithinShape(operator);
    final fields = companion.fields.toList();
    GLMongoValue operand(GLField f) => GLMongoValue([...path, f], entityField: f);
    if (shape != null) {
      final value = fields.length == 1 ? operand(fields.single) : GLMongoArray([for (final f in fields) operand(f)]);
      _put(run, doc, key, GLMongoDocument({shape: value}), _member(path, fields.first));
      return;
    }
    final extras = {for (final f in fields.skip(1)) _d.geoOperandKey(f.name.token): operand(f)};
    if (grammar.isGeoJsonCompanion(companion)) {
      final inner = GLMongoDocument({_d.geometryOperator: operand(fields.first), ...extras});
      _put(run, doc, key, inner, _member(path, fields.first));
      return;
    }
    _put(run, doc, key, operand(fields.first), _member(path, fields.first));
    for (var i = 1; i < fields.length; i++) {
      _put(run, doc, _d.geoOperandKey(fields[i].name.token), operand(fields[i]), _member(path, fields[i]));
    }
  }

  GLMongoNode _gated(_Run run, GLMongoNode node) {
    for (final gate in run.gates.reversed) {
      node = GLMongoChoice(gate.on, gate.test, gate.passes ? node : GLMongoConstant.absent,
          gate.passes ? GLMongoConstant.absent : node);
    }
    return node;
  }

  void _write(_Run run, GLMongoDocument update, String operator, String key, GLMongoNode node, GLStoreMember member) {
    final operators = (update.entries.putIfAbsent(operator, () => GLMongoDocument()) as GLMongoDocument).entries;
    if (!operators.containsKey(key)) {
      final written = _gated(run, node);
      operators[key] = written;
      _collect(run, written);
    }
    run.claims.putIfAbsent(key, () => []).add(member);
  }

  void _collect(_Run run, GLMongoNode written) {
    for (final collector in run.collectors) {
      collector.add(written);
    }
  }

  void _patch(_Run run, GLMongoDocument update, GLInputDefinition input, List<GLField> path, String prefix) {
    _enter(run, input);
    final set = _d.setOperator;
    for (final field in input.fields) {
      final member = grammar.patchMemberOf(field)!;
      final entity = member.entityField;
      final self = [...path, field];
      final key = prefix + member.storedName;
      final columns = member.columnKeys;
      final nested = prefix + grammar.nestedStoredPrefixOf(entity);
      final alternative = member.alternative;
      final on = GLMongoValue(self);
      final isList = field.type.isList;
      final gates = alternative == null
          ? <_Gate>[]
          : [
              _Gate(on, isList ? GLMongoChoiceTest.holdsList : GLMongoChoiceTest.holdsObject, isList),
            ];
      run.gates.addAll(gates);
      switch (member.kind) {
        case GLPatchMemberKind.set:
          _write(run, update, set, key, GLMongoValue(self, entityField: entity), _member(self));
          break;
        case GLPatchMemberKind.replace:
          if (columns.isEmpty) {
            _write(run, update, set, key, GLMongoValue(self, entityField: entity), _member(self));
          } else {
            _replaceColumns(run, update, self, entity, nested, columns);
          }
          break;
        case GLPatchMemberKind.nested:
          if (alternative != null) {
            throw ParseException('${input.token}.${field.name.token}: a merged object cannot also take its update type here',
                info: field.name);
          }
          _patch(run, update, grammar.inputs[field.type.token]!, self, nested);
          break;
        case GLPatchMemberKind.update:
        case GLPatchMemberKind.unset:
          _updateOf(run, update, grammar.inputs[field.type.token]!, self, member, prefix, nested);
          break;
      }
      run.gates.length -= gates.length;
      if (alternative != null) {
        final gate = _Gate(on, isList ? GLMongoChoiceTest.holdsList : GLMongoChoiceTest.holdsObject, !isList);
        run.gates.add(gate);
        _updateOf(run, update, grammar.inputs[member.alternativeType!.token]!, self, alternative, prefix, nested);
        run.gates.removeLast();
      }
    }
    run.stack.removeLast();
  }

  void _replaceColumns(_Run run, GLMongoDocument update, List<GLField> self, GLField entity, String prefix,
      List<String> columns) {
    final given = GLMongoValue(self);
    for (final column in columns) {
      final value = GLMongoValue(self, entityField: entity, column: column);
      GLMongoNode whenGiven(GLMongoNode present, GLMongoNode absent) => GLMongoChoice(given, GLMongoChoiceTest.isGiven,
          GLMongoChoice(value, GLMongoChoiceTest.isGiven, present, absent), GLMongoConstant.absent);
      final key = prefix + column;
      _write(run, update, _d.setOperator, key, whenGiven(value, GLMongoConstant.absent), _member(self));
      final unset = (update.entries.putIfAbsent(_d.updateTerm(GLPatchOperator.unset).name, () => GLMongoDocument())
              as GLMongoDocument)
          .entries;
      if (!unset.containsKey(key)) {
        final written = _gated(run, whenGiven(GLMongoConstant.absent, const GLMongoConstant('')));
        unset[key] = written;
        _collect(run, written);
      }
    }
  }

  void _updateOf(_Run run, GLMongoDocument update, GLInputDefinition updateInput, List<GLField> self,
      GLPatchMember member, String prefix, String nested) {
    final keys = member.columnKeys.isEmpty
        ? [prefix + member.storedName]
        : [for (final column in member.columnKeys) nested + column];
    _update(run, update, updateInput, self, keys, member.entityField);
  }

  void _update(_Run run, GLMongoDocument update, GLInputDefinition input, List<GLField> path, List<String> keys,
      GLField? entity) {
    for (final field in input.fields) {
      final operator = grammar.patchOperatorOf(field)!;
      final self = [...path, field];
      if (operator.isElementEdit) {
        _element(run, update, keys.single, self, operator, grammar.inputs[field.type.token]!,
            grammar.optionalListUpdates.contains(input));
        continue;
      }
      if (operator == GLPatchOperator.setOnInsert && run.inElement > 0) {
        run.checks.add(GLForbidden(_member(self), 'setOnInsert cannot change an element'));
      }
      final term = _d.updateTerm(operator);
      for (final key in keys) {
        final GLMongoNode node;
        final GLStoreMember member;
        if (operator == GLPatchOperator.unset) {
          node = GLMongoChoice(GLMongoValue(self), GLMongoChoiceTest.isTrue, const GLMongoConstant(''), GLMongoConstant.absent);
          member = GLStoreMember(self, mustBeTrue: true);
        } else {
          final value = GLMongoValue(self, entityField: operator == GLPatchOperator.pop ? null : entity);
          node = term.each ? GLMongoDocument({_d.eachOperator: value}) : value;
          member = GLStoreMember(self);
        }
        _write(run, update, term.name, key, node, member);
      }
    }
  }

  void _element(_Run run, GLMongoDocument update, String key, List<GLField> self, GLPatchOperator operator,
      GLInputDefinition operand, bool optional) {
    final id = 'e${run.elements++}';
    final member = _member(self);
    run.refused.add(member);
    final GLInputDefinition patch;
    final List<GLField> patchPath;
    if (operator == GLPatchOperator.update) {
      final filterField = operand.getFieldByName('filter')!;
      final patchField = operand.getFieldByName('patch')!;
      final filter = grammar.inputs[filterField.type.token]!;
      final selector = GLMongoDocument();
      run.filters.add(selector);
      _filter(run, selector, filter, [...self, filterField], '$id.');
      run.checked.items.add(GLMongoChoice(
          GLMongoValue(self),
          GLMongoChoiceTest.isGiven,
          GLMongoNonEmpty(selector, "The element filter of '$key' is empty or matches every element: use updateAll"),
          GLMongoConstant.absent));
      patch = grammar.inputs[patchField.type.token]!;
      patchPath = [...self, patchField];
    } else {
      run.filters.add(GLMongoChoice(GLMongoValue(self), GLMongoChoiceTest.isGiven,
          GLMongoDocument({id: GLMongoDocument({_d.typeOperator: GLMongoConstant(_d.objectType)})}), GLMongoConstant.absent));
      patch = operand;
      patchPath = self;
    }
    if (optional) _requireList(run, key, self);
    run.claims.putIfAbsent(key, () => []).add(member);
    run.collectors.add([]);
    run.inElement++;
    _patch(run, update, patch, patchPath, '$key.\$[$id].');
    run.inElement--;
    run.checked.items.add(GLMongoChoice(
        GLMongoValue(self),
        GLMongoChoiceTest.isGiven,
        GLMongoNonEmpty(GLMongoArray(run.collectors.removeLast()), "The element patch of '$key' changes nothing"),
        GLMongoConstant.absent));
  }

  void _requireList(_Run run, String key, List<GLField> self) {
    GLMongoNode needs(String path) => GLMongoChoice(
        GLMongoValue(self),
        GLMongoChoiceTest.isGiven,
        GLMongoDocument({path: GLMongoDocument({_d.typeOperator: GLMongoConstant(_d.arrayType)})}),
        GLMongoConstant.absent);
    final at = key.lastIndexOf(r'.$[');
    if (at < 0) {
      run.guard.items.add(needs(key));
      return;
    }
    final end = key.indexOf(']', at);
    final identifier = key.substring(at + 3, end);
    final index = int.parse(identifier.substring(1));
    final wrapper = run.filterGuards.putIfAbsent(index, () {
      final all = GLMongoArray([run.filters[index]]);
      run.filters[index] = GLMongoDocument({_d.logicalOperator(GLFilterMemberKind.and): all});
      return all;
    });
    wrapper.items.add(needs('$identifier.${key.substring(end + 2)}'));
  }

  void _conflicts(_Run run) {
    bool within(GLStoreMember a, GLStoreMember b) {
      bool prefix(List<GLField> x, List<GLField> y) {
        if (x.length > y.length) return false;
        for (var i = 0; i < x.length; i++) {
          if (x[i] != y[i]) return false;
        }
        return true;
      }

      return prefix(a.path, b.path) || prefix(b.path, a.path);
    }

    for (final members in run.claims.values) {
      for (var i = 0; i < members.length; i++) {
        for (var j = i + 1; j < members.length; j++) {
          if (!within(members[i], members[j])) run.checks.add(GLConflicts(members[i], members[j]));
        }
      }
    }
  }
}
