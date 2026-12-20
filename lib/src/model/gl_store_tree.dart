import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_input_definition.dart';

/// A member of a filter or patch, reached through its nested inputs from the root input of a tree.
class GLStoreMember {
  final List<GLField> path;

  /// Filled means true: an `unset` member that is false writes nothing.
  final bool mustBeTrue;

  const GLStoreMember(this.path, {this.mustBeTrue = false});

  String get name => path.map((f) => f.name.token).join('.');

  @override
  String toString() => name;
}

/// What the members given to an input must satisfy. It depends only on which members are filled, whatever the store.
abstract class GLStoreCheck {
  const GLStoreCheck();

  String get message;
}

/// [member] needs [needed] too.
class GLRequires extends GLStoreCheck {
  final GLStoreMember member;
  final GLStoreMember needed;

  const GLRequires(this.member, this.needed);

  @override
  String get message => '$member needs $needed';
}

/// [first] and [second] write the same path.
class GLConflicts extends GLStoreCheck {
  final GLStoreMember first;
  final GLStoreMember second;

  const GLConflicts(this.first, this.second);

  @override
  String get message => '$first and $second write the same path';
}

/// [member] cannot be given at all.
class GLForbidden extends GLStoreCheck {
  final GLStoreMember member;
  final String reason;

  const GLForbidden(this.member, this.reason);

  @override
  String get message => '$member: $reason';
}

/// None of [members] can be given in an upsert, which may insert.
class GLRefusedInUpsert extends GLStoreCheck {
  final List<GLStoreMember> members;

  const GLRefusedInUpsert(this.members);

  @override
  String get message => 'an element edit cannot be inserted: ${members.join(', ')}';
}

/// The root of what a store writes for one filter, patch or generated type, with the checks on its members.
abstract class GLStoreTree {
  final GLInputDefinition input;
  final List<GLStoreCheck> checks;

  GLStoreTree(this.input, List<GLStoreCheck> checks) : checks = List.unmodifiable(checks);
}

/// Builds the tree of a store from the IR, with every decision made. A serializer only prints it.
abstract class GLStoreTreeBuilder<T extends GLStoreTree> {
  T treeOf(GLInputDefinition input);
}
