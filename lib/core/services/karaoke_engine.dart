import 'dart:math';
import '../models/bible_book.dart';
import 'blank_engine.dart';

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
  final List<String> wordTokens;
  final Set<int> matchedWordIndices;

  const VerseGradeResult({
    required this.verse,
    required this.accuracy,
    required this.passed,
    required this.matchedWords,
    required this.totalWords,
    this.wordTokens = const [],
    this.matchedWordIndices = const {},
  });

  bool isWordMatched(int tokenIdx) => matchedWordIndices.contains(tokenIdx);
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

class _MatchHit {
  final int index;
  final int length;

  const _MatchHit(this.index, this.length);
}

class KaraokeEngine {
  static final RegExp _nonWordRe = RegExp(r'[^가-힣a-zA-Z0-9]');
  static final RegExp _pronounceableCharRe = RegExp(r'[가-힣a-zA-Z0-9]');
  static final RegExp _bracketTagRe = RegExp(r'\[[^\]]*\]');
  static final RegExp _parenNoiseRe = RegExp(
    r'\(\s*(?:음악|박수|웃음|한숨|침묵|잡음|노래|소음|music|applause|laughter|silence)\s*\)',
    caseSensitive: false,
  );

  /// Removes non-speech tags emitted by Whisper (e.g. `[음악]`, `(박수)`).
  static String stripWhisperArtifacts(String raw) {
    return raw
        .replaceAll(_bracketTagRe, ' ')
        .replaceAll(_parenNoiseRe, ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  static String normalizeKorean(String s) {
    return s.replaceAll(_nonWordRe, '').toLowerCase();
  }

  static int countSyllables(String text) {
    final norm = normalizeKorean(text);
    return norm.isEmpty ? 1 : norm.length;
  }

  /// Suggests a comfortable timed-recitation duration in seconds based on
  /// syllable count (~4.0 syllables/sec), rounded to 5-second steps.
  static int recommendedDurationSeconds(
    List<VerseEntry> verses, {
    double syllablesPerSecond = 4.0,
  }) {
    if (verses.isEmpty) return 60;
    final totalSyl =
        verses.fold<int>(0, (sum, v) => sum + countSyllables(v.text));
    final raw = (totalSyl / syllablesPerSecond).ceil();
    final rounded = ((raw + 4) ~/ 5) * 5;
    return rounded.clamp(15, 3600);
  }

  /// Distributes `totalDurationMs` proportionally across every pronounced
  /// syllable of every verse, attaching punctuation marks without extra pause.
  static TimedKaraokeSchedule buildSchedule(
    List<VerseEntry> verses,
    double totalDurationMs,
  ) {
    if (verses.isEmpty) {
      return TimedKaraokeSchedule(
        totalDurationMs: totalDurationMs,
        verses: const [],
      );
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

      final rawWords = BlankEngine.splitWords(v.text);
      final wordWeights =
          rawWords.map((w) => w == '/' ? 0 : countSyllables(w)).toList();
      final vWordWeightSum = wordWeights.fold<int>(0, (a, b) => a + b);
      final safeVWeight = vWordWeightSum > 0 ? vWordWeightSum : 1;

      int lastNonSepIdx = -1;
      for (int i = rawWords.length - 1; i >= 0; i--) {
        if (rawWords[i] != '/') {
          lastNonSepIdx = i;
          break;
        }
      }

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
        final wEnd = wi == lastNonSepIdx ? vEnd : wCursor + wDur;

        final chars = w.split('');
        final pronounceableCount =
            chars.where((c) => _pronounceableCharRe.hasMatch(c)).length;
        final effectiveDur = wEnd - wStart;
        final step = pronounceableCount > 0
            ? effectiveDur / pronounceableCount
            : (chars.isEmpty ? effectiveDur : effectiveDur / chars.length);

        final syls = <SyllableTiming>[];
        double sCursor = wStart;
        for (int ci = 0; ci < chars.length; ci++) {
          final ch = chars[ci];
          final isPronounceable =
              pronounceableCount == 0 || _pronounceableCharRe.hasMatch(ch);
          if (isPronounceable) {
            final sStart = sCursor;
            final sEnd = sStart + step;
            syls.add(SyllableTiming(
              char: ch,
              startMs: sStart,
              endMs: sEnd,
            ));
            sCursor = sEnd;
          } else {
            // Punctuation inherits the timestamp at the current position
            // so it highlights with its neighbor without stretching timing.
            syls.add(SyllableTiming(
              char: ch,
              startMs: sCursor,
              endMs: sCursor,
            ));
          }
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

  static List<int> _toJamoUnits(String s) {
    final units = <int>[];
    for (final rune in s.runes) {
      if (rune >= 0xAC00 && rune <= 0xD7A3) {
        final code = rune - 0xAC00;
        final cho = code ~/ 588;
        final jung = (code % 588) ~/ 28;
        final jong = code % 28;
        units.add(0x1000 + cho);
        units.add(0x2000 + jung);
        units.add(0x3000 + jong);
      } else {
        units.add(rune);
        units.add(rune);
        units.add(rune);
      }
    }
    return units;
  }

  static double _hangulSimilarity(String a, String b) {
    if (a == b) return 1.0;
    if (a.length != b.length || a.isEmpty) return 0.0;
    final ja = _toJamoUnits(a);
    final jb = _toJamoUnits(b);
    if (ja.length != jb.length || ja.isEmpty) return 0.0;
    int same = 0;
    for (int i = 0; i < ja.length; i++) {
      if (ja[i] == jb[i]) same++;
    }
    return same / ja.length;
  }

  static _MatchHit? _findWordInSlice(
    String slice,
    String target, {
    bool allowFuzzy = true,
  }) {
    final exactIdx = slice.indexOf(target);
    if (exactIdx != -1) {
      return _MatchHit(exactIdx, target.length);
    }
    if (!allowFuzzy || target.length < 3 || slice.length < target.length - 1) {
      return null;
    }

    // Check minor Korean STT vowel/consonant confusion on same-length window.
    if (slice.length >= target.length) {
      int bestIdx = -1;
      double bestSim = 0.0;
      final limit = slice.length - target.length;
      for (int i = 0; i <= limit; i++) {
        final cand = slice.substring(i, i + target.length);
        final sim = _hangulSimilarity(target, cand);
        if (sim >= 0.88 && sim > bestSim) {
          bestSim = sim;
          bestIdx = i;
          if (sim == 1.0) break;
        }
      }
      if (bestIdx != -1) {
        return _MatchHit(bestIdx, target.length);
      }
    }

    // Fallback: Korean suffix/ending variation (e.g. -하였음이라 vs -하였습니다).
    final prefix = target.substring(0, target.length - 1);
    final prefixIdx = slice.indexOf(prefix);
    if (prefixIdx != -1) {
      return _MatchHit(prefixIdx, prefix.length);
    }
    return null;
  }

  static int? _findAnchorCursor(
    String cleanSpoken,
    int cursor,
    int wideEnd,
    List<String> normWords,
  ) {
    final wideSlice = cleanSpoken.substring(cursor, wideEnd);
    // Prefer two consecutive words (combined >= 4 chars) to avoid false jumps.
    for (int i = 0; i < normWords.length - 1; i++) {
      final w1 = normWords[i];
      final w2 = normWords[i + 1];
      if (w1.isEmpty || w2.isEmpty) continue;
      final pair = '$w1$w2';
      if (pair.length < 4) continue;
      final idx = wideSlice.indexOf(pair);
      if (idx != -1) {
        return cursor + idx;
      }
    }
    // Secondary anchor: a distinctive single word (>= 4 syllables).
    for (final w in normWords) {
      if (w.length < 4) continue;
      final idx = wideSlice.indexOf(w);
      if (idx != -1) {
        return cursor + idx;
      }
    }
    return null;
  }

  /// Exact normalized word match (ignores punctuation and whitespace,
  /// preserves exact Korean spelling) for keyboard blank-fill grading.
  static bool isWordExactMatch(String typed, String target) {
    final nt = normalizeKorean(typed);
    final nw = normalizeKorean(target);
    return nw.isNotEmpty && nt == nw;
  }

  /// Aligns a continuous spoken or typed transcript across all verses in order
  /// and grades each verse with per-word match indices.
  /// When [strict] is true (keyboard input), fuzzy STT jamo/suffix tolerance is
  /// disabled while punctuation and spacing differences are still ignored.
  static PassageGradeReport gradePassage(
    List<VerseEntry> verses,
    String spokenTranscript, {
    required int elapsedSeconds,
    bool strict = false,
  }) {
    final cleanedInput = stripWhisperArtifacts(spokenTranscript);
    final cleanSpoken = normalizeKorean(cleanedInput);
    final results = <VerseGradeResult>[];
    int cursor = 0;
    int totalMatched = 0;
    int totalWordsAll = 0;
    int passedCount = 0;
    bool needsResync = false;
    int skippedExpectedChars = 0;

    for (final v in verses) {
      final tokens = BlankEngine.splitWords(v.text);
      final wordPositions = <int>[];
      final normWords = <String>[];
      int vNormLen = 0;

      for (int ti = 0; ti < tokens.length; ti++) {
        final w = tokens[ti];
        if (w == '/') continue;
        final nw = normalizeKorean(w);
        if (nw.isEmpty) continue;
        wordPositions.add(ti);
        normWords.add(nw);
        vNormLen += nw.length;
      }

      if (needsResync && cursor < cleanSpoken.length && normWords.isNotEmpty) {
        final wideSpan = max(240, skippedExpectedChars * 2 + vNormLen * 2);
        final wideEnd = (cursor + wideSpan).clamp(cursor, cleanSpoken.length);
        final anchor =
            _findAnchorCursor(cleanSpoken, cursor, wideEnd, normWords);
        if (anchor != null) {
          cursor = anchor;
          needsResync = false;
          skippedExpectedChars = 0;
        }
      }

      final startCursor = cursor;
      final matchedIndices = <int>{};
      int matched = 0;
      int matchedSyllables = 0;
      bool matchedAnyInVerse = false;

      for (int wi = 0; wi < normWords.length; wi++) {
        if (cursor >= cleanSpoken.length) break;
        final nw = normWords[wi];
        final isFirstUnmatched = !matchedAnyInVerse;

        final int lookahead;
        if (nw.length <= 1) {
          lookahead = isFirstUnmatched ? 18 : 10;
        } else if (nw.length == 2) {
          lookahead = isFirstUnmatched ? 36 : 24;
        } else {
          lookahead = isFirstUnmatched
              ? max(64, vNormLen)
              : max(48, (vNormLen ~/ 2) + 24);
        }

        final windowEnd = (cursor + lookahead).clamp(cursor, cleanSpoken.length);
        final slice = cleanSpoken.substring(cursor, windowEnd);
        final hit =
            _findWordInSlice(slice, nw, allowFuzzy: !strict && nw.length >= 3);
        if (hit != null) {
          matched++;
          matchedSyllables += hit.length;
          matchedAnyInVerse = true;
          matchedIndices.add(wordPositions[wi]);
          cursor = cursor + hit.index + hit.length;
        }
      }

      // Discard a lone 1-syllable coincidence on multi-word verses so a
      // skipped verse cannot steal the opening syllable of the next verse.
      if (normWords.length >= 3 && matched == 1 && matchedSyllables <= 1) {
        matched = 0;
        matchedIndices.clear();
      }

      if (matched == 0) {
        cursor = startCursor;
        needsResync = true;
        skippedExpectedChars += vNormLen;
      } else {
        needsResync = false;
        skippedExpectedChars = 0;
      }

      final totalWords = normWords.length;
      final acc = totalWords == 0 ? 1.0 : matched / totalWords;
      final passed = acc >= 0.72;
      if (passed) passedCount++;
      totalMatched += matched;
      totalWordsAll += totalWords;

      results.add(VerseGradeResult(
        verse: v,
        accuracy: acc,
        passed: passed,
        matchedWords: matched,
        totalWords: totalWords,
        wordTokens: tokens,
        matchedWordIndices: matchedIndices,
      ));
    }

    final overall = totalWordsAll == 0 ? 0.0 : totalMatched / totalWordsAll;
    return PassageGradeReport(
      results: results,
      overallAccuracy: overall,
      passedCount: passedCount,
      elapsedSeconds: elapsedSeconds,
      spokenTranscript: cleanedInput,
    );
  }
}
