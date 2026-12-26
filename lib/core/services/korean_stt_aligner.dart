import 'dart:math';
import 'dart:typed_data';

enum AlignedWordStatus { ok, wrong, missing, sep }

class AlignedWordResult {
  final String word;
  final int wordIdx;
  final AlignedWordStatus status;
  final String spokenFragment;
  final double score;

  const AlignedWordResult({
    required this.word,
    required this.wordIdx,
    required this.status,
    required this.spokenFragment,
    required this.score,
  });
}

class VerseAlignResult {
  final int accuracy;
  final double rawScore;
  final bool passed;
  final int okCount;
  final int wrongCount;
  final int missingCount;
  final int totalWords;
  final List<AlignedWordResult> words;
  final List<String> extraSpoken;
  final String spokenText;

  const VerseAlignResult({
    required this.accuracy,
    required this.rawScore,
    required this.passed,
    required this.okCount,
    required this.wrongCount,
    required this.missingCount,
    required this.totalWords,
    required this.words,
    required this.extraSpoken,
    required this.spokenText,
  });
}

class _PhoneticToken {
  final bool isKorean;
  final int wordIdx;
  final int charIdx;
  final String rawChar;
  int cho;
  int jung;
  int jong;
  int wCho;
  int wJung;
  int wJong;

  _PhoneticToken({
    required this.isKorean,
    required this.wordIdx,
    required this.charIdx,
    required this.rawChar,
    required this.cho,
    required this.jung,
    required this.jong,
  })  : wCho = cho,
        wJung = jung,
        wJong = jong;

  _PhoneticToken clone() => _PhoneticToken(
        isKorean: isKorean,
        wordIdx: wordIdx,
        charIdx: charIdx,
        rawChar: rawChar,
        cho: cho,
        jung: jung,
        jong: jong,
      );
}

class _MatchedPair {
  final int ei;
  final int ai;
  final double sim;

  const _MatchedPair(this.ei, this.ai, this.sim);
}

class _PrelimWord {
  final String word;
  final bool isSep;
  final bool isEmpty;
  final List<int> eIndices;
  final List<_MatchedPair> bestCluster;
  final bool ok;
  final double avgSim;
  final int clusterMinA;
  final int clusterMaxA;

  const _PrelimWord({
    required this.word,
    required this.isSep,
    required this.isEmpty,
    required this.eIndices,
    required this.bestCluster,
    required this.ok,
    required this.avgSim,
    required this.clusterMinA,
    required this.clusterMaxA,
  });
}

class _SpokenWordGroup {
  final int swIdx;
  final List<int> tokenIndices = [];
  bool assigned = false;

  _SpokenWordGroup(this.swIdx);
}

/// Korean phonological normalizer, number expander, hallucination cleaner,
/// N-best transcript selector, and syllable-level Needleman-Wunsch DP aligner
/// ported from cozozoc/Romans-8 (`core/stt_align.js` & `core/stt.js`).
class KoreanSttAligner {
  static const List<String> _sinoDigits = [
    '',
    '일',
    '이',
    '삼',
    '사',
    '오',
    '육',
    '칠',
    '팔',
    '구',
  ];
  static const List<String> _sinoSmall = ['', '십', '백', '천'];
  static const List<String> _sinoLarge = ['', '만', '억'];
  static const List<String> _nativeTens = [
    '',
    '열',
    '스물',
    '서른',
    '마흔',
    '쉰',
    '예순',
    '일흔',
    '여든',
    '아흔',
  ];
  static const List<String> _nativeOnesDet = [
    '',
    '한',
    '두',
    '세',
    '네',
    '다섯',
    '여섯',
    '일곱',
    '여덟',
    '아홉',
  ];
  static const List<String> _nativeOnesNoun = [
    '',
    '하나',
    '둘',
    '셋',
    '넷',
    '다섯',
    '여섯',
    '일곱',
    '여덟',
    '아홉',
  ];

  static final RegExp _thousandCommaRe = RegExp(r'(\d),(\d{3})');
  static final RegExp _footnoteRe = RegExp(r'\d+\)');
  static final RegExp _punctRe = RegExp(
    r'[/.,!?;:' "'" r'"“”‘’()\[\]<>·…—\-，。！？；：【】「」『』〔〕]',
  );
  static final RegExp _digitRunRe = RegExp(r'(\d+)([가-힣]*)');
  static final RegExp _digitsOnlyRe = RegExp(r'^\d+$');
  static final RegExp _alnumRe = RegExp(r'[A-Za-z0-9]');
  static final RegExp _spacesRe = RegExp(r'\s+');

  /// Removes Unicode replacement characters and collapses 4+ consecutive
  /// repeated n-gram phrases (typical long-chunk STT hallucinations) while
  /// preserving legitimate biblical 3-fold repeats (e.g. "거룩하다 거룩하다 거룩하다").
  static String cleanWhisperHallucinations(String text) {
    final normalized =
        text.replaceAll('\uFFFD', '').replaceAll(_spacesRe, ' ').trim();
    if (normalized.isEmpty) return '';
    var tokens = normalized.split(' ');
    for (int n = 1; n <= 8; n++) {
      if (tokens.length < n * 4) continue;
      final out = <String>[];
      int i = 0;
      while (i < tokens.length) {
        if (i + n * 4 <= tokens.length) {
          final phrase = tokens.sublist(i, i + n).join(' ');
          int reps = 1;
          while (i + (reps + 1) * n <= tokens.length &&
              tokens.sublist(i + reps * n, i + (reps + 1) * n).join(' ') ==
                  phrase) {
            reps++;
          }
          if (reps >= 4) {
            out.addAll(tokens.sublist(i, i + n));
            i += reps * n;
            continue;
          }
        }
        out.add(tokens[i]);
        i++;
      }
      tokens = out;
    }
    return tokens.join(' ').trim();
  }

