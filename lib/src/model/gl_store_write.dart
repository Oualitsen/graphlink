import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_input_definition.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_filter_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_patch_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_store_extension.dart';

/// The text a store writes for one [GLStoreWrite], with a mark where the stored path goes and one where the value
/// goes. A template without a mark has nothing to put there.
class GLWriteTemplate {
  static const pathMark = '◆';
  static const valueMark = '●';

  final String text;

  const GLWriteTemplate(this.text);

  bool get hasPath => text.contains(pathMark);

  bool get hasValue => text.contains(valueMark);

  String fill({String? path, String? value}) =>
      text.replaceAll(pathMark, path ?? pathMark).replaceAll(valueMark, value ?? valueMark);

  @override
  String toString() => text;
}

enum GLWriteKind {
  equality,
  operator,
  nested,
  elementMatch,
  and,
  or,
  not,

  /// A member of a geo comparison: it adds what its companion input writes.
  geoMember,

  /// A geo operator with its operands as children.
  geo,
  geoOperand,

  set,

  /// An object kept as columns, written column by column.
  replaceColumns,

  /// A member that delegates to an update input; with [GLStoreWrite.columnKeys], once per column.
  update,
  updateOperator,
  elementEdit,
  elementEditAll,
  elementSelect,
  elementPatch,
}

/// What a write needs of its member to be done.
enum GLWriteCondition { always, notNull, isTrue, isFalse }

/// What its value is before it goes into the template.
enum GLWriteValue {
  /// As the field stores it: through its codec, element by element for a list.
  stored,

  /// Left as the member holds it (`size`, `regex`).
  plain,

  /// The `toStore` of a document.
  document,

  /// The store's value for the end of a list.
  popPosition,
  none,
}

/// How an equality and the operators of the same field are written together.
enum GLWriteMerge {
  none,

  /// Both apply.
  withOperators,

  /// The operators replace the equality, which a geometry has no use for besides.
  replacedByOperators,
}

/// How the children of a [GLStoreWrite] enter its template.
enum GLWriteCombine {
  /// The children are the writes of another input: each is its own filter or patch.
  separate,

  /// Their fragments are merged into one object.
  merge,

  /// Their values make a list; a single child is the value itself.
  list,
}

/// What one member of a filter, a patch or a comparison does to the store. It says what the write means; what the
/// store writes for it is in [template].
class GLStoreWrite {
  final GLWriteKind kind;
  final GLField? member;
  final GLField? entityField;

  /// The stored name of the member, after the prefix of the input. For a nested write, the prefix its members get.
  final String? path;
  final GLFilterOperator? filterOperator;
  final GLPatchOperator? patchOperator;
  final GLGeoFilterOperator? geoOperator;
  final GLWriteCondition condition;

  /// The member that must be given too, when this one is.
  final GLField? requiredWith;

  /// The tag the field's values are stored with, known from its field.
  final GLStoreTag? tag;

  /// The value is tagged by the caller, which knows the field: a comparison type serves every field of its type.
  final bool tagged;
  final GLWriteValue value;
  final GLWriteMerge merge;
  final GLWriteCombine combine;

  /// The member of the same input that holds the operators of this equality.
  final GLField? operatorsMember;

  /// The comparison type this equality member itself also takes, on a target with unions.
  final GLInputDefinition? operatorsInput;

  /// The update this set, nested or replace member also stands for, on a target with unions.
  final GLStoreWrite? alternative;
  final List<String> columnKeys;

  /// The input whose writes are the [children].
  final GLInputDefinition? target;
  final GLWriteTemplate? template;

  /// What a column the document lacks is written as.
  final GLWriteTemplate? absentTemplate;

  /// The filter of an element edit that reaches every element; its value mark is the identifier of the element.
  final GLWriteTemplate? elementFilter;

  /// What the store needs of an optional list before it is edited.
  final GLWriteTemplate? guard;
  final List<GLStoreWrite> Function() _children;

  GLStoreWrite(
    this.kind, {
    this.member,
    this.entityField,
    this.path,
    this.filterOperator,
    this.patchOperator,
    this.geoOperator,
    this.condition = GLWriteCondition.notNull,
    this.requiredWith,
    this.tag,
    this.tagged = false,
    this.value = GLWriteValue.stored,
    this.merge = GLWriteMerge.none,
    this.combine = GLWriteCombine.separate,
    this.operatorsMember,
    this.operatorsInput,
    this.alternative,
    this.columnKeys = const [],
    this.target,
    this.template,
    this.absentTemplate,
    this.elementFilter,
    this.guard,
    List<GLStoreWrite> Function()? children,
  }) : _children = children ?? (() => const []);

  List<GLStoreWrite> get children => _children();
}
