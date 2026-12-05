import 'package:graphlink/src/parser_extensions/gl_grammar_data_projection_extension.dart';

/// The key of a node of a command template that is filled at runtime: `{"$gl": "filter"}`. A slot bound to null removes
/// its key, and a parent left empty with it.
const glSlotKey = r'$gl';

const glFilterSlot = 'filter';
const glPatchSlot = 'patch';
const glDocumentSlot = 'document';
const glDocumentsSlot = 'documents';
const glSortSlot = 'options.sort';
const glLimitSlot = 'options.limit';
const glSkipSlot = 'options.skip';

/// The limit of a single-result read: 1 when a sort says which match is meant, else 2 so that a second match is seen.
const glMatchLimitSlot = 'matchLimit';

Map<String, Object> glSlot(String path) => {glSlotKey: path};

/// Turns a data operation into the command of one database, with slots for what is only known at runtime. It knows
/// nothing about the languages that print the command.
abstract class GLStoreDialect {
  const GLStoreDialect();

  Map<String, Object> command(GLDataProjection projection);
}
