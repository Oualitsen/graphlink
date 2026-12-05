/// What a database behind the data layer can do.
class GLStore {
  final String name;
  final bool supportsSubscriptions;

  const GLStore(this.name, {required this.supportsSubscriptions});
}

/// Change streams could carry subscriptions, but nothing generates them yet.
const mongoStore = GLStore('MongoDB', supportsSubscriptions: false);
