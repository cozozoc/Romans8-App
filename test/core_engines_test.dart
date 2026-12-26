import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:romans8_app/core/models/bible_book.dart';
import 'package:romans8_app/core/services/bible_repository.dart';
import 'package:romans8_app/core/services/blank_engine.dart';
import 'package:romans8_app/core/services/karaoke_engine.dart';
import 'package:romans8_app/core/services/korean_stt_aligner.dart';
import 'package:romans8_app/core/services/settings_store.dart';
import 'package:romans8_app/core/services/tts_service.dart';
import 'package:romans8_app/core/services/windows_realtime_stt.dart';
import 'package:romans8_app/core/services/windows_whisper_service.dart';
import 'package:romans8_app/core/state/app_controller.dart';

Uint8List _buildPcmWav(List<int> samples, {bool extraChunk = false}) {
  final extraChunkBytes = extraChunk ? 12 : 0; // "LIST" size 4 + 4 bytes body
  final dataBytes = samples.length * 2;
  final totalSize = 12 + 24 + extraChunkBytes + 8 + dataBytes;
  final bd = ByteData(totalSize);
  int o = 0;

  void writeAscii(String s) {
    for (final c in s.codeUnits) {
      bd.setUint8(o++, c);
    }
  }

  writeAscii('RIFF');
  bd.setUint32(o, totalSize - 8, Endian.little);
  o += 4;
  writeAscii('WAVE');

  writeAscii('fmt ');
  bd.setUint32(o, 16, Endian.little);
  o += 4;
  bd.setUint16(o, 1, Endian.little); // PCM
  o += 2;
  bd.setUint16(o, 1, Endian.little); // mono
  o += 2;
  bd.setUint32(o, 16000, Endian.little); // sample rate
  o += 4;
  bd.setUint32(o, 32000, Endian.little); // byte rate
  o += 4;
  bd.setUint16(o, 2, Endian.little); // block align
  o += 2;
  bd.setUint16(o, 16, Endian.little); // bits per sample
  o += 2;

  if (extraChunk) {
    writeAscii('JUNK');
    bd.setUint32(o, 4, Endian.little);
    o += 4;
    o += 4;
  }

  writeAscii('data');
  bd.setUint32(o, dataBytes, Endian.little);
  o += 4;
  for (final s in samples) {
    bd.setInt16(o, s.clamp(-32768, 32767), Endian.little);
    o += 2;
  }
  return bd.buffer.asUint8List();
}

class _FakeRepo extends BibleRepository {
  @override
  Future<List<BibleBook>> loadBooks() async {
    return const [
      BibleBook(
        key: 'romans-8',
        name: '로마서 8장',
        category: 'training',
        itemUnit: '절',
        startVerse: 1,
        endVerse: 2,
        verses: {
          1: '그러므로 이제 그리스도 예수 안에 있는 자에게는 결코 정죄함이 없나니',
          2: '이는 그리스도 예수 안에 있는 생명의 성령의 법이 죄와 사망의 법에서 너를 해방하였음이라',
        },
      ),
      BibleBook(
        key: 'psalms-1',
        name: '시편 1편',
        category: 'bible-memory',
        itemUnit: '절',
        startVerse: 1,
        endVerse: 1,
        verses: {
          1: '복 있는 사람은 악인들의 꾀를 따르지 아니하며 죄인들의 길에 서지 아니하며',
        },
      ),
    ];
  }

  @override
  Future<List<KrvBook>> loadKrvBible() async => const [];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('BlankEngine', () {
    test('splits words and produces deterministic blanks by level', () {
      final words = BlankEngine.splitWords(
        '그러므로 이제 그리스도 예수 안에 있는 자에게는 결코 정죄함이 없나니',
      );
      expect(words.length, 10);

      final lv0 = BlankEngine.pickBlankIndices(words, 0, seedOffset: 1);
      final lv1 = BlankEngine.pickBlankIndices(words, 1, seedOffset: 1);
      final lv3 = BlankEngine.pickBlankIndices(words, 3, seedOffset: 1);
      final lv5 = BlankEngine.pickBlankIndices(words, 5, seedOffset: 1);

      expect(lv0, isEmpty);
      expect(lv1.length, 2);
      expect(lv3.length, 6);
      expect(lv5.length, 10);
      expect(
        BlankEngine.pickBlankIndices(words, 3, seedOffset: 1),
        equals(lv3),
      );
    });

    test('excludes slash separators from blank indices', () {
      final words = BlankEngine.splitWords('믿음 소망 / 사랑은 제일이라');
      final lv5 = BlankEngine.pickBlankIndices(words, 5, seedOffset: 1);
      expect(lv5.contains(2), isFalse);
      expect(lv5.length, 4);
    });

    test('extracts Korean choseong while preserving punctuation', () {
      expect(BlankEngine.extractChoseong('정죄함이'), 'ㅈㅈㅎㅇ');
      expect(BlankEngine.extractChoseong('예수,'), 'ㅇㅅ,');
      expect(BlankEngine.extractChoseong('해방하였음이라!'), 'ㅎㅂㅎㅇㅇㅇㄹ!');
    });
  });