  static List<String> _splitWords(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return const [];
    return trimmed.split(_spacesRe).where((w) => w.isNotEmpty).toList();
  }

  static String cleanWord(String word) {
    var s = word;
    while (_thousandCommaRe.hasMatch(s)) {
      s = s.replaceAllMapped(_thousandCommaRe, (m) => '${m[1]}${m[2]}');
    }
    s = s.replaceAll(_footnoteRe, '');
    return s.replaceAll(_punctRe, '');
  }

  static String _numberToSinoKorean(int num, bool keepLeadingIl) {
    if (num < 0 || num > 999999999999) return '';
    if (num == 0) return '영';
    final groups = <int>[];
    var rem = num;
    while (rem > 0) {
      groups.add(rem % 10000);
      rem ~/= 10000;
    }
    final out = StringBuffer();
    for (int g = groups.length - 1; g >= 0; g--) {
      final val = groups[g];
      if (val == 0) continue;
      final chunk = StringBuffer();
      final digits = [
        val % 10,
        (val ~/ 10) % 10,
        (val ~/ 100) % 10,
        (val ~/ 1000) % 10,
      ];
      for (int pos = 3; pos >= 0; pos--) {
        final d = digits[pos];
        if (d == 0) continue;
        if (d == 1 && pos > 0) {
          if (keepLeadingIl && (pos >= 2 || (out.isEmpty && chunk.isEmpty))) {
            chunk.write('일${_sinoSmall[pos]}');
          } else {
            chunk.write(_sinoSmall[pos]);
          }
        } else {
          chunk.write('${_sinoDigits[d]}${_sinoSmall[pos]}');
        }
      }
      if (g > 0 && val == 1 && !keepLeadingIl) {
        out.write(_sinoLarge[g]);
      } else {
        out.write('$chunk${g < _sinoLarge.length ? _sinoLarge[g] : ''}');
      }
    }
    return out.toString();
  }

  static List<String> generateKoreanNumberCandidates(
    String numStr,
    String suffix,
  ) {
    if (!_digitsOnlyRe.hasMatch(numStr) || numStr.length > 10) return const [];
    final n = int.tryParse(numStr);
    if (n == null) return const [];

    final list = <String>[];
    void pushUniq(String s) {
      if (s.isNotEmpty && !list.contains(s)) list.add(s);
    }

    final sinoStd = _numberToSinoKorean(n, false);
    final sinoIl = _numberToSinoKorean(n, true);
    pushUniq(sinoStd);
    pushUniq(sinoIl);
    if (n == 0) pushUniq('공');

    // Old Korean Bible spelling variants (e.g. "육백륙십륙", "십륙").
    if (sinoStd.contains('십육') || sinoStd.contains('백육')) {
      pushUniq(sinoStd.replaceAll('십육', '십륙').replaceAll('백육', '백륙'));
    }
    if (suffix.startsWith('월')) {
      if (n == 6) pushUniq('유');
      if (n == 10) pushUniq('시');
    }

    if (n >= 1 && n <= 99) {
      final tens = n ~/ 10;
      final ones = n % 10;
      if (n == 20) {
        pushUniq('스무');
        pushUniq('스물');
      } else {
        final tStr = _nativeTens[tens];
        if (ones > 0) {
          pushUniq('$tStr${_nativeOnesDet[ones]}');
          pushUniq('$tStr${_nativeOnesNoun[ones]}');
          if (ones == 3) pushUniq('$tStr석');
          if (ones == 4) pushUniq('$tStr넉');
        } else {
          pushUniq(tStr);
        }
      }
      if (n == 1 && suffix.startsWith('째')) {
        pushUniq('첫');
      }
    }
    return list;
  }

  /// Maps Arabic numerals emitted by ITN (e.g. "40주", "12제자", "5000명")
  /// to the Korean reading present in [expectedClean].
  static String expandDigitsInWord(String cleanedWord, String expectedClean) {
    if (!cleanedWord.contains(RegExp(r'\d'))) return cleanedWord;
    return cleanedWord.replaceAllMapped(_digitRunRe, (m) {
      final full = m[0]!;
      final digits = m[1]!;
      final suffix = m[2] ?? '';
      final cands = generateKoreanNumberCandidates(digits, suffix);
      if (cands.isEmpty) return full;
      if (expectedClean.isNotEmpty) {
        if (suffix.isNotEmpty) {
          final withSuffix =
              cands.where((c) => expectedClean.contains('$c$suffix')).toList();
          if (withSuffix.isNotEmpty) {
            withSuffix.sort((a, b) => b.length.compareTo(a.length));
            return '${withSuffix.first}$suffix';
          }
        }
        final bare = cands.where((c) => expectedClean.contains(c)).toList();
        if (bare.isNotEmpty) {
          bare.sort((a, b) => b.length.compareTo(a.length));
          return '${bare.first}$suffix';
        }
      }
      return '${cands.first}$suffix';
    });
  }

  static bool _isHangulSyllable(int rune) => rune >= 0xAC00 && rune <= 0xD7A3;

