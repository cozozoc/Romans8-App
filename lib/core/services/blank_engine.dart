import 'dart:math';

class BlankEngine {
  static List<String> splitWords(String text) {
    return text
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim()
        .split(' ')
        .where((w) => w.isNotEmpty)
        .toList();
  }

  /// Deterministically picks word indices to blank for a verse at level 1..5.
  /// Level 1 = 20%, Level 2 = 40%, Level 3 = 60%, Level 4 = 80%, Level 5 = 100%.
  static Set<int> pickBlankIndices(
    List<String> words,
    int level, {
    int seedOffset = 0,
  }) {
    final clamped = level.clamp(1, 5);
    final eligible = <int>[];
    for (int i = 0; i < words.length; i++) {
      if (words[i] != '/') eligible.add(i);
    }
    if (eligible.isEmpty) return {};
    if (clamped >= 5) return eligible.toSet();

    final ratio = clamped * 0.2;
    final targetCount = max(1, (eligible.length * ratio).round());
    final rng = Random(eligible.length * 997 + clamped * 31 + seedOffset * 13);
    final shuffled = List<int>.from(eligible)..shuffle(rng);
    return shuffled.take(targetCount).toSet();
  }
}