  group('KaraokeEngine', () {
    const sampleVerses = [
      VerseEntry(
        bookKey: 'romans-8',
        verseNum: 1,
        label: '로마서 8장 1절',
        text: '그러므로 이제 그리스도 예수 안에 있는 자에게는 결코 정죄함이 없나니',
      ),
      VerseEntry(
        bookKey: 'romans-8',
        verseNum: 2,
        label: '로마서 8장 2절',
        text: '이는 그리스도 예수 안에 있는 생명의 성령의 법이 죄와 사망의 법에서 너를 해방하였음이라',
      ),
    ];

    test('builds contiguous syllable schedule spanning full duration', () {
      final sched = KaraokeEngine.buildSchedule(sampleVerses, 10000);
      expect(sched.verses.length, 2);
      expect(sched.verses.first.startMs, 0);
      expect(sched.verses.last.endMs, closeTo(10000, 0.01));
      expect(sched.verses[0].endMs, closeTo(sched.verses[1].startMs, 0.01));
      expect(sched.verses[0].words.first.syllables.isNotEmpty, true);
    });

    test('assigns zero duration to trailing punctuation in buildSchedule', () {
      const verses = [
        VerseEntry(verseNum: 1, label: '테스트', text: '믿음, 소망.'),
      ];
      final sched = KaraokeEngine.buildSchedule(verses, 4000);
      final commaSyl = sched.verses.first.words.first.syllables.last;
      expect(commaSyl.char, ',');
      expect(commaSyl.endMs - commaSyl.startMs, 0);
      expect(sched.verses.first.words.last.endMs, closeTo(4000, 0.01));
    });

    test('recommends sensible duration based on syllable count', () {
      final rec = KaraokeEngine.recommendedDurationSeconds(sampleVerses);
      expect(rec, greaterThanOrEqualTo(15));
      expect(rec % 5, 0);
    });

    test('strips Whisper non-speech bracket and paren artifacts', () {
      expect(
        KaraokeEngine.stripWhisperArtifacts('[음악] 그러므로 이제 (박수) 그리스도 [BLANK_AUDIO]'),
        '그러므로 이제 그리스도',
      );
    });

    test('grades passage accurately for spoken Korean text with word indices', () {
      final spoken =
          '그러므로 이제 그리스도 예수 안에 있는 자에게는 결코 정죄함이 없나니 이는 그리스도 예수 안에 있는 생명의 성령의 법이 죄와 사망의 법에서 너를 해방하였음이라';
      final report = KaraokeEngine.gradePassage(
        sampleVerses,
        spoken,
        elapsedSeconds: 12,
      );
      expect(report.passedCount, 2);
      expect(report.overallAccuracy, greaterThanOrEqualTo(0.95));
      expect(report.results.first.isWordMatched(0), isTrue);
      expect(report.results.first.wordTokens.length, 10);
    });

    test('tolerates Korean spacing diffs and minor jamo STT confusion', () {
      final spoken =
          '그러므로이제 그리스도예수 안에있는 자에게는 결코 정제함이 없나니 이는 그리스도 예수 안에 있는 생명의 성령의 법이 죄와 사망의 법에서 너를 해방하였습니다';
      final report = KaraokeEngine.gradePassage(
        sampleVerses,
        spoken,
        elapsedSeconds: 15,
      );
      expect(report.passedCount, 2);
      expect(report.overallAccuracy, greaterThanOrEqualTo(0.90));
    });

    test('does not jump cursor far ahead on 1-syllable word and resyncs skipped verse', () {
      const verses = [
        VerseEntry(
          verseNum: 1,
          label: '1절',
          text: '이 말씀은 전혀 말하지 않은 구절입니다',
        ),
        VerseEntry(
          verseNum: 2,
          label: '2절',
          text: '이는 그리스도 예수 안에 있는 생명의 성령의 법이 죄와 사망의 법에서 너를 해방하였음이라',
        ),
      ];
      // Spoken skips verse 1 completely and starts directly at verse 2.
      const spoken =
          '이는 그리스도 예수 안에 있는 생명의 성령의 법이 죄와 사망의 법에서 너를 해방하였음이라';
      final report =
          KaraokeEngine.gradePassage(verses, spoken, elapsedSeconds: 10);
      expect(report.results[0].passed, isFalse);
      expect(report.results[0].matchedWords, 0);
      expect(report.results[1].passed, isTrue);
      expect(report.results[1].accuracy, 1.0);
    });

    test('returns 0 accuracy for silence or Whisper artifact-only transcript', () {
      final report = KaraokeEngine.gradePassage(
        sampleVerses,
        '[음악] (박수)',
        elapsedSeconds: 5,
      );
      expect(report.overallAccuracy, 0);
      expect(report.passedCount, 0);
      expect(report.spokenTranscript, isEmpty);
    });

    test('handles long multi-part training lessons over 120 chars', () {
      const verses = [
        VerseEntry(
          verseNum: 1,
          label: '1과',
          text:
              '네가 만일 네 입으로 예수를 주로 시인하며 또 하나님께서 그를 죽은 자 가운데서 살리신 것을 네 마음에 믿으면 구원을 받으리라 사람이 마음으로 믿어 의에 이르고 입으로 시인하여 구원에 이르느니라 / 시몬 베드로가 대답하여 이르되 주는 그리스도시요 살아 계신 하나님의 아들이시니이다',
        ),
        VerseEntry(
          verseNum: 2,
          label: '2과',
          text:
              '그러므로 우리는 긍휼하심을 받고 때를 따라 돕는 은혜를 얻기 위하여 은혜의 보좌 앞에 담대히 나아갈 것이니라',
        ),
      ];
      final spoken = '${verses[0].text.replaceAll(' / ', ' ')} ${verses[1].text}';
      final report =
          KaraokeEngine.gradePassage(verses, spoken, elapsedSeconds: 45);
      expect(report.passedCount, 2);
      expect(report.overallAccuracy, greaterThanOrEqualTo(0.95));
    });
  });

