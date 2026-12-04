import 'package:flutter_test/flutter_test.dart';
import 'package:romans8_app/core/models/bible_book.dart';
import 'package:romans8_app/core/services/blank_engine.dart';
import 'package:romans8_app/core/services/karaoke_engine.dart';

void main() {
  group('BlankEngine', () {
    test('splits words and produces deterministic blanks by level', () {
      final words = BlankEngine.splitWords(
        '그러므로 이제 그리스도 예수 안에 있는 자에게는 결코 정죄함이 없나니',
      );
      expect(words.length, 10);

      final lv1 = BlankEngine.pickBlankIndices(words, 1, seedOffset: 1);
      final lv3 = BlankEngine.pickBlankIndices(words, 3, seedOffset: 1);
      final lv5 = BlankEngine.pickBlankIndices(words, 5, seedOffset: 1);

      expect(lv1.length, 2);
      expect(lv3.length, 6);
      expect(lv5.length, 10);
      expect(
        BlankEngine.pickBlankIndices(words, 3, seedOffset: 1),
        equals(lv3),
      );
    });
  });

  group('KaraokeEngine', () {
    const sampleVerses = [
      VerseEntry(
        verseNum: 1,
        label: '로마서 8장 1절',
        text: '그러므로 이제 그리스도 예수 안에 있는 자에게는 결코 정죄함이 없나니',
      ),
      VerseEntry(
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

    test('grades passage accurately for spoken Korean text', () {
      final spoken =
          '그러므로 이제 그리스도 예수 안에 있는 자에게는 결코 정죄함이 없나니 이는 그리스도 예수 안에 있는 생명의 성령의 법이 죄와 사망의 법에서 너를 해방하였음이라';
      final report = KaraokeEngine.gradePassage(
        sampleVerses,
        spoken,
        elapsedSeconds: 12,
      );
      expect(report.passedCount, 2);
      expect(report.overallAccuracy, greaterThanOrEqualTo(0.95));
    });
  });
}