  // Choseong index from single jongseong index (0..27 -> 0..18, -1 if none).
  static int _jongToCho(int jong) => switch (jong) {
        1 => 0, // g
        2 => 1, // gg
        4 => 2, // n
        7 => 3, // d
        8 => 5, // r
        16 => 6, // m
        17 => 7, // b
        19 => 9, // s
        20 => 10, // ss
        22 => 12, // j
        23 => 14, // ch
        24 => 15, // k
        25 => 16, // t
        26 => 17, // p
        _ => -1,
      };

  // Double-coda liaison split: (kept jongseong, moved choseong).
  static (int keepJong, int moveCho)? _splitDoubleJong(int jong) =>
      switch (jong) {
        3 => (1, 10), // gs -> g + ss
        5 => (4, 12), // nj -> n + j
        9 => (8, 0), // rg -> r + g
        10 => (8, 6), // rm -> r + m
        11 => (8, 7), // rb -> r + b
        12 => (8, 10), // rs -> r + ss
        13 => (8, 16), // rt -> r + t
        14 => (8, 17), // rp -> r + p
        18 => (17, 10), // bs -> b + ss
        _ => null,
      };

  static int _aspirate(int cho) => switch (cho) {
        0 => 15, // g -> k
        3 => 16, // d -> t
        7 => 17, // b -> p
        12 => 14, // j -> ch
        _ => -1,
      };

  static int _tense(int cho) => switch (cho) {
        0 => 1, // g -> gg
        3 => 4, // d -> dd
        7 => 8, // b -> bb
        9 => 10, // s -> ss
        12 => 13, // j -> jj
        _ => -1,
      };

  static int _plainFromTense(int cho) => switch (cho) {
        1 => 0,
        4 => 3,
        8 => 7,
        10 => 9,
        13 => 12,
        _ => cho,
      };

  // 7-coda representative neutralization (0..27 -> {0,1,4,7,8,16,17,21}).
  static int _neutralizeCoda(int jong) => switch (jong) {
        1 || 2 || 3 || 9 || 24 => 1, // g
        4 || 5 || 6 => 4, // n
        7 || 19 || 20 || 22 || 23 || 25 || 27 => 7, // d
        8 || 11 || 12 || 13 || 15 => 8, // r
        10 || 16 => 16, // m
        14 || 17 || 18 || 26 => 17, // b
        21 => 21, // ng
        _ => 0,
      };

  // Vowel canonicalization (ae->e, yae->ye, oe/wae->we, non-silent ui->i, ye->e).
  static int _canonicalVowel(int jung, int cho, bool isFirstSyllable) {
    if (jung == 1) return 5; // ae -> e
    if (jung == 3) return 7; // yae -> ye
    if (jung == 11 || jung == 10) return 15; // oe, wae -> we
    if (jung == 19 && cho != 11) return 20; // non-initial-silent ui -> i
    if (jung == 7 && cho != 11) return 5; // non-initial-silent ye -> e
    if (!isFirstSyllable && jung == 19 && cho == 11) return 19;
    return jung;
  }

