import 'dart:math';
import '../models/bible_book.dart';
import 'blank_engine.dart';
import 'korean_stt_aligner.dart';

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
  final List<AlignedWordStatus> wordStatuses;
  final List<String> spokenFragments;

  const VerseGradeResult({
    required this.verse,
    required this.accuracy,
    required this.passed,
    required this.matchedWords,
    required this.totalWords,
    this.wordTokens = const [],
    this.matchedWordIndices = const {},
    this.wordStatuses = const [],
    this.spokenFragments = const [],
  });

  bool isWordMatched(int tokenIdx) => matchedWordIndices.contains(tokenIdx);

  AlignedWordStatus? statusOf(int tokenIdx) =>
      tokenIdx >= 0 && tokenIdx < wordStatuses.length
          ? wordStatuses[tokenIdx]
          : null;

  String spokenFragmentOf(int tokenIdx) =>
      tokenIdx >= 0 && tokenIdx < spokenFragments.length
          ? spokenFragments[tokenIdx]
          : '';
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

class ReadingCursorState {
  final Set<int> readWordIndices;
  final int nextWordIdx; // Token index to read next, or -1 if verse complete
  final int matchedWords;
  final int totalWords;
  final bool verseComplete;
  final int consumedNormChars;

  const ReadingCursorState({
    this.readWordIndices = const {},
    this.nextWordIdx = -1,
    this.matchedWords = 0,
    this.totalWords = 0,
    this.verseComplete = false,
    this.consumedNormChars = 0,
  });

  double get progress => totalWords == 0 ? 1.0 : matchedWords / totalWords;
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

