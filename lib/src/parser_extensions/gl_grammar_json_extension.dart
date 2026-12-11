import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/model/built_in_dirctive_definitions.dart';
import 'package:graphlink/src/model/gl_input_definition.dart';
import 'package:graphlink/src/model/gl_interface_definition.dart';
import 'package:graphlink/src/model/gl_token.dart';
import 'package:graphlink/src/model/gl_directives_mixin.dart';
import 'package:graphlink/src/model/gl_token_with_fields.dart';
import 'package:graphlink/src/model/gl_type_definition.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/serializers/code_generation_mode.dart';

/// Which of `toJson` / `fromJson` a generated class gets.
class GLJsonMethods {
  final bool to;
  final bool from;

  const GLJsonMethods({required this.to, required this.from});

  static const both = GLJsonMethods(to: true, from: true);
}

enum _Direction { to, from }

extension GLGrammarJsonExtension on GLParser {
  /// What a type, input or interface sends and receives decides its methods: a client reads types and writes inputs,
  /// a server the other way round, and the data layer needs neither. `@glJson` forces or drops one of them, and what a
  /// class with a method calls gets that method too. Enums and anything unknown keep both.
  void validateJsonMethods() {
    jsonMethodsTable = null;
    _jsonMethods();
  }

  GLJsonMethods jsonMethodsOf(GLToken def) => _jsonMethods()[def.token] ?? GLJsonMethods.both;

  Map<String, GLJsonMethods> _jsonMethods() {
    final elements = _jsonElements();
    final signature = Object.hash(elements.length, types.length, inputs.length, interfaces.length, projectedTypes.length, mode, storeSerialization);
    final cached = jsonMethodsTable;
    if (cached != null && jsonMethodsSignature == signature) return cached;
    jsonMethodsSignature = signature;
    return jsonMethodsTable = _resolveJsonMethods(elements);
  }

  Map<String, GLTokenWithFields> _jsonElements() => {
        for (final e in <GLTokenWithFields>[
          ...types.values,
          ...errorTypeDefinitions,
          ...projectedTypes.values,
          ...interfaces.values,
          ...projectedInterfaces.values,
          ...inputs.values,
        ])
          e.token: e,
      };

  Map<String, GLJsonMethods> _resolveJsonMethods(Map<String, GLTokenWithFields> elements) {
    final edges = _jsonEdges(elements);
    final to = _closure(elements, edges, _Direction.to);
    final from = _closure(elements, edges, _Direction.from);
    return {
      for (final name in elements.keys) name: GLJsonMethods(to: to.contains(name), from: from.contains(name)),
    };
  }

  bool? _explicit(GLTokenWithFields def, _Direction direction) {
    final directive = def is GLDirectivesMixin ? (def as GLDirectivesMixin).getDirectiveByName(glJson) : null;
    final arg = directive?.getArgValue(direction == _Direction.to ? glJsonToArg : glJsonFromArg);
    return arg is bool ? arg : null;
  }

  bool _defaultFor(GLTokenWithFields def, _Direction direction) {
    if (def is GLDirectivesMixin && (def as GLDirectivesMixin).hasDirective(glInternal)) return true;
    if (storeSerialization) return false;
    final writes = mode == CodeGenerationMode.client ? def is GLInputDefinition : def is! GLInputDefinition;
    return direction == _Direction.to ? writes : !writes;
  }

  // A server rebuilds the type a schema mapping reads from its wire map.
  Iterable<String> _mappingSources(Map<String, GLTokenWithFields> elements, _Direction direction) sync* {
    if (mode != CodeGenerationMode.server || direction != _Direction.from) return;
    for (final def in elements.values.whereType<GLTypeDefinition>()) {
      if (getAllMappingsByType(def.token).isEmpty) continue;
      yield def.token;
      final mapped = def.mappedToType;
      if (mapped != null && elements.containsKey(mapped.token)) yield mapped.token;
    }
  }

  Map<String, Set<String>> _jsonEdges(Map<String, GLTokenWithFields> elements) {
    final edges = <String, Set<String>>{for (final name in elements.keys) name: {}};
    void link(String a, String b) {
      if (elements.containsKey(a) && elements.containsKey(b)) edges[a]!.add(b);
    }

    for (final def in elements.values) {
      for (final field in def.fields) {
        link(def.token, field.type.firstType.token);
      }
      if (def is GLTypeDefinition) {
        for (final name in def.interfaceNames) {
          link(def.token, name.token);
          link(name.token, def.token);
        }
      }
      if (def is GLInterfaceDefinition) {
        for (final impl in def.implementations) {
          link(def.token, impl.token);
          link(impl.token, def.token);
        }
      }
    }
    return edges;
  }

  Set<String> _closure(Map<String, GLTokenWithFields> elements, Map<String, Set<String>> edges, _Direction direction) {
    final wanted = <String>{};
    final pending = <String>[];
    for (final def in elements.values) {
      if (_explicit(def, direction) ?? _defaultFor(def, direction)) {
        wanted.add(def.token);
        pending.add(def.token);
      }
    }
    for (final name in _mappingSources(elements, direction)) {
      if (_explicit(elements[name]!, direction) == false) continue;
      if (wanted.add(name)) pending.add(name);
    }
    while (pending.isNotEmpty) {
      final from = pending.removeLast();
      for (final next in edges[from]!) {
        if (wanted.contains(next)) continue;
        if (_explicit(elements[next]!, direction) == false) {
          final method = direction == _Direction.to ? 'toJson' : 'fromJson';
          throw ParseException('$next: $glJson drops $method but $from needs it: it reads or implements $next',
              info: elements[next]!.tokenInfo);
        }
        wanted.add(next);
        pending.add(next);
      }
    }
    return wanted;
  }
}
