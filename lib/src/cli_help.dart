import 'package:graphlink/src/help/help_catalog.dart';
import 'package:graphlink/src/help/help_renderer.dart';
import 'package:graphlink/src/help/help_topic.dart';

class HelpResult {
  final String text;
  final bool found;

  const HelpResult(this.text, {required this.found});
}

/// Resolves [words] (`client java`, `server express`, `mongo`) in the help catalog and renders the topic.
/// [ai] picks the compact form written for AI agents.
HelpResult buildHelp(List<String> words, {required bool ai, required String flagUsage}) {
  var topic = buildHelpCatalog();
  final path = <String>[];
  for (final word in words) {
    final next = topic.child(word);
    if (next == null) {
      final known = topic.children.map((c) => c.name).join(', ');
      final where = path.isEmpty ? 'glink' : 'glink ${path.join(' ')}';
      final flag = ai ? '-aih' : '-h';
      return HelpResult("Unknown help topic '$word' under '$where'. Topics: $known.\nTry: glink $flag ${path.join(' ')}\n", found: false);
    }
    topic = next;
    path.add(next.name);
  }
  final text = ai ? renderAiHelp(topic, path) : renderHumanHelp(topic, path, flagUsage: flagUsage);
  return HelpResult(text, found: true);
}