  static List<_PhoneticToken> _computePhoneticPass(
    List<_PhoneticToken> baseTokens,
    bool crossWord,
    bool batchimIgnore,
  ) {
    final tokens = [for (final t in baseTokens) t.clone()];
    bool canInteract(_PhoneticToken a, _PhoneticToken b) =>
        a.isKorean && b.isKorean && (crossWord || a.wordIdx == b.wordIdx);

    // Stage 1: hieut deletion/aspiration, liaison, palatalization.
    for (int i = 0; i < tokens.length - 1; i++) {
      final a = tokens[i];
      final b = tokens[i + 1];
      if (!canInteract(a, b)) continue;

      // (a) Coda hieut group (h=27, nh=6, rh=15).
      if (a.jong == 27 || a.jong == 6 || a.jong == 15) {
        final remain = a.jong == 6 ? 4 : (a.jong == 15 ? 8 : 0);
        if (b.cho == 11) {
          a.jong = remain;
          if (remain != 0) {
            final moved = _jongToCho(remain);
            if (moved != -1) {
              a.jong = 0;
              b.cho = moved;
            }
          }
          continue;
        }
        final asp = _aspirate(b.cho);
        if (asp != -1) {
          a.jong = remain;
          b.cho = asp;
          continue;
        }
        if (b.cho == 9) {
          a.jong = remain;
          b.cho = 10;
          continue;
        }
      }

      // (b) Coda + onset hieut (18) -> aspirated onset.
      if (a.jong != 0 && b.cho == 18) {
        final dbl = _splitDoubleJong(a.jong);
        if (dbl != null) {
          final movedNeutral = _neutralizeCoda(dbl.$2);
          final movedCho = _jongToCho(movedNeutral);
          final asp = movedCho != -1 ? _aspirate(movedCho) : -1;
          if (asp != -1) {
            a.jong = dbl.$1;
            b.cho = asp;
            continue;
          }
        } else {
          final cNeutral = _neutralizeCoda(a.jong);
          final cCho = _jongToCho(cNeutral);
          final asp = cCho != -1 ? _aspirate(cCho) : -1;
          if (asp != -1) {
            a.jong = 0;
            b.cho = asp;
            continue;
          }
        }
      }

      // (c) Liaison & palatalization before vowel-initial syllable (cho == 11).
      if (a.jong != 0 && a.jong != 21 && b.cho == 11) {
        final isYi =
            b.jung == 20 || b.jung == 6 || b.jung == 12 || b.jung == 17;
        if (isYi && (a.jong == 7 || a.jong == 25) && a.wordIdx == b.wordIdx) {
          b.cho = a.jong == 7 ? 12 : 14;
          a.jong = 0;
          continue;
        }
        if (isYi && a.jong == 13 && a.wordIdx == b.wordIdx) {
          a.jong = 8;
          b.cho = 14;
          continue;
        }
        final dbl = _splitDoubleJong(a.jong);
        if (dbl != null) {
          a.jong = dbl.$1;
          b.cho = dbl.$2;
          continue;
        }
        final moved = _jongToCho(a.jong);
        if (moved != -1) {
          b.cho = moved;
          a.jong = 0;
          continue;
        }
      }
    }

    // Stage 1.5: Standard Korean double-coda exceptions.
    for (int i = 0; i < tokens.length; i++) {
      final a = tokens[i];
      if (!a.isKorean) continue;
      final b = i + 1 < tokens.length ? tokens[i + 1] : null;
      if (a.jong == 11) {
        // rb exception for '밟' and '넓적/넓죽/넓둥'.
        if (a.rawChar == '밟') {
          a.jong = 17;
        } else if (a.rawChar == '넓' &&
            b != null &&
            b.isKorean &&
            a.wordIdx == b.wordIdx &&
            (b.cho == 12 || b.cho == 3)) {
          a.jong = 17;
        }
      } else if (a.jong == 9 && b != null && canInteract(a, b) && b.cho == 0) {
        // rg + g -> r + gg (e.g. 읽고 -> 일꼬).
        a.jong = 8;
        b.cho = 1;
      }
    }

    // Stage 2: 7-coda neutralization.
    for (final t in tokens) {
      if (t.isKorean) t.jong = _neutralizeCoda(t.jong);
    }

    // Stage 3: Nasalization, liquidization, tensification.
    for (int i = 0; i < tokens.length - 1; i++) {
      final a = tokens[i];
      final b = tokens[i + 1];
      if (!canInteract(a, b)) continue;

      if (b.cho == 5 &&
          (a.jong == 16 ||
              a.jong == 21 ||
              a.jong == 1 ||
              a.jong == 7 ||
              a.jong == 17)) {
        b.cho = 2;
      }

      if (b.cho == 2 || b.cho == 6) {
        if (a.jong == 1) {
          a.jong = 21;
        } else if (a.jong == 7) {
          a.jong = 4;
        } else if (a.jong == 17) {
          a.jong = 16;
        }
      }

      if ((a.jong == 4 && b.cho == 5) || (a.jong == 8 && b.cho == 2)) {
        a.jong = 8;
        b.cho = 5;
      }

      if (a.jong == 1 || a.jong == 7 || a.jong == 17) {
        final tensed = _tense(b.cho);
        if (tensed != -1) b.cho = tensed;
      }
    }

    // Stage 4: Vowel folding and optional coda stripping.
    for (final t in tokens) {
      if (!t.isKorean) continue;
      t.jung = _canonicalVowel(t.jung, t.cho, t.charIdx == 0);
      if (batchimIgnore) t.jong = 0;
    }

    return tokens;
  }

  static List<_PhoneticToken> _buildPhoneticTokens(
    List<String> words, {
    required bool batchimIgnore,
    required String expectedClean,
  }) {
    final baseTokens = <_PhoneticToken>[];
    for (int wordIdx = 0; wordIdx < words.length; wordIdx++) {
      final rawWord = words[wordIdx];
      if (rawWord == '/') continue;
      var cleaned = cleanWord(rawWord);
      if (cleaned.isEmpty) continue;
      if (cleaned.contains(RegExp(r'\d'))) {
        cleaned = expandDigitsInWord(cleaned, expectedClean);
      }
      int charIdx = 0;
      for (final rune in cleaned.runes) {
        final ch = String.fromCharCode(rune);
        if (_isHangulSyllable(rune)) {
          final code = rune - 0xAC00;
          baseTokens.add(_PhoneticToken(
            isKorean: true,
            wordIdx: wordIdx,
            charIdx: charIdx,
            rawChar: ch,
            cho: code ~/ 588,
            jung: (code % 588) ~/ 28,
            jong: code % 28,
          ));
        } else if (_alnumRe.hasMatch(ch)) {
          final low = ch.toLowerCase();
          final cp = low.codeUnitAt(0);
          baseTokens.add(_PhoneticToken(
            isKorean: false,
            wordIdx: wordIdx,
            charIdx: charIdx,
            rawChar: low,
            cho: cp,
            jung: 0,
            jong: 0,
          ));
        }
        charIdx++;
      }
    }

    final sandhi = _computePhoneticPass(baseTokens, true, batchimIgnore);
    final intra = _computePhoneticPass(baseTokens, false, batchimIgnore);
    for (int i = 0; i < sandhi.length; i++) {
      sandhi[i].wCho = intra[i].cho;
      sandhi[i].wJung = intra[i].jung;
      sandhi[i].wJong = intra[i].jong;
    }
    return sandhi;
  }

