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

  /// Deterministically picks word indices to blank for a verse at level 0..5.
  /// Level 0 = 0% (full text), Level 1 = 20%, ..., Level 5 = 100%.
  static Set<int> pickBlankIndices(
    List<String> words,
    int level, {
    int seedOffset = 0,
  }) {
    final clamped = level.clamp(0, 5);
    if (clamped <= 0) return {};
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

  static const List<String> _choseongList = [
    'ㄱ', 'ㄲ', 'ㄴ', 'ㄷ', 'ㄸ', 'ㄹ', 'ㅁ', 'ㅂ', 'ㅃ',
    'ㅅ', 'ㅆ', 'ㅇ', 'ㅈ', 'ㅉ', 'ㅊ', 'ㅋ', 'ㅌ', 'ㅍ', 'ㅎ',
  ];

  /// Converts Hangul syllables in [word] into their initial consonants (초성)
  /// while preserving punctuation and non-Hangul characters.
  static String extractChoseong(String word) {
    final buf = StringBuffer();
    for (final rune in word.runes) {
      if (rune >= 0xAC00 && rune <= 0xD7A3) {
        final idx = (rune - 0xAC00) ~/ 588;
        buf.write(_choseongList[idx]);
      } else if ((rune >= 0x41 && rune <= 0x5A) ||
          (rune >= 0x61 && rune <= 0x7A) ||
          (rune >= 0x30 && rune <= 0x39)) {
        buf.write('_');
      } else {
        buf.writeCharCode(rune);
      }
    }
    return buf.toString();
  }
}
