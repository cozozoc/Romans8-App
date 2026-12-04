import '../models/bible_book.dart';

class SyllableTiming {
  final String char;
  final double startMs;
  final double endMs;

  const SyllableTiming({
    required this.char,
    required this.startMs,
    required this.endMs,
  });
}

class WordTiming {
  final int wordIdx;
  final String text;
  final bool isSep;
  final double startMs;
  final double endMs;
  final List<SyllableTiming> syllables;

  const WordTiming({
    required this.wordIdx,
    required this.text,
    required this.isSep,
    required this.startMs,
    required this.endMs,
    required this.syllables,
  });
}

class VerseSchedule {
  final int verseNum;
  final String label;
  final String text;
  final double startMs;
  final double endMs;
  final List<WordTiming> words;

  const VerseSchedule({
    required this.verseNum,
    required this.label,
    required this.text,
    required this.startMs,
    required this.endMs,
    required this.words,
  });

  double get durationMs => endMs - startMs;
}

class TimedKaraokeSchedule {
  final double totalDurationMs;
  final List<VerseSchedule> verses;

  const TimedKaraokeSchedule({
    required this.totalDurationMs,
    required this.verses,
  });
}

class VerseGradeResult {
  final VerseEntry verse;
  final double accuracy; // 0.0 .. 1.0
  final bool passed;
  final int matchedWords;
  final int totalWords;

  const VerseGradeResult({
    required this.verse,
    required this.accuracy,
    required this.passed,
    required this.matchedWords,
    required this.totalWords,
  });
}

class PassageGradeReport {
  final List<VerseGradeResult> results;
  final double overallAccuracy;
  final int passedCount;
  final int elapsedSeconds;
  final String spokenTranscript;

  const PassageGradeReport({
    required this.results,
    required this.overallAccuracy,
    required this.passedCount,
    required this.elapsedSeconds,
    required this.spokenTranscript,
  });
}

class KaraokeEngine {
  static String normalizeKorean(String s) {
    return s.replaceAll(RegExp(r'[^가-힣a-zA-Z0-9]'), '').toLowerCase();
  }

  static int countSyllables(String text) {
    final norm = normalizeKorean(text);
    return norm.isEmpty ? 1 : norm.length;
  }

  /// Distributes `totalDurationMs` proportionally across every syllable of every verse.
  static TimedKaraokeSchedule buildSchedule(
    List<VerseEntry> verses,
    double totalDurationMs,
  ) {
    if (verses.isEmpty) {
      return TimedKaraokeSchedule(totalDurationMs: totalDurationMs, verses: const []);
    }
    final verseWeights = verses.map((v) => countSyllables(v.text)).toList();
    final totalWeight = verseWeights.fold<int>(0, (a, b) => a + b);
    final safeTotal = totalWeight > 0 ? totalWeight : 1;

    final scheduled = <VerseSchedule>[];
    double cursorMs = 0;

    for (int vi = 0; vi < verses.length; vi++) {
      final v = verses[vi];
      final vDur = totalDurationMs * (verseWeights[vi] / safeTotal);
      final vStart = cursorMs;
      final vEnd = vi == verses.length - 1 ? totalDurationMs : cursorMs + vDur;

      final rawWords = v.text
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim()
          .split(' ')
          .where((w) => w.isNotEmpty)
          .toList();

      final wordWeights = rawWords.map((w) => w == '/' ? 0 : countSyllables(w)).toList();
      final vWordWeightSum = wordWeights.fold<int>(0, (a, b) => a + b);
      final safeVWeight = vWordWeightSum > 0 ? vWordWeightSum : 1;

      final wordTimings = <WordTiming>[];
      double wCursor = vStart;

      for (int wi = 0; wi < rawWords.length; wi++) {
        final w = rawWords[wi];
        if (w == '/') {
          wordTimings.add(WordTiming(
            wordIdx: wi,
            text: w,
            isSep: true,
            startMs: wCursor,
            endMs: wCursor,
            syllables: const [],
          ));
          continue;
        }
        final wDur = (vEnd - vStart) * (wordWeights[wi] / safeVWeight);
        final wStart = wCursor;
        final wEnd = wCursor + wDur;

        final chars = w.split('');
        final step = chars.isEmpty ? wDur : wDur / chars.length;
        final syls = <SyllableTiming>[];
        for (int ci = 0; ci < chars.length; ci++) {
          syls.add(SyllableTiming(
            char: chars[ci],
            startMs: wStart + ci * step,
            endMs: wStart + (ci + 1) * step,
          ));
        }

        wordTimings.add(WordTiming(
          wordIdx: wi,
          text: w,
          isSep: false,
          startMs: wStart,
          endMs: wEnd,
          syllables: syls,
        ));
        wCursor = wEnd;
      }

      scheduled.add(VerseSchedule(
        verseNum: v.verseNum,
        label: v.label,
        text: v.text,
        startMs: vStart,
        endMs: vEnd,
        words: wordTimings,
      ));
      cursorMs = vEnd;
    }

    return TimedKaraokeSchedule(
      totalDurationMs: totalDurationMs,
      verses: scheduled,
    );
  }

  /// Aligns a continuous spoken transcript across all verses in order and grades each verse.
  static PassageGradeReport gradePassage(
    List<VerseEntry> verses,
    String spokenTranscript, {
    required int elapsedSeconds,
  }) {
    final cleanSpoken = normalizeKorean(spokenTranscript);
    final results = <VerseGradeResult>[];
    int cursor = 0;
    int totalMatched = 0;
    int totalWordsAll = 0;
    int passedCount = 0;

    for (final v in verses) {
      final words = v.text
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim()
          .split(' ')
          .where((w) => w.isNotEmpty && w != '/')
          .toList();
      int matched = 0;

      for (final w in words) {
        final nw = normalizeKorean(w);
        if (nw.isEmpty) continue;
        final searchWindowEnd = (cursor + 120).clamp(cursor, cleanSpoken.length);
        final slice = cleanSpoken.substring(cursor, searchWindowEnd);

        int foundIdx = slice.indexOf(nw);
        int advanceBy = nw.length;
        if (foundIdx == -1 && nw.length >= 3) {
          final prefix = nw.substring(0, nw.length - 1);
          foundIdx = slice.indexOf(prefix);
          advanceBy = prefix.length;
        }
        if (foundIdx != -1) {
          matched++;
          cursor = cursor + foundIdx + advanceBy;
        }
      }

      final acc = words.isEmpty ? 1.0 : matched / words.length;
      final passed = acc >= 0.72;
      if (passed) passedCount++;
      totalMatched += matched;
      totalWordsAll += words.length;

      results.add(VerseGradeResult(
        verse: v,
        accuracy: acc,
        passed: passed,
        matchedWords: matched,
        totalWords: words.length,
      ));
    }

    final overall = totalWordsAll == 0 ? 0.0 : totalMatched / totalWordsAll;
    return PassageGradeReport(
      results: results,
      overallAccuracy: overall,
      passedCount: passedCount,
      elapsedSeconds: elapsedSeconds,
      spokenTranscript: spokenTranscript,
    );
  }
}