  static double _singleFormSimilarity(
    int c1,
    int j1,
    int k1,
    int c2,
    int j2,
    int k2,
    bool bothWordInitial,
  ) {
    double choScore = 0.0;
    if (c1 == c2) {
      choScore = 1.0;
    } else if (_plainFromTense(c1) == _plainFromTense(c2)) {
      choScore = 0.92;
    } else if ((c1 == 18 && c2 == 11) || (c1 == 11 && c2 == 18)) {
      // Allow medial hieut weakening (e.g. 선한->서난) while distinguishing word-initial 하/아.
      choScore = bothWordInitial ? 0.35 : 0.85;
    }

    double jungScore = 0.0;
    if (j1 == j2) {
      jungScore = 1.0;
    } else if ((j1 == 19 && (j2 == 5 || j2 == 20 || j2 == 18)) ||
        (j2 == 19 && (j1 == 5 || j1 == 20 || j1 == 18))) {
      jungScore = 0.94;
    } else if ((j1 == 15 && j2 == 5) ||
        (j2 == 15 && j1 == 5) ||
        (j1 == 14 && j2 == 4) ||
        (j2 == 14 && j1 == 4) ||
        (j1 == 9 && j2 == 0) ||
        (j2 == 9 && j1 == 0) ||
        (j1 == 8 && j2 == 13) ||
        (j2 == 8 && j1 == 13)) {
      jungScore = 0.86;
    }

    double jongScore = 0.0;
    if (k1 == k2) {
      jongScore = 1.0;
    } else if (k1 == 0 || k2 == 0) {
      jongScore = 0.25;
    } else if ((k1 == 4 && k2 == 16) ||
        (k1 == 16 && k2 == 4) ||
        (k1 == 4 && k2 == 21) ||
        (k1 == 21 && k2 == 4)) {
      jongScore = 0.70;
    }

    return choScore * 0.40 + jungScore * 0.38 + jongScore * 0.22;
  }

  static double _tokenSimilarity(_PhoneticToken e, _PhoneticToken a) {
    if (e.isKorean != a.isKorean) return 0.0;
    if (!e.isKorean) return e.cho == a.cho ? 1.0 : 0.0;
    final bothInit = e.charIdx == 0 && a.charIdx == 0;
    final sSandhi = _singleFormSimilarity(
      e.cho,
      e.jung,
      e.jong,
      a.cho,
      a.jung,
      a.jong,
      bothInit,
    );
    if (sSandhi == 1.0) return 1.0;
    final sWord = _singleFormSimilarity(
      e.wCho,
      e.wJung,
      e.wJong,
      a.wCho,
      a.wJung,
      a.wJong,
      bothInit,
    );
    if (sWord == 1.0) return 1.0;
    final sCross1 = _singleFormSimilarity(
      e.wCho,
      e.wJung,
      e.wJong,
      a.cho,
      a.jung,
      a.jong,
      bothInit,
    );
    final sCross2 = _singleFormSimilarity(
      e.cho,
      e.jung,
      e.jong,
      a.wCho,
      a.wJung,
      a.wJong,
      bothInit,
    );
    return max(max(sSandhi, sWord), max(sCross1, sCross2));
  }

  static bool _pairChoCompatible(int c1, int c2) {
    if (c1 == c2) return true;
    if (_plainFromTense(c1) == _plainFromTense(c2)) return true;
    return (c1 == 18 && c2 == 11) || (c1 == 11 && c2 == 18);
  }

  static bool _hasCompatibleOnset(_PhoneticToken e, _PhoneticToken a) {
    if (!e.isKorean || !a.isKorean) return true;
    return _pairChoCompatible(e.cho, a.cho) ||
        _pairChoCompatible(e.wCho, a.wCho) ||
        _pairChoCompatible(e.wCho, a.cho) ||
        _pairChoCompatible(e.cho, a.wCho);
  }

  static String _formatSpokenSlice(
    List<_PhoneticToken> tokens,
    List<int> indices,
    int maxTokens,
  ) {
    if (indices.isEmpty) return '';
    final capped =
        indices.length > maxTokens ? indices.sublist(0, maxTokens) : indices;
    final buf = StringBuffer();
    int prevWordIdx = -1;
    for (final idx in capped) {
      final tok = tokens[idx];
      if (prevWordIdx != -1 && tok.wordIdx != prevWordIdx) buf.write(' ');
      buf.write(tok.rawChar);
      prevWordIdx = tok.wordIdx;
    }
    if (indices.length > maxTokens) buf.write('…');
    return buf.toString().trim();
  }