  group('WindowsWhisperService.isWavSilent', () {
    test('detects pure silence and short WAV buffers', () {
      final silent = _buildPcmWav(List<int>.filled(3200, 0));
      expect(WindowsWhisperService.isWavSilent(silent), isTrue);

      final tooShort = _buildPcmWav(List<int>.filled(400, 10000));
      expect(WindowsWhisperService.isWavSilent(tooShort), isTrue);
    });

    test('detects non-silent audio even with extra RIFF subchunk', () {
      final loudSamples = List<int>.generate(3200, (i) => i.isEven ? 6000 : -6000);
      final wav = _buildPcmWav(loudSamples, extraChunk: true);
      expect(WindowsWhisperService.isWavSilent(wav), isFalse);
    });
  });

  group('SettingsStore & AppController', () {
    test('migrates legacy romans8 key and persists best accuracy', () async {
      SharedPreferences.setMockInitialValues({
        'bookKey': 'romans8',
        'verseBestAccuracy': '{"romans-8:1":88}',
      });
      final store = SettingsStore();
      final loaded = await store.load();
      expect(loaded.bookKey, AppSettings.defaultBookKey);
      expect(loaded.verseBestAccuracy['romans-8:1'], 88);
    });

    test('tracks bookmarks across books and updates only higher accuracy', () async {
      SharedPreferences.setMockInitialValues({});
      final ctrl = AppController(repository: _FakeRepo());
      await ctrl.init();

      await ctrl.toggleBookmark('romans-8', 1);
      await ctrl.toggleBookmark('psalms-1', 1);
      expect(ctrl.bookmarkedEntries.length, 2);

      await ctrl.recordVerseAccuracy('romans-8', 1, 0.85);
      expect(ctrl.bestAccuracyFor('romans-8', 1), 85);
      await ctrl.recordVerseAccuracy('romans-8', 1, 0.60);
      expect(ctrl.bestAccuracyFor('romans-8', 1), 85);
      expect(ctrl.masteredCountFor(ctrl.selectedVerses), 1);
    });

    test('persists TTS settings and falls back invalid repeat count to 1',
        () async {
      SharedPreferences.setMockInitialValues({
        'ttsSpeed': 1.4,
        'ttsRepeatCount': 7,
        'ttsReadLabel': true,
        'ttsVoiceName': 'Microsoft Heami - Korean',
      });
      final store = SettingsStore();
      final loaded = await store.load();
      expect(loaded.ttsSpeed, 1.4);
      expect(loaded.ttsRepeatCount, 1);
      expect(loaded.ttsReadLabel, isTrue);
      expect(loaded.ttsVoiceName, 'Microsoft Heami - Korean');

      await store.save(loaded.copyWith(
        blankLevel: 0,
        ttsRepeatCount: 0,
        ttsSpeed: 2.5,
        practiceInputMode: PracticeInputMode.keyboard,
        whisperModelTier: WhisperModelTier.accurate,
      ));
      final reloaded = await store.load();
      expect(reloaded.blankLevel, 0);
      expect(reloaded.ttsRepeatCount, 0);
      expect(reloaded.ttsSpeed, 1.6);
      expect(reloaded.practiceInputMode, PracticeInputMode.keyboard);
      expect(reloaded.whisperModelTier, WhisperModelTier.accurate);
    });

    test('phonetic Korean voice grading accurately scores real STT output', () {
      expect(
        KaraokeEngine.toPhoneticKorean('복있는'),
        KaraokeEngine.toPhoneticKorean('보긴는'),
      );
      expect(
        KaraokeEngine.toPhoneticKorean('악인들의'),
        KaraokeEngine.toPhoneticKorean('아긴들의'),
      );
      expect(
        KaraokeEngine.toPhoneticKorean('앉지'),
        KaraokeEngine.toPhoneticKorean('안찌'),
      );
      expect(
        KaraokeEngine.toPhoneticKorean('없나니'),
        KaraokeEngine.toPhoneticKorean('엄나니'),
      );
      expect(
        KaraokeEngine.toPhoneticKorean('같이'),
        KaraokeEngine.toPhoneticKorean('가치'),
      );

      const psalm1 = [
        VerseEntry(
          bookKey: 'psalms-1',
          verseNum: 1,
          label: '시편 1편 1절',
          text: '복 있는 사람은 악인들의 꾀를 따르지 아니하며 죄인들의 길에 서지 아니하며 오만한 자들의 자리에 앉지 아니하고',
        ),
        VerseEntry(
          bookKey: 'psalms-1',
          verseNum: 3,
          label: '시편 1편 3절',
          text: '그는 시냇가에 심은 나무가 철을 따라 열매를 맺으며 그 잎사귀가 마르지 아니함 같으니 그가 하는 모든 일이 다 형통하리로다',
        ),
      ];
      // Typical raw Korean STT output with liaison, nasalization, and vowel shifts.
      const spoken =
          '보긴는 사람은 아긴들의 궤를 따르지 아니하며 제인들의 기레 서지 아니하며 오만환 자들의 자리에 안지 아니하고 '
          '그는 신액가에 심은 나무가 처를 따라 열매를 매즈며 그 입사귀가 마르지 아니함 가트니 그가 하는 모든 이리 다 형통하리로다';
      final report = KaraokeEngine.gradePassage(
        psalm1,
        spoken,
        elapsedSeconds: 20,
      );
      expect(report.passedCount, 2);
      expect(report.overallAccuracy, greaterThanOrEqualTo(0.95));
    });

    test('strict keyboard grading rejects typos while ignoring punctuation',
        () {
      expect(KaraokeEngine.isWordExactMatch('없나니', '없나니,'), isTrue);
      expect(KaraokeEngine.isWordExactMatch('정제함이', '정죄함이'), isFalse);

      const verses = [
        VerseEntry(
          bookKey: 'romans-8',
          verseNum: 1,
          label: '로마서 8장 1절',
          text: '그러므로 이제 그리스도 예수 안에 있는 자에게는 결코 정죄함이 없나니',
        ),
      ];
      final withTypo =
          '그러므로 이제 그리스도 예수 안에 있는 자에게는 결코 정제함이 없나니';
      final voiceReport =
          KaraokeEngine.gradePassage(verses, withTypo, elapsedSeconds: 5);
      final keyReport = KaraokeEngine.gradePassage(
        verses,
        withTypo,
        elapsedSeconds: 5,
        strict: true,
      );
      expect(voiceReport.overallAccuracy, 1.0);
      expect(keyReport.overallAccuracy, closeTo(0.9, 0.001));
    });
  });

