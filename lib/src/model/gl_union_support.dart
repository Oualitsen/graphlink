/// What the target tells apart at runtime in one member that holds either a value or its filter / update type.
class GLUnionSupport {
  final bool Function(String scalar) mergesScalar;
  final bool mergesEnums;
  final bool mergesLists;
  final bool mergesObjects;

  const GLUnionSupport._(
      {required this.mergesScalar, this.mergesEnums = false, this.mergesLists = false, this.mergesObjects = false});

  static const none = GLUnionSupport._(mergesScalar: _never);

  static const any = GLUnionSupport._(mergesScalar: _always, mergesEnums: true, mergesLists: true, mergesObjects: true);

  /// For a target that only tells an object from a primitive or an array.
  const GLUnionSupport.primitives(bool Function(String scalar) isPrimitive)
      : this._(mergesScalar: isPrimitive, mergesEnums: true, mergesLists: true);

  static bool _never(String _) => false;

  static bool _always(String _) => true;
}