  /// Aligns [spokenText] against [expectedText] using syllable-level
  /// Needleman-Wunsch DP so spacing errors and single misheard words never
  /// derail subsequent word matching.
  static VerseAlignResult alignSpeechToVerse(
    String expectedText,
    String spokenText, {
    bool batchimIgnore = false,
  }) {
    final cleanedSpoken = cleanWhisperHallucinations(spokenText);
    final rawExpectedWords = _splitWords(expectedText);
    final rawSpokenWords = _splitWords(cleanedSpoken);
    final expectedClean = rawExpectedWords
        .where((w) => w != '/')
        .map(cleanWord)
        .join();

    final eTokens = _buildPhoneticTokens(
      rawExpectedWords,
      batchimIgnore: batchimIgnore,
      expectedClean: expectedClean,
    );
    final aTokens = _buildPhoneticTokens(
      rawSpokenWords,
      batchimIgnore: batchimIgnore,
      expectedClean: expectedClean,
    );
    final m = eTokens.length;
    final n = aTokens.length;

    if (m == 0) {
      return VerseAlignResult(
        accuracy: 100,
        rawScore: 1.0,
        passed: true,
        okCount: 0,
        wrongCount: 0,
        missingCount: 0,
        totalWords: 0,
        words: const [],
        extraSpoken: const [],
        spokenText: cleanedSpoken,
      );
    }

    if (n == 0) {
      final words = <AlignedWordResult>[];
      int total = 0;
      for (int i = 0; i < rawExpectedWords.length; i++) {
        final w = rawExpectedWords[i];
        if (w == '/') {
          words.add(AlignedWordResult(
            word: w,
            wordIdx: i,
            status: AlignedWordStatus.sep,
            spokenFragment: '',
            score: 1.0,
          ));
        } else {
          total++;
          words.add(AlignedWordResult(
            word: w,
            wordIdx: i,
            status: AlignedWordStatus.missing,
            spokenFragment: '',
            score: 0.0,
          ));
        }
      }
      return VerseAlignResult(
        accuracy: 0,
        rawScore: 0.0,
        passed: false,
        okCount: 0,
        wrongCount: 0,
        missingCount: total,
        totalWords: total,
        words: words,
        extraSpoken: const [],
        spokenText: '',
      );
    }

    const gap = -0.48;
    final cols = n + 1;
    final dp = Float32List((m + 1) * cols);
    final ptr = Uint8List((m + 1) * cols); // 1=diag, 2=up, 3=left

    for (int i = 1; i <= m; i++) {
      dp[i * cols] = i * gap;
      ptr[i * cols] = 2;
    }
    for (int j = 1; j <= n; j++) {
      dp[j] = j * gap;
      ptr[j] = 3;
    }

    for (int i = 1; i <= m; i++) {
      final ei = eTokens[i - 1];
      final rowOff = i * cols;
      final prevOff = (i - 1) * cols;
      for (int j = 1; j <= n; j++) {
        final sim = _tokenSimilarity(ei, aTokens[j - 1]);
        final substScore = sim >= 0.72 ? sim : (sim - 0.85);
        final vDiag = dp[prevOff + (j - 1)] + substScore;
        final vUp = dp[prevOff + j] + gap;
        final vLeft = dp[rowOff + (j - 1)] + gap;

        if (vDiag >= vUp && vDiag >= vLeft) {
          dp[rowOff + j] = vDiag;
          ptr[rowOff + j] = 1;
        } else if (vUp >= vLeft) {
          dp[rowOff + j] = vUp;
          ptr[rowOff + j] = 2;
        } else {
          dp[rowOff + j] = vLeft;
          ptr[rowOff + j] = 3;
        }
      }
    }

    final alignedAForE = Int32List(m)..fillRange(0, m, -1);
    final simForE = Float32List(m);

    int ci = m;
    int cj = n;
    while (ci > 0 || cj > 0) {
      final step =
          (ci > 0 && cj > 0) ? ptr[ci * cols + cj] : (ci > 0 ? 2 : 3);
      if (step == 1) {
        alignedAForE[ci - 1] = cj - 1;
        simForE[ci - 1] = _tokenSimilarity(eTokens[ci - 1], aTokens[cj - 1]);
        ci--;
        cj--;
      } else if (step == 2) {
        ci--;
      } else {
        cj--;
      }
    }

    final tokensByWord = <int, List<int>>{};
    for (int k = 0; k < m; k++) {
      tokensByWord.putIfAbsent(eTokens[k].wordIdx, () => []).add(k);
    }

    final usedA = Uint8List(n);
    final claimedByOk = Uint8List(n);
    double totalSimSum = 0.0;

    final prelim = <_PrelimWord>[];
    for (int wIdx = 0; wIdx < rawExpectedWords.length; wIdx++) {
      final w = rawExpectedWords[wIdx];
      if (w == '/') {
        prelim.add(_PrelimWord(
          word: w,
          isSep: true,
          isEmpty: false,
          eIndices: const [],
          bestCluster: const [],
          ok: false,
          avgSim: 1.0,
          clusterMinA: -1,
          clusterMaxA: -1,
        ));
        continue;
      }
      final eIndices = tokensByWord[wIdx] ?? const [];
      if (eIndices.isEmpty) {
        prelim.add(_PrelimWord(
          word: w,
          isSep: false,
          isEmpty: true,
          eIndices: const [],
          bestCluster: const [],
          ok: true,
          avgSim: 1.0,
          clusterMinA: -1,
          clusterMaxA: -1,
        ));
        continue;
      }

      final pairs = <_MatchedPair>[];
      for (final ei in eIndices) {
        if (alignedAForE[ei] >= 0) {
          pairs.add(_MatchedPair(ei, alignedAForE[ei], simForE[ei]));
        }
      }

      var bestCluster = <_MatchedPair>[];
      double bestClusterSim = 0.0;
      if (pairs.isNotEmpty) {
        var cur = <_MatchedPair>[pairs.first];
        var curSim = pairs.first.sim;
        for (int p = 1; p < pairs.length; p++) {
          if (pairs[p].ai - pairs[p - 1].ai <= 3) {
            cur.add(pairs[p]);
            curSim += pairs[p].sim;
          } else {
            if (curSim > bestClusterSim) {
              bestClusterSim = curSim;
              bestCluster = cur;
            }
            cur = [pairs[p]];
            curSim = pairs[p].sim;
          }
        }
        if (curSim > bestClusterSim) {
          bestClusterSim = curSim;
          bestCluster = cur;
        }
      }

      final avgSim = bestClusterSim / eIndices.length;
      totalSimSum += bestClusterSim;

      final clusterMinA = bestCluster.isNotEmpty ? bestCluster.first.ai : -1;
      final clusterMaxA = bestCluster.isNotEmpty ? bestCluster.last.ai : -1;
      final spanLen = clusterMinA >= 0 ? (clusterMaxA - clusterMinA + 1) : 0;
      final isContiguous = clusterMinA >= 0 && spanLen <= eIndices.length + 2;
      final hasOnsetConflict = eIndices.length == 2 &&
          bestCluster.any(
            (p) => !_hasCompatibleOnset(eTokens[p.ei], aTokens[p.ai]),
          );
      final isOk = avgSim >= 0.80 && isContiguous && !hasOnsetConflict;

      if (isOk && clusterMinA >= 0) {
        for (int ai = clusterMinA; ai <= clusterMaxA; ai++) {
          claimedByOk[ai] = 1;
          usedA[ai] = 1;
        }
      }

      prelim.add(_PrelimWord(
        word: w,
        isSep: false,
        isEmpty: false,
        eIndices: eIndices,
        bestCluster: bestCluster,
        ok: isOk,
        avgSim: avgSim,
        clusterMinA: clusterMinA,
        clusterMaxA: clusterMaxA,
      ));
    }

    final evalWordIndices = <int>[
      for (int i = 0; i < prelim.length; i++)
        if (!prelim[i].isSep && !prelim[i].isEmpty) i,
    ];
    final finalStatus = List<AlignedWordStatus>.filled(
      prelim.length,
      AlignedWordStatus.ok,
    );
    final finalFrag = List<String>.filled(prelim.length, '');

    int pos = 0;
    while (pos < evalWordIndices.length) {
      final idx = evalWordIndices[pos];
      if (prelim[idx].ok) {
        finalStatus[idx] = AlignedWordStatus.ok;
        pos++;
        continue;
      }

      final runStartPos = pos;
      while (pos < evalWordIndices.length && !prelim[evalWordIndices[pos]].ok) {
        pos++;
      }
      final runEndPos = pos - 1;

      int leftBoundA = -1;
      for (int p = runStartPos - 1; p >= 0; p--) {
        final prev = prelim[evalWordIndices[p]];
        if (prev.ok && prev.clusterMaxA >= 0) {
          leftBoundA = prev.clusterMaxA;
          break;
        }
      }
      int rightBoundA = n;
      for (int p = runEndPos + 1; p < evalWordIndices.length; p++) {
        final next = prelim[evalWordIndices[p]];
        if (next.ok && next.clusterMinA >= 0) {
          rightBoundA = next.clusterMinA;
          break;
        }
      }

      final slotTokens = <int>[
        for (int ai = leftBoundA + 1; ai < rightBoundA; ai++)
          if (claimedByOk[ai] == 0) ai,
      ];
      final runWordIdxs = <int>[
        for (int p = runStartPos; p <= runEndPos; p++) evalWordIndices[p],
      ];

      if (slotTokens.isEmpty) {
        for (final wIdx in runWordIdxs) {
          finalStatus[wIdx] = AlignedWordStatus.missing;
        }
        continue;
      }

      if (runWordIdxs.length == 1) {
        final wIdx = runWordIdxs.first;
        final maxFrag = prelim[wIdx].eIndices.length + 5;
        finalStatus[wIdx] = AlignedWordStatus.wrong;
        finalFrag[wIdx] = _formatSpokenSlice(aTokens, slotTokens, maxFrag);
        final markLimit = min(slotTokens.length, maxFrag);
        for (int k = 0; k < markLimit; k++) {
          usedA[slotTokens[k]] = 1;
        }
        continue;
      }

      final spokenGroups = <_SpokenWordGroup>[];
      final groupMap = <int, _SpokenWordGroup>{};
      for (final ai in slotTokens) {
        final swIdx = aTokens[ai].wordIdx;
        final grp = groupMap.putIfAbsent(swIdx, () {
          final g = _SpokenWordGroup(swIdx);
          spokenGroups.add(g);
          return g;
        });
        grp.tokenIndices.add(ai);
      }

      final assignedByWord = <int, List<int>>{};
      for (final wIdx in runWordIdxs) {
        final item = prelim[wIdx];
        if (item.bestCluster.isNotEmpty && item.avgSim >= 0.30) {
          final inSlot = item.bestCluster
              .where((x) =>
                  x.ai > leftBoundA &&
                  x.ai < rightBoundA &&
                  claimedByOk[x.ai] == 0)
              .toList();
          if (inSlot.isNotEmpty) {
            final grp = groupMap[aTokens[inSlot.first.ai].wordIdx];
            if (grp != null && !grp.assigned) {
              grp.assigned = true;
              assignedByWord[wIdx] = grp.tokenIndices;
            }
          }
        }
      }

      final unassigned = spokenGroups.where((g) => !g.assigned).toList();
      int ugIdx = 0;
      for (final wIdx in runWordIdxs) {
        if (assignedByWord.containsKey(wIdx)) continue;
        if (ugIdx < unassigned.length) {
          final grp = unassigned[ugIdx++];
          grp.assigned = true;
          assignedByWord[wIdx] = grp.tokenIndices;
        }
      }

      for (final wIdx in runWordIdxs) {
        final assigned = assignedByWord[wIdx];
        if (assigned != null && assigned.isNotEmpty) {
          final maxFrag = prelim[wIdx].eIndices.length + 5;
          finalStatus[wIdx] = AlignedWordStatus.wrong;
          finalFrag[wIdx] = _formatSpokenSlice(aTokens, assigned, maxFrag);
          final markLimit = min(assigned.length, maxFrag);
          for (int k = 0; k < markLimit; k++) {
            usedA[assigned[k]] = 1;
          }
        } else {
          finalStatus[wIdx] = AlignedWordStatus.missing;
        }
      }
    }

    int okCount = 0;
    int wrongCount = 0;
    int missingCount = 0;
    final wordsResult = <AlignedWordResult>[];
    for (int wIdx = 0; wIdx < prelim.length; wIdx++) {
      final item = prelim[wIdx];
      if (item.isSep) {
        wordsResult.add(AlignedWordResult(
          word: item.word,
          wordIdx: wIdx,
          status: AlignedWordStatus.sep,
          spokenFragment: '',
          score: 1.0,
        ));
        continue;
      }
      if (item.isEmpty) {
        okCount++;
        wordsResult.add(AlignedWordResult(
          word: item.word,
          wordIdx: wIdx,
          status: AlignedWordStatus.ok,
          spokenFragment: '',
          score: 1.0,
        ));
        continue;
      }
      final st = finalStatus[wIdx];
      if (st == AlignedWordStatus.ok) {
        okCount++;
      } else if (st == AlignedWordStatus.missing) {
        missingCount++;
      } else {
        wrongCount++;
      }
      wordsResult.add(AlignedWordResult(
        word: item.word,
        wordIdx: wIdx,
        status: st,
        spokenFragment: finalFrag[wIdx],
        score: (item.avgSim * 100).round() / 100.0,
      ));
    }

    final extraTotal = <int, int>{};
    final extraUnused = <int, int>{};
    for (int aj = 0; aj < n; aj++) {
      final swIdx = aTokens[aj].wordIdx;
      extraTotal[swIdx] = (extraTotal[swIdx] ?? 0) + 1;
      if (usedA[aj] == 0) {
        extraUnused[swIdx] = (extraUnused[swIdx] ?? 0) + 1;
      }
    }
    final extraSpoken = <String>[];
    extraTotal.forEach((swIdx, total) {
      final unused = extraUnused[swIdx] ?? 0;
      if (unused >= (total * 0.8).ceil() &&
          swIdx >= 0 &&
          swIdx < rawSpokenWords.length &&
          rawSpokenWords[swIdx].isNotEmpty) {
        extraSpoken.add(rawSpokenWords[swIdx]);
      }
    });

    final extraLen = extraSpoken.join().length;
    final extraPenalty = min(0.25, (extraLen / max(1, m)) * 0.5);
    final rawRatio = max(0.0, (totalSimSum / m) - extraPenalty);
    final accuracy = (rawRatio * 100).round().clamp(0, 100);
    final totalWords = okCount + wrongCount + missingCount;
    final passed = totalWords == 0 || (okCount / totalWords) >= 0.72;

    return VerseAlignResult(
      accuracy: accuracy,
      rawScore: rawRatio,
      passed: passed,
      okCount: okCount,
      wrongCount: wrongCount,
      missingCount: missingCount,
      totalWords: totalWords,
      words: wordsResult,
      extraSpoken: extraSpoken,
      spokenText: cleanedSpoken,
    );
  }