  group('TtsService', () {
    test('maps speed multipliers to normalized native rates safely', () {
      expect(TtsService.toNativeRate(0.8), closeTo(0.4, 0.001));
      expect(TtsService.toNativeRate(1.0), closeTo(0.5, 0.001));
      expect(TtsService.toNativeRate(1.4), closeTo(0.7, 0.001));
      expect(TtsService.toNativeRate(0.1), closeTo(0.15, 0.001));
      expect(TtsService.toNativeRate(3.0), closeTo(0.95, 0.001));
    });

    test('prepares verse text for natural Korean speech', () {
      const verse = VerseEntry(
        bookKey: 'training-1',
        verseNum: 1,
        label: '1과 구원의 확신 (요 5:24)',
        text: '믿음은 바라는 것들의 실상이요 / 보이지 않는 것들의 증거니',
      );
      expect(
        TtsService.prepareTextForSpeech(verse, readLabel: false),
        '믿음은 바라는 것들의 실상이요. 보이지 않는 것들의 증거니',
      );
      expect(
        TtsService.prepareTextForSpeech(verse, readLabel: true),
        '1과 구원의 확신. 믿음은 바라는 것들의 실상이요. 보이지 않는 것들의 증거니',
      );
    });

    test('formats Korean voice displayName cleanly', () {
      const voice = TtsVoiceInfo(
        name: 'Microsoft SunHi Online - Korean (Korea)',
        locale: 'ko-KR',
      );
      expect(voice.displayName, 'SunHi Online');
    });
  });

