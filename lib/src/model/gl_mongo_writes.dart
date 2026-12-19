import 'dart:convert';

import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_mongo_dialect.dart';
import 'package:graphlink/src/model/gl_store_write.dart';
import 'package:graphlink/src/model/gl_store_writes.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_filter_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_patch_extension.dart';

const _path = GLWriteTemplate.pathMark;
const _value = GLWriteTemplate.valueMark;

/// The templates of MongoDB: JSON documents, with the path as a key and the value left as `●`.
class GLMongoWrites extends GLStoreWrites {
  GLMongoWrites(super.grammar);

  static const _dialect = GLMongoDialect();

  @override
  String get storeName => 'MongoDB';

  GLWriteTemplate _template(Object? structure) =>
      GLWriteTemplate(jsonEncode(structure).replaceAll(RegExp('"$_value"(?!:)'), _value));

  @override
  GLWriteTemplate equality(GLField member) => _template({_path: _value});

  @override
  GLWriteTemplate filterOperator(GLField member, GLFilterOperator operator) => _template({
        _path: {_dialect.filterOperator(operator): _value}
      });

  @override
  GLWriteTemplate isNull(GLField member, bool isNull) => _template({
        _path: {_dialect.isNullKey: _dialect.isNullCondition(isNull)}
      });

  @override
  GLWriteTemplate elementMatch(GLField member) => _template({
        _path: {_dialect.elementMatch: _value}
      });

  @override
  GLWriteTemplate logical(GLField member, GLFilterMemberKind kind) {
    final name = _dialect.logicalOperator(kind);
    return _template({name: kind == GLFilterMemberKind.not ? [_value] : _value});
  }

  @override
  GLWriteTemplate geoWrapper(GLField member, GLGeoFilterOperator operator, {required bool geoJson}) {
    final key = _dialect.geoOperatorKey(operator);
    final shape = _dialect.geoWithinShape(operator);
    if (shape != null) {
      return _template({
        _path: {key: {shape: _value}}
      });
    }
    if (geoJson) {
      return _template({
        _path: {key: _value}
      });
    }
    return _template({_path: _value});
  }

  @override
  GLWriteCombine geoCombine(GLGeoFilterOperator operator, {required bool geoJson, required int operands}) {
    if (_dialect.geoWithinShape(operator) == null) return GLWriteCombine.merge;
    return GLWriteCombine.list;
  }

  @override
  GLWriteTemplate geoOperand(GLField member, GLGeoFilterOperator operator,
      {required bool geoJson, required bool first}) {
    if (_dialect.geoWithinShape(operator) != null) return const GLWriteTemplate(_value);
    if (first) {
      return _template({geoJson ? r'$geometry' : _dialect.geoOperatorKey(operator): _value});
    }
    return _template({'\$${member.name.token}': _value});
  }

  @override
  GLWriteTemplate set(GLField member) => _template({
        _dialect.setOperator: {_path: _value}
      });

  @override
  GLWriteTemplate updateOperator(GLField member, GLPatchOperator operator) {
    final term = _dialect.updateTerm(operator);
    final operand = operator == GLPatchOperator.unset ? '' : (term.each ? {r'$each': _value} : _value);
    return _template({
      term.name: {_path: operand}
    });
  }

  @override
  GLWriteTemplate elementPath(GLField member) => const GLWriteTemplate('$_path.\$[$_value].');

  @override
  GLWriteTemplate elementFilterOfAll(GLField member) => _template({
        _value: {r'$type': 'object'}
      });

  @override
  GLWriteTemplate optionalListGuard(GLField member) => _template({
        _path: {r'$type': 'array'}
      });
}
