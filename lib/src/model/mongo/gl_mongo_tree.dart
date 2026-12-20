import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_input_definition.dart';
import 'package:graphlink/src/model/gl_store_tree.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_patch_extension.dart';

/// The stored path of the member that holds the input of a standalone `update` or `edit` tree: the caller knows it.
const glMongoOwnPath = '◆';

/// A node of the document MongoDB is sent. Absent values, then empty documents and arrays, are pruned at runtime.
abstract class GLMongoNode {
  const GLMongoNode();
}

/// Ordered key to node.
class GLMongoDocument extends GLMongoNode {
  final Map<String, GLMongoNode> entries;

  GLMongoDocument([Map<String, GLMongoNode>? entries]) : entries = entries ?? {};
}

class GLMongoArray extends GLMongoNode {
  final List<GLMongoNode> items;

  GLMongoArray([List<GLMongoNode>? items]) : items = items ?? [];
}

/// What a member holds, read by [path] from the root input. [entityField] says how it is stored (its tag and codec);
/// null for a value left as given (`size`, `regex`) or tagged by the caller. [column] reads one key of the stored
/// document the member holds.
class GLMongoValue extends GLMongoNode {
  final List<GLField> path;
  final GLField? entityField;
  final String? column;

  const GLMongoValue(this.path, {this.entityField, this.column});

  String get name => path.map((f) => f.name.token).join('.');
}

/// A fixed value. [explicitNull] is a null that pruning keeps (`{"$ne": null}`). [whole] is a value pruning leaves
/// as it is, though it holds an empty list.
class GLMongoConstant extends GLMongoNode {
  final Object? value;
  final bool explicitNull;
  final bool whole;

  const GLMongoConstant(this.value)
      : explicitNull = false,
        whole = false;

  const GLMongoConstant.whole(this.value)
      : explicitNull = false,
        whole = true;

  const GLMongoConstant.explicitNull()
      : value = null,
        explicitNull = true,
        whole = true;

  static const absent = GLMongoConstant(null);
}

/// What [GLMongoChoice] tests in its member.
enum GLMongoChoiceTest {
  /// A boolean: true and false choose, null is absent.
  isTrue,

  /// Given (non-null) or not.
  isGiven,

  /// On a target with unions, the member holds an object (the filter or update type) and not a value.
  holdsObject,

  /// On a target with unions, the member holds a list.
  holdsList,

  /// The member is a list with no element; null is absent.
  isEmpty,
}

class GLMongoChoice extends GLMongoNode {
  final GLMongoValue on;
  final GLMongoChoiceTest test;
  final GLMongoNode whenTrue;
  final GLMongoNode whenFalse;

  const GLMongoChoice(this.on, this.test, this.whenTrue, this.whenFalse);
}

/// What pruning does with an element of [GLMongoEach] that writes nothing.
enum GLEmptyItem {
  /// The element is left out (`and`).
  dropItem,

  /// The node that holds the elements is left out: an empty alternative makes the whole `or` match everything.
  dropNode,

  /// The element stays as an empty document (`not`: matches nothing).
  keep,
}

/// The elements of the list member [on], each written with the tree of [input] under the key [prefix]. [single] for a
/// member holding one element (`not`).
class GLMongoEach extends GLMongoNode {
  final List<GLField> on;
  final GLInputDefinition input;
  final String prefix;
  final bool single;
  final GLEmptyItem ifEmptyItem;

  const GLMongoEach(this.on, this.input, this.prefix, {required this.single, required this.ifEmptyItem});
}

/// After pruning, [child] must not be empty: the call fails with [message]. Its value is the pruned child.
class GLMongoNonEmpty extends GLMongoNode {
  final GLMongoNode child;
  final String message;

  const GLMongoNonEmpty(this.child, this.message);
}

/// The document of a filter, a comparison or an update; for a patch, [root] is the update and the tree has the
/// [arrayFilters] and the [guard] too.
class GLMongoTree extends GLStoreTree {
  final GLDataInputKind kind;
  final GLMongoNode root;

  /// One filter per element edit, by their identifiers `e0`, `e1`, … in the order of the tree.
  final GLMongoArray? arrayFilters;

  /// What the filter of the command must also hold: the optional lists the patch edits.
  final GLMongoArray? guard;

  /// Nodes the call evaluates only to refuse an empty child: they share their children with the parts that are sent.
  final GLMongoArray? checked;

  GLMongoTree(super.input, super.checks, this.kind, this.root, {this.arrayFilters, this.guard, this.checked});
}
