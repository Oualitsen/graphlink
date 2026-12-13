class HelpOption {
  final String key;
  final String type;
  final String? defaultValue;
  final String description;
  final List<String> values;
  final bool required;

  const HelpOption(
    this.key,
    this.type,
    this.description, {
    this.defaultValue,
    this.values = const [],
    this.required = false,
  });

  static HelpOption flag(String key, String description, bool defaultValue) =>
      HelpOption(key, 'bool', description, defaultValue: '$defaultValue');

  static HelpOption choice(String key, List<Enum> values, Enum? defaultValue, String description,
          {String? defaultText}) =>
      HelpOption(key, 'string', description,
          values: [for (final v in values) v.name], defaultValue: defaultText ?? defaultValue?.name);
}

class HelpTopic {
  final String name;
  final List<String> aliases;
  final String title;
  final String summary;
  final String? configPath;
  final List<HelpOption> options;
  final Map<String, Object?>? example;
  final List<String> notes;
  final List<String> rules;
  final String? docs;
  final List<HelpTopic> children;

  const HelpTopic({
    required this.name,
    this.aliases = const [],
    required this.title,
    required this.summary,
    this.configPath,
    this.options = const [],
    this.example,
    this.notes = const [],
    this.rules = const [],
    this.docs,
    this.children = const [],
  });

  bool matches(String word) {
    final wanted = _normalize(word);
    return _normalize(name) == wanted || aliases.any((a) => _normalize(a) == wanted);
  }

  HelpTopic? child(String word) {
    for (final c in children) {
      if (c.matches(word)) return c;
    }
    return null;
  }

  static String _normalize(String word) => word.toLowerCase().replaceAll(RegExp(r'[-_ ]'), '');
}