  /// Removes non-speech tags emitted by Whisper (e.g. `[음악]`, `(박수)`)
  /// and collapses 4+ consecutive repeated hallucination loops.
  static String stripWhisperArtifacts(String raw) {
    final cleaned = raw
        .replaceAll(_bracketTagRe, ' ')
        .replaceAll(_parenNoiseRe, ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return KoreanSttAligner.cleanWhisperHallucinations(cleaned);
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

  static bool _isHangulSyllable(int rune) => rune >= 0xAC00 && rune <= 0xD7A3;

  static int _neutralizeCoda(int jong) {
    return switch (jong) {
      1 || 2 || 3 || 9 || 24 => 1, // ㄱ
      4 || 5 || 6 => 4, // ㄴ
      7 || 19 || 20 || 22 || 23 || 25 || 27 => 7, // ㄷ
      8 || 11 || 12 || 13 || 15 => 8, // ㄹ
      10 || 16 => 16, // ㅁ
      14 || 17 || 18 || 26 => 17, // ㅂ
      21 => 21, // ㅇ
      _ => 0,
    };
  }

  static (int keepJong, int moveCho) _splitCodaForLiaison(int jong) {
    return switch (jong) {
      1 => (0, 0), // ㄱ
      2 => (0, 0), // ㄲ -> ㄱ
      3 => (1, 9), // ㄳ -> ㄱ + ㅅ
      4 => (0, 2), // ㄴ
      5 => (4, 12), // ㄵ -> ㄴ + ㅈ
      6 => (4, 18), // ㄶ -> ㄴ + ㅎ
      7 => (0, 3), // ㄷ
      8 => (0, 5), // ㄹ
      9 => (8, 0), // ㄺ -> ㄹ + ㄱ
      10 => (8, 6), // ㄻ -> ㄹ + ㅁ
      11 => (8, 7), // ㄼ -> ㄹ + ㅂ
      12 => (8, 9), // ㄽ -> ㄹ + ㅅ
      13 => (8, 3), // ㄾ -> ㄹ + ㅌ(ㄷ)
      14 => (8, 7), // ㄿ -> ㄹ + ㅍ(ㅂ)
      15 => (8, 18), // ㅀ -> ㄹ + ㅎ
      16 => (0, 6), // ㅁ
      17 => (0, 7), // ㅂ
      18 => (17, 9), // ㅄ -> ㅂ + ㅅ
      19 => (0, 9), // ㅅ
      20 => (0, 9), // ㅆ -> ㅅ
      21 => (21, 11), // ㅇ stays coda
      22 => (0, 12), // ㅈ
      23 => (0, 12), // ㅊ -> ㅈ
      24 => (0, 0), // ㅋ -> ㄱ
      25 => (0, 3), // ㅌ -> ㄷ
      26 => (0, 7), // ㅍ -> ㅂ
      27 => (0, 18), // ㅎ
      _ => (0, 11),
    };
  }

  static int _foldOnset(int cho) {
    return switch (cho) {
      1 || 15 => 0, // ㄲ, ㅋ -> ㄱ
      4 || 16 => 3, // ㄸ, ㅌ -> ㄷ
      8 || 17 => 7, // ㅃ, ㅍ -> ㅂ
      10 => 9, // ㅆ -> ㅅ
      13 || 14 => 12, // ㅉ, ㅊ -> ㅈ
      _ => cho,
    };
  }

  static int _foldVowel(int jung) {
    return switch (jung) {
      1 || 10 || 11 || 15 => 5, // ㅐ, ㅙ, ㅚ, ㅞ -> ㅔ
      3 => 7, // ㅒ -> ㅖ
      _ => jung,
    };
  }

  /// Strictly 1-to-1 syllable-preserving Korean phonetic canonicalizer for
  /// voice STT grading (coda neutralization, liaison, palatalization,
  /// nasalization, tensification/aspiration, and common vowel mergers).
  static String toPhoneticKorean(String input) {
    final runes = input.runes.toList();
    if (runes.isEmpty) return '';

    final n = runes.length;
    final cho = List<int>.filled(n, -1);
    final jung = List<int>.filled(n, -1);
    final jong = List<int>.filled(n, -1);

    for (int i = 0; i < n; i++) {
      final r = runes[i];
      if (_isHangulSyllable(r)) {
        final code = r - 0xAC00;
        cho[i] = code ~/ 588;
        jung[i] = (code % 588) ~/ 28;
        jong[i] = code % 28;
      }
    }

    for (int i = 0; i < n; i++) {
      if (cho[i] == -1) continue;
      if (i + 1 < n && cho[i + 1] != -1) {
        final j = jong[i];
        final nextCho = cho[i + 1];
        if (j != 0 && j != 21 && nextCho == 11) {
          // Palatalization (ㄷ/ㅌ + 이 -> 지)
          if ((j == 7 || j == 25) && jung[i + 1] == 20) {
            jong[i] = 0;
            cho[i + 1] = 12;
          } else {
            // Liaison across syllable boundary (e.g. 악인 -> 아긴, 복있는 -> 보긴는)
            final (keepJ, moveC) = _splitCodaForLiaison(j);
            jong[i] = keepJ;
            cho[i + 1] = moveC;
          }
        } else if (j != 0) {
          jong[i] = _neutralizeCoda(j);
          // Nasalization (e.g. 있는 -> 인는, 없나니 -> 엄나니)
          if (nextCho == 2 || nextCho == 6) {
            if (jong[i] == 1) {
              jong[i] = 21;
            } else if (jong[i] == 7) {
              jong[i] = 4;
            } else if (jong[i] == 17) {
              jong[i] = 16;
            }
          }
        }
      } else if (jong[i] != 0) {
        jong[i] = _neutralizeCoda(jong[i]);
      }
    }

    final buf = StringBuffer();
    for (int i = 0; i < n; i++) {
      if (cho[i] == -1) {
        buf.writeCharCode(runes[i]);
        continue;
      }
      final fc = _foldOnset(cho[i]);
      final fj = _foldVowel(jung[i]);
      final fn = jong[i];
      buf.writeCharCode(0xAC00 + (fc * 588) + (fj * 28) + fn);
    }
    return buf.toString();
  }

  static _MatchHit? _findWordInSlice(
    String slice,
    String target, {
    bool allowFuzzy = true,
    double fuzzyThreshold = 0.88,
  }) {
    final exactIdx = slice.indexOf(target);
    if (exactIdx != -1) {
      return _MatchHit(exactIdx, target.length);
    }
    if (!allowFuzzy || target.length < 2 || slice.length < 2) {
      return null;
    }

    // Constrained 2-syllable voice STT tolerance (e.g. "꾀를"/"게를" vs "끼를"/"기를"):
    // allow exactly 1 vowel/coda jamo mismatch (5/6 = 0.833) only when both
    // syllable onsets match, preventing unrelated substitutions like "복이" vs "고기".
    if (target.length == 2) {
      final tUnits = _toJamoUnits(target);
      final maxOffset = min(slice.length - 2, 8);
      int bestIdx = -1;
      double bestSim = 0.0;
      for (int i = 0; i <= maxOffset; i++) {
        final cand = slice.substring(i, i + 2);
        final cUnits = _toJamoUnits(cand);
        if (tUnits.length != 6 || cUnits.length != 6) continue;
        if (tUnits[0] != cUnits[0] || tUnits[3] != cUnits[3]) continue;
        int same = 0;
        for (int k = 0; k < 6; k++) {
          if (tUnits[k] == cUnits[k]) same++;
        }
        final sim = same / 6.0;
        if (sim >= 0.83 && sim > bestSim) {
          bestSim = sim;
          bestIdx = i;
          if (sim == 1.0) break;
        }
      }
      return bestIdx != -1 ? _MatchHit(bestIdx, 2) : null;
    }

    if (slice.length < target.length - 1) {
      return null;
    }

    // Check minor Korean STT vowel/consonant confusion on same-length window,
    // bounded locally so e.g. "시오늬" cannot fuzzy-match "시오느" (시온을) far ahead.
    if (slice.length >= target.length) {
      int bestIdx = -1;
      double bestSim = 0.0;
      final limit = min(slice.length - target.length, max(8, target.length * 3));
      for (int i = 0; i <= limit; i++) {
        final cand = slice.substring(i, i + target.length);
        final sim = _hangulSimilarity(target, cand);
        if (sim >= fuzzyThreshold && sim > bestSim) {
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
    // Bound the offset tightly so a short prefix (e.g. "시온" from "시온의")
    // cannot jump far ahead to a later occurrence ("시온을") and skip middle words.
    final prefix = target.substring(0, target.length - 1);
    final maxPrefixOffset = prefix.length <= 2 ? 6 : 12;
    final prefixIdx = slice.indexOf(prefix);
    if (prefixIdx != -1 && prefixIdx <= maxPrefixOffset) {
      return _MatchHit(prefixIdx, prefix.length);
    }
    return null;
  }

  static int? _findAnchorCursor(
    String cleanSpoken,
    int cursor,
    int wideEnd,
    List<String> matchWords,
  ) {
    final wideSlice = cleanSpoken.substring(cursor, wideEnd);
    // Prefer two consecutive words (combined >= 4 chars) to avoid false jumps.
    for (int i = 0; i < matchWords.length - 1; i++) {
      final w1 = matchWords[i];
      final w2 = matchWords[i + 1];
      if (w1.isEmpty || w2.isEmpty) continue;
      final pair = '$w1$w2';
      if (pair.length < 4) continue;
      final idx = wideSlice.indexOf(pair);
      if (idx != -1) {
        return cursor + idx;
      }
    }
    // Secondary anchor: a distinctive single word (>= 4 syllables).
    for (final w in matchWords) {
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
  /// When [strict] is true (keyboard input), phonetic/fuzzy STT tolerance is
  /// disabled while punctuation and spacing differences are still ignored.
  static PassageGradeReport gradePassage(
    List<VerseEntry> verses,
    String spokenTranscript, {
    required int elapsedSeconds,
    bool strict = false,
  }) {
    final cleanedInput = stripWhisperArtifacts(spokenTranscript);
    if (!strict && verses.length == 1) {
      final v = verses.first;
      final tokens = BlankEngine.splitWords(v.text);
      final aligned = KoreanSttAligner.alignSpeechToVerse(v.text, cleanedInput);
      final matchedIndices = <int>{};
      final wordStatuses = <AlignedWordStatus>[];
      final spokenFragments = <String>[];
      for (int i = 0; i < aligned.words.length; i++) {
        final w = aligned.words[i];
        wordStatuses.add(w.status);
        spokenFragments.add(w.spokenFragment);
        if (w.status == AlignedWordStatus.ok) {
          matchedIndices.add(w.wordIdx);
        }
      }
      final acc =
          aligned.totalWords == 0 ? 1.0 : aligned.okCount / aligned.totalWords;
      final passed = acc >= 0.72;
      final result = VerseGradeResult(
        verse: v,
        accuracy: acc,
        passed: passed,
        matchedWords: aligned.okCount,
        totalWords: aligned.totalWords,
        wordTokens: tokens,
        matchedWordIndices: matchedIndices,
        wordStatuses: wordStatuses,
        spokenFragments: spokenFragments,
      );
      return PassageGradeReport(
        results: [result],
        overallAccuracy: acc,
        passedCount: passed ? 1 : 0,
        elapsedSeconds: elapsedSeconds,
        spokenTranscript: cleanedInput,
      );
    }

    final effectiveInput = (!strict && cleanedInput.contains(RegExp(r'\d')))
        ? () {
            final expectedAll = verses
                .map((v) => KoreanSttAligner.cleanWord(v.text))
                .join()
                .replaceAll(RegExp(r'\s+'), '');
            return cleanedInput
                .split(RegExp(r'\s+'))
                .map((w) => KoreanSttAligner.expandDigitsInWord(
                      KoreanSttAligner.cleanWord(w),
                      expectedAll,
                    ))
                .join(' ');
          }()
        : cleanedInput;
    final cleanSpoken = normalizeKorean(effectiveInput);
    final matchSpoken = strict ? cleanSpoken : toPhoneticKorean(cleanSpoken);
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
      final wordRanges = <(int start, int end)>[];
      final vBuf = StringBuffer();
      int vNormLen = 0;

      for (int ti = 0; ti < tokens.length; ti++) {
        final w = tokens[ti];
        if (w == '/') continue;
        final nw = normalizeKorean(w);
        if (nw.isEmpty) continue;
        wordPositions.add(ti);
        normWords.add(nw);
        final start = vNormLen;
        vBuf.write(nw);
        vNormLen += nw.length;
        wordRanges.add((start, vNormLen));
      }

      // Apply liaison/nasalization across the full verse before slicing so
      // cross-word pronunciation (e.g. "복 있는" -> "보긴는") matches naturally.
      final vMatchAll =
          strict ? vBuf.toString() : toPhoneticKorean(vBuf.toString());
      final matchWords = [
        for (final (s, e) in wordRanges) vMatchAll.substring(s, e),
      ];

      if (needsResync && cursor < matchSpoken.length && matchWords.isNotEmpty) {
        final wideSpan = max(240, skippedExpectedChars * 2 + vNormLen * 2);
        final wideEnd = (cursor + wideSpan).clamp(cursor, matchSpoken.length);
        final anchor =
            _findAnchorCursor(matchSpoken, cursor, wideEnd, matchWords);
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

      for (int wi = 0; wi < matchWords.length; wi++) {
        if (cursor >= matchSpoken.length) break;
        final mw = matchWords[wi];
        final nw = normWords[wi];
        final isFirstUnmatched = !matchedAnyInVerse;

        final int lookahead;
        if (mw.length <= 1) {
          lookahead = isFirstUnmatched ? 18 : 10;
        } else if (mw.length == 2) {
          lookahead = isFirstUnmatched ? 36 : 24;
        } else {
          lookahead = isFirstUnmatched
              ? max(64, vNormLen)
              : max(48, (vNormLen ~/ 2) + 24);
        }

        final windowEnd =
            (cursor + lookahead).clamp(cursor, matchSpoken.length);
        final phonSlice = matchSpoken.substring(cursor, windowEnd);
        var hit = _findWordInSlice(
          phonSlice,
          mw,
          allowFuzzy: !strict && mw.length >= 2,
          fuzzyThreshold: 0.82,
        );
        // If spoken audio paused across a word boundary (blocking liaison),
        // also check the isolated normalized spelling for voice mode.
        if (hit == null && !strict && nw != mw) {
          final rawSlice = cleanSpoken.substring(cursor, windowEnd);
          hit = _findWordInSlice(
            rawSlice,
            nw,
            allowFuzzy: false,
          );
        }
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
      if (matchWords.length >= 3 && matched == 1 && matchedSyllables <= 1) {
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

      final totalWords = matchWords.length;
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

  /// Tracks a live microphone transcript against a single [verse] to highlight
  /// confirmed read words, point the cursor at the next unread word, and
  /// detect when the reader has finished the verse (advancing seamlessly into
  /// [nextVerse] when supplied).
  static ReadingCursorState trackReadingCursor(
    VerseEntry verse,
    String spokenTail, {
    VerseEntry? nextVerse,
  }) {
    final tokens = BlankEngine.splitWords(verse.text);
    final wordPositions = <int>[];
    final normWords = <String>[];
    final wordRanges = <(int start, int end)>[];
    final vBuf = StringBuffer();
    int vNormLen = 0;

    for (int ti = 0; ti < tokens.length; ti++) {
      final w = tokens[ti];
      if (w == '/') continue;
      final nw = normalizeKorean(w);
      if (nw.isEmpty) continue;
      wordPositions.add(ti);
      normWords.add(nw);
      final start = vNormLen;
      vBuf.write(nw);
      vNormLen += nw.length;
      wordRanges.add((start, vNormLen));
    }

    final totalWords = wordPositions.length;
    if (totalWords == 0) {
      return const ReadingCursorState(verseComplete: true);
    }

    final cleanSpoken = normalizeKorean(stripWhisperArtifacts(spokenTail));
    if (cleanSpoken.isEmpty) {
      return ReadingCursorState(
        nextWordIdx: wordPositions.first,
        totalWords: totalWords,
      );
    }

    final phonSpoken = toPhoneticKorean(cleanSpoken);
    final phonVerseAll = toPhoneticKorean(vBuf.toString());
    final matchWords = [
      for (final (s, e) in wordRanges) phonVerseAll.substring(s, e),
    ];

    int cursor = 0;
    int matched = 0;
    int lastMatchedWi = -1;
    final readIndices = <int>{};

    for (int wi = 0; wi < totalWords; wi++) {
      if (cursor >= phonSpoken.length) break;
      final mw = matchWords[wi];
      final nw = normWords[wi];
      final isFirst = matched == 0;

      final int lookahead;
      if (isFirst) {
        lookahead = mw.length <= 1 ? 24 : (mw.length == 2 ? 32 : 48);
      } else if (mw.length <= 1) {
        lookahead = 8;
      } else if (mw.length == 2) {
        lookahead = 16;
      } else {
        lookahead = max(20, mw.length * 2 + 12);
      }

      final windowEnd = (cursor + lookahead).clamp(cursor, phonSpoken.length);
      final phonSlice = phonSpoken.substring(cursor, windowEnd);
      var hit = _findWordInSlice(
        phonSlice,
        mw,
        allowFuzzy: mw.length >= 2,
        fuzzyThreshold: 0.82,
      );
      if (hit == null && nw != mw) {
        final rawSlice = cleanSpoken.substring(cursor, windowEnd);
        hit = _findWordInSlice(rawSlice, nw, allowFuzzy: false);
      }
      if (hit != null) {
        readIndices.add(wordPositions[wi]);
        matched++;
        lastMatchedWi = wi;
        cursor = cursor + hit.index + hit.length;
      }
    }

    final acc = matched / totalWords;
    bool complete = false;
    if (totalWords <= 2) {
      complete = matched == totalWords;
    } else if (lastMatchedWi == totalWords - 1 && acc >= 0.65) {
      complete = true;
    } else if (lastMatchedWi >= totalWords - 2 && acc >= 0.85) {
      complete = true;
    } else if (nextVerse != null && acc >= 0.60 && cursor < phonSpoken.length) {
      // Detect seamless spillover into the opening two words of the next verse.
      final nextWords = BlankEngine.splitWords(nextVerse.text)
          .where((w) => w != '/')
          .map(normalizeKorean)
          .where((w) => w.isNotEmpty)
          .toList();
      if (nextWords.length >= 2) {
        final nextPhonPair = toPhoneticKorean('${nextWords[0]}${nextWords[1]}');
        if (nextPhonPair.length >= 4 &&
            phonSpoken.substring(cursor).contains(nextPhonPair)) {
          complete = true;
        }
      }
    }

    final nextWordIdx = complete
        ? -1
        : (lastMatchedWi + 1 < totalWords
            ? wordPositions[lastMatchedWi + 1]
            : -1);

    return ReadingCursorState(
      readWordIndices: readIndices,
      nextWordIdx: nextWordIdx,
      matchedWords: matched,
      totalWords: totalWords,
      verseComplete: complete,
      consumedNormChars: cursor,
    );
  }
}