  group('2-syllable Korean STT matching & audio helpers', () {
    test('matches 꾀를 vs 끼를 in voice mode but rejects in strict keyboard mode',
        () {
      const psalm1v1 = [
        VerseEntry(
          bookKey: 'psalms-1',
          verseNum: 1,
          label: '시편 1편 1절',
          text: '복 있는 사람은 악인들의 꾀를 따르지 아니하며',
        ),
      ];
      const spoken = '복 있는 사람은 악인들의 끼를 따르지 아니하며';
      final voice =
          KaraokeEngine.gradePassage(psalm1v1, spoken, elapsedSeconds: 5);
      final strict = KaraokeEngine.gradePassage(
        psalm1v1,
        spoken,
        elapsedSeconds: 5,
        strict: true,
      );
      expect(voice.overallAccuracy, 1.0);
      expect(strict.overallAccuracy, closeTo(6 / 7, 0.001));
    });

    test('rejects unrelated 2-syllable onset or multi-jamo mismatches', () {
      const target = [
        VerseEntry(
          bookKey: 'test',
          verseNum: 1,
          label: '테스트 1절',
          text: '복이 있는 사람',
        ),
      ];
      final wrongOnset = KaraokeEngine.gradePassage(
        target,
        '고기 없는 사람',
        elapsedSeconds: 2,
      );
      // Only "사람" should match ("고기" != "복이" onset, "없는" != "있는" 4/6).
      expect(wrongOnset.results.first.matchedWords, 1);
    });

    test('normalizes quiet PCM WAV and adds leading/trailing silence padding',
        () {
      final quiet = List<int>.generate(1600, (i) => i.isEven ? 1200 : -1200);
      final wav = _buildPcmWav(quiet);
      final processed = WindowsWhisperService.normalizeAndPadWav(wav);
      // 100ms lead (1600) + 1600 original + 400ms trail (6400) = 9600 samples.
      expect(processed.length, 44 + 9600 * 2);
      final bd = ByteData.sublistView(processed);
      expect(bd.getUint32(4, Endian.little), 36 + 9600 * 2);
      expect(bd.getUint32(40, Endian.little), 9600 * 2);
      // Leading pad stays zero; boosted peak reaches ~16× (19200).
      expect(bd.getInt16(44, Endian.little), 0);
      expect(bd.getInt16(44 + 1600 * 2, Endian.little), 19200);
      // Trailing pad stays zero.
      expect(bd.getInt16(processed.length - 2, Endian.little), 0);

      // Non-PCM payload fails open unchanged.
      final garbage = Uint8List.fromList([1, 2, 3, 4, 5]);
      expect(WindowsWhisperService.normalizeAndPadWav(garbage), same(garbage));
    });

    test('WindowsRealtimeSttService helpers convert, normalize, and clean tags',
        () {
      final pcmBytes = Uint8List(4);
      final bd = ByteData.sublistView(pcmBytes);
      bd.setInt16(0, 3276, Endian.little);
      bd.setInt16(2, -3276, Endian.little);
      final floats = WindowsRealtimeSttService.pcm16ToFloat32(pcmBytes);
      expect(floats.length, 2);
      expect(floats[0], closeTo(0.1, 0.002));
      expect(WindowsRealtimeSttService.computeRms(floats), closeTo(0.1, 0.002));

      final norm = WindowsRealtimeSttService.normalizePcmSamples(floats);
      expect(norm[0], closeTo(0.6, 0.01)); // capped at maxGain 6.0x

      expect(
        WindowsRealtimeSttService.cleanRealtimeText(
          '<|ko|><|NEUTRAL|> 복 있는 사람은 [음악] ',
        ),
        '복 있는 사람은',
      );
      expect(
        WindowsRealtimeSttService.combineSegments(['복 있는', '사람은'], '악인들의'),
        '복 있는 사람은 악인들의',
      );
    });

    test('persists windowsSttEngine with SenseVoice realtime default',
        () async {
      SharedPreferences.setMockInitialValues({});
      final store = SettingsStore();
      final initial = await store.load();
      expect(initial.windowsSttEngine, WindowsSttEngine.senseVoiceRealtime);

      await store.save(initial.copyWith(
        windowsSttEngine: WindowsSttEngine.zipformerStreaming,
      ));
      final reloaded = await store.load();
      expect(reloaded.windowsSttEngine, WindowsSttEngine.zipformerStreaming);
    });
  });

  group('KaraokeEngine.trackReadingCursor', () {
    const v1 = VerseEntry(
      bookKey: 'psalms-1',
      verseNum: 1,
      label: '시편 1편 1절',
      text: '복 있는 사람은 악인들의 꾀를 따르지 아니하며',
    );
    const v2 = VerseEntry(
      bookKey: 'psalms-1',
      verseNum: 2,
      label: '시편 1편 2절',
      text: '오직 여호와의 율법을 즐거워하여 그의 율법을 주야로 묵상하는도다',
    );

    test('advances word cursor smoothly on partial Korean speech', () {
      final s0 = KaraokeEngine.trackReadingCursor(v1, '');
      expect(s0.verseComplete, isFalse);
      expect(s0.matchedWords, 0);
      expect(s0.nextWordIdx, 0);

      final s1 = KaraokeEngine.trackReadingCursor(v1, '보긴는 사람은');
      expect(s1.verseComplete, isFalse);
      expect(s1.matchedWords, 3);
      expect(s1.readWordIndices, {0, 1, 2});
      expect(s1.nextWordIdx, 3); // "악인들의"
    });

    test('matches phonetic 꾀를/끼를 and marks verse complete cleanly', () {
      final done = KaraokeEngine.trackReadingCursor(
        v1,
        '복 있는 사람은 악인들의 끼를 따르지 아니하며',
        nextVerse: v2,
      );
      expect(done.verseComplete, isTrue);
      expect(done.matchedWords, 7);
      expect(done.nextWordIdx, -1);
    });

    test('detects spillover into next verse without dropping next-verse words',
        () {
      final clean = KaraokeEngine.normalizeKorean(
        '복 있는 사람은 악인들의 꾀를 따르지 아니하며 오직 여호와의 율법을',
      );
      final r1 = KaraokeEngine.trackReadingCursor(v1, clean, nextVerse: v2);
      expect(r1.verseComplete, isTrue);
      final tail = clean.substring(r1.consumedNormChars);
      final r2 = KaraokeEngine.trackReadingCursor(v2, tail);
      expect(r2.matchedWords, 3); // 오직, 여호와의, 율법을
      expect(r2.nextWordIdx, 3); // 즐거워하여
    });
  });

