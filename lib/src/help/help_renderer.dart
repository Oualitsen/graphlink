import 'dart:convert';

import 'package:graphlink/src/help/help_topic.dart';

const _indent = '  ';
const _wrapWidth = 78;

String renderHumanHelp(HelpTopic topic, List<String> path, {required String flagUsage}) {
  final out = StringBuffer();
  final command = ['glink', ...path].join(' ');
  final isRoot = path.isEmpty;
  out.writeln(isRoot ? '${topic.title} - ${topic.summary}' : topic.title);
  if (!isRoot) out.writeln(topic.summary);
  out.writeln();
  if (isRoot) {
    out.writeln('Usage: glink [-c <config>] [-w] [options]');
    out.writeln();
    out.writeln('Options:');
    out.writeln(flagUsage);
    out.writeln();
    out.writeln('AI agent? Run `glink -aih` instead: the same reference, written for agents.');
    out.writeln();
  }
  if (topic.children.isNotEmpty) {
    out.writeln(isRoot ? 'Help by topic:' : 'More help:');
    final width = topic.children.map((c) => c.name.length).reduce((a, b) => a > b ? a : b);
    for (final child in topic.children) {
      out.writeln('$_indent$command ${child.name.padRight(width)}  ${child.title}');
    }
    out.writeln();
  }
  if (topic.configPath != null) {
    out.writeln('Config key: ${topic.configPath}');
    out.writeln();
  }
  if (topic.options.isNotEmpty) {
    out.writeln(isRoot ? 'Top-level options:' : 'Options (* required):');
    for (final option in topic.options) {
      final name = '${option.key}${option.required ? '*' : ''}';
      final values = option.values.isEmpty ? '' : '  one of: ${option.values.join(' | ')}';
      final fallback = option.defaultValue == null ? '' : '  (default ${option.defaultValue})';
      out.writeln('$_indent$name  ${option.type}$values$fallback');
      for (final line in _wrap(option.description, _wrapWidth - _indent.length * 3)) {
        out.writeln('$_indent$_indent$_indent$line');
      }
    }
    out.writeln();
  }
  if (topic.example != null) {
    out.writeln('Example glink.json:');
    out.writeln(_json(topic.example!).split('\n').map((l) => '$_indent$l').join('\n'));
    out.writeln();
  }
  final advice = [...topic.rules, ...topic.notes];
  if (advice.isNotEmpty) {
    out.writeln('Good to know:');
    for (final line in advice) {
      final wrapped = _wrap(line, _wrapWidth - 4);
      out.writeln('$_indent- ${wrapped.first}');
      for (final rest in wrapped.skip(1)) {
        out.writeln('$_indent  $rest');
      }
    }
    out.writeln();
  }
  if (topic.docs != null) out.writeln('Docs: ${topic.docs}');
  if (!isRoot) out.writeln('AI agent? `glink -aih ${path.join(' ')}`');
  return out.toString();
}

String renderAiHelp(HelpTopic topic, List<String> path) {
  final out = StringBuffer();
  final command = ['glink', ...path].join(' ');
  final isRoot = path.isEmpty;
  out.writeln('# $command');
  out.writeln('topic: ${topic.title}');
  out.writeln('what: ${topic.summary}');
  if (topic.configPath != null) out.writeln('config-key: ${topic.configPath}');
  if (isRoot) {
    out.writeln('run: glink -c glink.json   (regenerates; -w watches the schema; without -c the nearest glink.json|yaml|yml is used)');
    out.writeln('flags: -c <config>, -w, --debounce <ms>, --print-directives, -v, -h [topic...], -aih [topic...]');
    out.writeln('human help: glink -h [topic...]');
  }
  if (topic.children.isNotEmpty) {
    out.writeln();
    out.writeln('topics:');
    for (final child in topic.children) {
      out.writeln('- $command -aih ${child.name}: ${child.title}');
    }
  }
  if (topic.options.isNotEmpty) {
    out.writeln();
    out.writeln('options:');
    for (final option in topic.options) {
      final facts = [
        option.type,
        if (option.required) 'required',
        if (option.defaultValue != null) 'default ${option.defaultValue}',
        if (option.values.isNotEmpty) 'one of ${option.values.join('|')}',
      ].join(', ');
      out.writeln('- ${option.key} ($facts): ${option.description}');
    }
  }
  if (topic.example != null) {
    out.writeln();
    out.writeln('example glink.json:');
    out.writeln(_json(topic.example!));
  }
  if (topic.rules.isNotEmpty) {
    out.writeln();
    out.writeln('rules:');
    for (final rule in topic.rules) {
      out.writeln('- $rule');
    }
  }
  if (topic.notes.isNotEmpty) {
    out.writeln();
    out.writeln('notes:');
    for (final note in topic.notes) {
      out.writeln('- $note');
    }
  }
  out.writeln();
  if (topic.docs != null) out.writeln('docs: ${topic.docs}');
  out.writeln('docs for LLMs: https://graphlink.dev/llms.txt (index), https://graphlink.dev/llms-full.txt (everything)');
  return out.toString();
}

String _json(Map<String, Object?> value) => const JsonEncoder.withIndent('  ').convert(value);

List<String> _wrap(String text, int width) {
  final lines = <String>[];
  var line = '';
  for (final word in text.split(RegExp(r'\s+'))) {
    if (line.isNotEmpty && line.length + 1 + word.length > width) {
      lines.add(line);
      line = word;
    } else {
      line = line.isEmpty ? word : '$line $word';
    }
  }
  if (line.isNotEmpty) lines.add(line);
  return lines;
}
