import 'package:graphlink/src/parser_extensions/gl_grammar_data_projection_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_filter_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_patch_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_resolved_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_sort_extension.dart';

/// The key of a node of a command template that is filled at runtime: `{"$gl": "filter"}`. A slot bound to null removes
/// its key, and a parent left empty with it.
const glSlotKey = r'$gl';

/// Set on a slot in an expression place: the binder hands its value over as `{"$literal": value}`.
const glLiteralKey = r'$glLiteral';

const glFilterSlot = 'filter';
const glKeysSlot = 'keys';
const glPatchSlot = 'patch';
const glDocumentSlot = 'document';
const glDocumentsSlot = 'documents';

/// One filter per element edit of a patch, built with it.
const glArrayFiltersSlot = 'arrayFilters';
const glSortSlot = 'options.sort';
const glLimitSlot = 'options.limit';
const glSkipSlot = 'options.skip';
const glTimeZoneSlot = 'options.timezone';

/// The filter of an aggregation's result, applied after the grouping.
const glHavingSlot = 'having';

/// The sort of an aggregation, as the pairs of `options.sort` made into a document.
const glSortDocumentSlot = 'sortDocument';

/// The limit of a single-result read: 1 when a sort says which match is meant, else 2 so that a second match is seen.
const glMatchLimitSlot = 'matchLimit';

Map<String, Object> glSlot(String path) => {glSlotKey: path};

/// How a patch operator is written: its name, and whether its operand is a list applied element by element.
class GLUpdateTerm {
  final String name;
  final bool each;

  const GLUpdateTerm(this.name, {this.each = false});
}

/// Turns a data operation into the command of one database, with slots for what is only known at runtime, and names
/// what the filters, patches and sorts built at runtime are written with. It knows nothing about the languages that
/// print them.
abstract class GLStoreDialect {
  const GLStoreDialect();

  Map<String, Object> command(GLDataProjection projection);

  Map<String, Object> relationCommand(GLRelationQuery query);

  String filterOperator(GLFilterOperator operator);

  /// The top-level key a geospatial operator writes under (`$near`, `$geoWithin`, …).
  String geoOperatorKey(GLGeoFilterOperator operator);

  /// The shape a nested geo operator wraps its operand in (`$box`, `$polygon`, `$center`, `$geometry`); null when
  /// the operator is flat (`$near`).
  String? geoWithinShape(GLGeoFilterOperator operator);

  /// `isNull` gets a key of its own so it never replaces `eq` or `ne` on the same field.
  String get isNullKey;

  /// What `isNull: true` and `isNull: false` write under [isNullKey].
  Map<String, Object?> isNullCondition(bool isNull);

  /// The name of `and`, `or` or `not`.
  String logicalOperator(GLFilterMemberKind kind);

  /// Wraps a filter that one element of a list must match entirely.
  String get elementMatch;

  /// The name of a patch member that sets its field.
  String get setOperator;

  GLUpdateTerm updateTerm(GLPatchOperator operator);

  Object popValue(GLPopPosition position);

  Object sortDirection(GLSortOrder order);
}