  group('KrvBook & 66-book Bible support', () {
    test('parses chapter keys and formats Korean chapter units', () {
      expect(KrvBook.parseChapterKey('krv-psalms-23'), ('psalms', 23));
      expect(KrvBook.parseChapterKey('krv-1corinthians-13'), ('1corinthians', 13));
      expect(KrvBook.parseChapterKey('romans-8'), isNull);

      const ps = KrvBook(
        id: 'psalms',
        name: '시편',
        abbr: '시',
        testament: 'ot',
        chapters: [
          ['복 있는 사람은'],
        ],
      );
      expect(ps.chapterUnit, '편');
      expect(ps.chapterTitle(1), '시편 1편');
      final cb = ps.toChapterBook(1);
      expect(cb.key, 'krv-psalms-1');
      expect(cb.category, 'bible-ot');
      expect(cb.verses[1], '복 있는 사람은');
    });

    test('steps across chapters and book boundaries and resolves bookmarks',
        () async {
      SharedPreferences.setMockInitialValues({});
      final ctrl = AppController(repository: _FakeKrvRepo());
      await ctrl.init();

      await ctrl.selectKrvChapter('genesis', 2);
      expect(ctrl.currentBook.name, '창세기 2장');
      expect(ctrl.isCurrentBookKrv, isTrue);

      await ctrl.stepKrvChapter(1);
      expect(ctrl.currentBook.name, '출애굽기 1장');

      await ctrl.stepKrvChapter(-1);
      expect(ctrl.currentBook.name, '창세기 2장');

      await ctrl.toggleBookmark('krv-exodus-1', 1);
      await ctrl.recordVerseAccuracy('krv-genesis-2', 1, 0.9);
      expect(ctrl.masteredCountForKrvBook('genesis'), 1);
      expect(ctrl.masteredCountForKrvChapter('genesis', 2), 1);
      expect(ctrl.bookmarkedEntries.single.label, '출애굽기 1장 1절');
    });

    test('loads real bundled 1961 KRV 66-book JSON asset completely', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final repo = BibleRepository();
      final krv = await repo.loadKrvBible();
      expect(krv.length, 66);
      final chapters = krv.fold<int>(0, (s, b) => s + b.chapterCount);
      final verses = krv.fold<int>(0, (s, b) => s + b.totalVerses);
      expect(chapters, 1189);
      expect(verses, 31102);
      expect(krv.first.name, '창세기');
      expect(krv.first.chapters.first.first, contains('태초에 하나님이'));
      expect(krv.last.name, '요한계시록');
      expect(krv.last.chapters.last.last, contains('아멘'));
    });

    test('RealtimeSttDiagnostics computes capture rate ratio and formats report',
        () {
      const diag = RealtimeSttDiagnostics(
        engine: WindowsSttEngine.senseVoiceRealtime,
        vadLoaded: false,
        vadError: 'onnx init failed',
        chunks: 40,
        totalSamples: 16000 * 15, // 15s at 16kHz mono
        elapsedMs: 5000, // 5s wall-clock -> 3.00x (e.g., 48kHz mismatch)
        peak: 0.42,
        avgRms: 0.0812,
        clippedSamples: 3,
        segmentsCommitted: 2,
        lastSegmentSamples: 32000,
        maxSegmentSamples: 64000,
        minChunkBytes: 3200,
        maxChunkBytes: 6400,
      );

      expect(diag.elapsedSec, closeTo(5.0, 0.001));
      expect(diag.capturedSec, closeTo(15.0, 0.001));
      expect(diag.rateRatio, closeTo(3.0, 0.001));
      expect(diag.lastSegmentSec, closeTo(2.0, 0.001));
      expect(diag.maxSegmentSec, closeTo(4.0, 0.001));
      expect(diag.toCompactLine(), contains('3.00x'));
      expect(diag.toCompactLine(), contains('에너지 VAD 대체'));

      final report = diag.formatReport(
        verseLabel: '시편 1편 1절',
        originalText: '복 있는 사람은',
        recognizedText: '보기는 사람은',
        accuracy: 0.72,
      );
      expect(report, contains('[구절] 시편 1편 1절'));
      expect(report, contains('[원문] 복 있는 사람은'));
      expect(report, contains('[인식] 보기는 사람은'));
      expect(report, contains('[점수] 72%'));
      expect(report, contains('onnx init failed'));
      expect(report, contains('비율 3.00x'));
      expect(report, contains('클리핑 3샘플'));
      expect(report, contains('확정구간 2회'));
    });

    test('StreamingAgc boosts quiet speech, ignores silence, and prevents clipping',
        () {
      // Quiet 100%-volume desktop mic speech (matching real Isaiah 62:1 report).
      final quietSpeech = Float32List(512);
      for (int i = 0; i < quietSpeech.length; i++) {
        quietSpeech[i] = (i.isEven ? 1.0 : -1.0) * 0.0056;
      }
      final agc = StreamingAgc();
      Float32List out = Float32List(0);
      for (int c = 0; c < 8; c++) {
        out = agc.process(quietSpeech);
      }
      final outRms = WindowsRealtimeSttService.computeRms(out);
      expect(agc.currentGain, greaterThan(10.0));
      expect(outRms, greaterThan(0.065));
      expect(outRms, lessThan(0.12));

      // Pure room noise should not pump gain upward.
      final noise = Float32List(512);
      for (int i = 0; i < noise.length; i++) {
        noise[i] = (i.isEven ? 1.0 : -1.0) * 0.0005;
      }
      final noiseAgc = StreamingAgc();
      final initial = noiseAgc.currentGain;
      final noiseOut = noiseAgc.process(noise);
      expect(noiseAgc.currentGain, initial);
      expect(WindowsRealtimeSttService.computeRms(noiseOut), lessThan(0.005));

      // Loud headset mic must immediately reduce gain and avoid hard clipping.
      final loud = Float32List(512);
      for (int i = 0; i < loud.length; i++) {
        loud[i] = (i.isEven ? 1.0 : -1.0) * 0.85;
      }
      final loudAgc = StreamingAgc();
      final loudOut = loudAgc.process(loud);
      double loudPeak = 0.0;
      for (final s in loudOut) {
        if (s.abs() > loudPeak) loudPeak = s.abs();
      }
      expect(loudAgc.currentGain, lessThanOrEqualTo(1.15));
      expect(loudPeak, lessThan(0.99));

      // High-crest spike (Peak 0.383, RMS ~0.0148) must still boost body safely.
      final spiky = Float32List(512);
      for (int i = 0; i < spiky.length; i++) {
        spiky[i] = i == 0 ? 0.383 : (i.isEven ? 0.010 : -0.010);
      }
      final spikeAgc = StreamingAgc();
      final spikeOut = spikeAgc.process(spiky);
      double spikePeak = 0.0;
      for (final s in spikeOut) {
        if (s.abs() > spikePeak) spikePeak = s.abs();
      }
      expect(spikePeak, lessThan(0.99));
      expect(spikeAgc.currentGain, lessThanOrEqualTo(0.92 / 0.383 + 0.01));

      // Post-AGC fields format cleanly in diagnostics report.
      const diag = RealtimeSttDiagnostics(
        engine: WindowsSttEngine.senseVoiceRealtime,
        vadLoaded: true,
        chunks: 100,
        totalSamples: 160000,
        elapsedMs: 10000,
        peak: 0.053,
        avgRms: 0.0056,
        postAgcPeak: 0.72,
        postAgcRms: 0.082,
        avgGain: 12.8,
        maxGain: 16.0,
      );
      final report = diag.formatReport();
      expect(report, contains('원음 Peak 0.053'));
      expect(report, contains('AGC 후 Peak 0.720'));
      expect(report, contains('평균 12.8x'));
      expect(diag.toCompactLine(), contains('AGC 0.72'));
    });

    test('KaraokeEngine prevents short-prefix teleport on real Isaiah 62:1 transcripts',
        () {
      const isaiah62v1 = [
        VerseEntry(
          bookKey: 'krv-isaiah-62',
          verseNum: 1,
          label: '이사야 62장 1절',
          text:
              '나는 시온의 공의가 빛 같이, 예루살렘의 구원이 횃불 같이 나타나도록 시온을 위하여 잠잠하지 아니하며 예루살렘을 위하여 쉬지 아니할 것인즉',
        ),
      ];

      // Real Zipformer output: "시온의"(시오늬) must NOT fuzzy-match "시온을"(시오느)
      // or short-prefix jump 25 chars ahead and wipe out the middle recognized words.
      const zipformerSpoken =
          '나는 시원이 01까 치. 예루살렘의 구원이 뿔뿔같이 나타나도록 시온을 위하여 잠잠하지 안 할 것인지';
      final zipReport = KaraokeEngine.gradePassage(
        isaiah62v1,
        zipformerSpoken,
        elapsedSeconds: 30,
      );
      expect(zipReport.overallAccuracy, greaterThanOrEqualTo(0.50));
      expect(zipReport.overallAccuracy, lessThan(0.75));

      // Real SenseVoice output stays at ~95%.
      const senseVoiceSpoken =
          '시 온의 공 예가 빚 같이 예루살렘 의 구 원이 햇불 같이 나타나 도록 시온 을 위하 여 잠잠 하지 아니 하며 예루살렘을 위하여 쉬지 아니할 것인지즉';
      final svReport = KaraokeEngine.gradePassage(
        isaiah62v1,
        senseVoiceSpoken,
        elapsedSeconds: 22,
      );
      expect(svReport.overallAccuracy, greaterThanOrEqualTo(0.94));
    });

    test('KoreanSttAligner handles hallucinations, numbers, double-codas, wrong/missing diff, and N-best',
        () {
      // Preserves legitimate 3-fold biblical repeat; collapses 4+ loop and U+FFFD.
      expect(
        KoreanSttAligner.cleanWhisperHallucinations('거룩하다 거룩하다 거룩하다'),
        '거룩하다 거룩하다 거룩하다',
      );
      expect(
        KoreanSttAligner.cleanWhisperHallucinations(
          '예수님\uFFFD 예수님 예수님 예수님 예수님 아멘',
        ),
        '예수님 아멘',
      );

      // Arabic numerals emitted by SenseVoice ITN match Korean Bible text.
      expect(
        KoreanSttAligner.expandDigitsInWord('12제자', '열두제자를부르시니'),
        '열두제자',
      );
      expect(
        KoreanSttAligner.expandDigitsInWord('40주', '사십주사십야를금식'),
        '사십주',
      );
      expect(
        KoreanSttAligner.expandDigitsInWord(
          KoreanSttAligner.cleanWord('5,000명'),
          '오천명쯤되더라',
        ),
        '오천명',
      );
      expect(
        KoreanSttAligner.expandDigitsInWord('6월', '유월에'),
        '유월',
      );
      expect(
        KoreanSttAligner.expandDigitsInWord('666', '그수는육백륙십륙이니라'),
        '육백륙십륙',
      );

      // Single-verse ITN number sentence scores 100% via DP aligner.
      const numVerse = [
        VerseEntry(
          bookKey: 'matthew-4',
          verseNum: 2,
          label: '마태복음 4장 2절',
          text: '사십 일을 밤낮으로 금식하신 후에 주리신지라',
        ),
      ];
      final numReport = KaraokeEngine.gradePassage(
        numVerse,
        '40 일을 밤낮으로 금식하신 후에 주리신지라',
        elapsedSeconds: 5,
      );
      expect(numReport.overallAccuracy, 1.0);

      // Double-coda & hieut phonological rules.
      final doubleCoda = KoreanSttAligner.alignSpeechToVerse(
        '밟고 읽고 좋다',
        '밥꼬 일꼬 조타',
      );
      expect(doubleCoda.okCount, 3);
      expect(doubleCoda.wrongCount, 0);
      expect(doubleCoda.missingCount, 0);

      // Real PR #13 SenseVoice Isaiah 62:1 transcript hits 100%.
      final isaiahPr13 = KoreanSttAligner.alignSpeechToVerse(
        '나는 시온의 공의가 빛 같이, 예루살렘의 구원이 횃불 같이 나타나도록 시온을 위하여 잠잠하지 아니하며 예루살렘을 위하여 쉬지 아니할 것인즉',
        '나는 시온의 공이가 빛 같이. 예루살렘의 구원이 횟불 같이 나타나도록. 시온을 위하여 잠잠하지 아니하며. 예루살렘 을 위하 여 쉬지 아니할 것 인 즉.',
      );
      expect(isaiahPr13.okCount, isaiahPr13.totalWords);

      // Wrong vs missing classification (first word omitted, one word misread).
      final diffRes = KoreanSttAligner.alignSpeechToVerse(
        '복 있는 사람은 악인의 꾀를 좇지 아니하며',
        '있는 사람은 악인의 배를 좇지 아니하며',
      );
      expect(diffRes.words[0].status, AlignedWordStatus.missing);
      expect(diffRes.words[4].status, AlignedWordStatus.wrong);
      expect(diffRes.words[4].spokenFragment, '배를');

      // N-best selector prefers exact biblical wording among phonetic near-ties.
      final best = KoreanSttAligner.selectBestTranscript(
        '나는 시온의 공의가 빛 같이',
        [
          ['나는 시온의 공예가 빚 같이', '나는 시온의 공의가 빛 같이'],
        ],
      );
      expect(best, '나는 시온의 공의가 빛 같이');
    });
  });
}

class _FakeKrvRepo extends BibleRepository {
  @override
  Future<List<BibleBook>> loadBooks() async => const [
        BibleBook(
          key: 'romans-8',
          name: '로마서 8장',
          category: 'training',
          itemUnit: '절',
          startVerse: 1,
          endVerse: 1,
          verses: {1: '그러므로 이제'},
        ),
      ];

  @override
  Future<List<KrvBook>> loadKrvBible() async => const [
        KrvBook(
          id: 'genesis',
          name: '창세기',
          abbr: '창',
          testament: 'ot',
          chapters: [
            ['태초에 하나님이 천지를 창조하시니라'],
            ['천지와 만물이 다 이루니라'],
          ],
        ),
        KrvBook(
          id: 'exodus',
          name: '출애굽기',
          abbr: '출',
          testament: 'ot',
          chapters: [
            ['야곱과 함께 각각 권속을 데리고 애굽에 이른 이스라엘 아들들의 이름은 이러하니'],
          ],
        ),
      ];
}