  /// Picks the highest-scoring transcription across N-best STT candidates
  /// (e.g. `speech_to_text` `result.alternates`).
  static String selectBestTranscript(
    String expectedText,
    List<List<String>> segmentAlternatives, {
    bool batchimIgnore = false,
  }) {
    if (segmentAlternatives.isEmpty) return '';
    final normExpected = cleanWord(expectedText).replaceAll(_spacesRe, '');
    double scoreCandidate(String candText) {
      final res = alignSpeechToVerse(
        expectedText,
        candText,
        batchimIgnore: batchimIgnore,
      );
      final normCand = cleanWord(candText).replaceAll(_spacesRe, '');
      int exactChars = 0;
      final len = min(normExpected.length, normCand.length);
      for (int i = 0; i < len; i++) {
        if (normExpected[i] == normCand[i]) exactChars++;
      }
      final exactRatio =
          normExpected.isEmpty ? 0.0 : exactChars / normExpected.length;
      return res.rawScore * 10000 +
          res.okCount * 10 -
          res.wrongCount * 8 -
          res.missingCount * 10 +
          exactRatio * 5;
    }

    var beam = <String>[''];
    for (final alts in segmentAlternatives) {
      final uniq = <String>[];
      for (final raw in alts) {
        final t = raw.trim();
        if (t.isNotEmpty && !uniq.contains(t)) {
          uniq.add(t);
          if (uniq.length >= 4) break;
        }
      }
      if (uniq.isEmpty) continue;
      final next = <String>[];
      for (final prefix in beam) {
        for (final cand in uniq) {
          next.add(prefix.isEmpty ? cand : '$prefix $cand');
        }
      }
      if (next.length <= 6) {
        beam = next;
      } else {
        next.sort((a, b) => scoreCandidate(b).compareTo(scoreCandidate(a)));
        beam = next.sublist(0, 4);
      }
    }
    if (beam.length <= 1) return beam.isEmpty ? '' : beam.first;
    var best = beam.first;
    var bestScore = double.negativeInfinity;
    for (final cand in beam) {
      final sc = scoreCandidate(cand);
      if (sc > bestScore) {
        bestScore = sc;
        best = cand;
      }
    }
    return best;
  }
}
