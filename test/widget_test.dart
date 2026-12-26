import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:romans8_app/core/models/bible_book.dart';
import 'package:romans8_app/core/services/bible_repository.dart';
import 'package:romans8_app/core/services/blank_engine.dart';
import 'package:romans8_app/core/services/karaoke_engine.dart';
import 'package:romans8_app/core/state/app_controller.dart';
import 'package:romans8_app/features/memorize/memorize_screen.dart';
import 'package:romans8_app/features/read/read_aloud_screen.dart';
import 'package:romans8_app/features/timed/timed_result_screen.dart';
import 'package:romans8_app/features/timed/timed_screen.dart';
import 'package:romans8_app/main.dart';

class _FakeBibleRepository extends BibleRepository {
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
          1: '복 있는 사람은 악인들의 꾀를 따르지 아니하며',
        },
      ),
    ];
  }

  @override
  Future<List<KrvBook>> loadKrvBible() async => const [
        KrvBook(
          id: 'psalms',
          name: '시편',
          abbr: '시',
          testament: 'ot',
          chapters: [
            ['복 있는 사람은 악인의 꾀를 좇지 아니하며'],
            ['어찌하여 열방이 분노하며'],
          ],
        ),
        KrvBook(
          id: 'romans',
          name: '로마서',
          abbr: '롬',
          testament: 'nt',
          chapters: [
            ['예수 그리스도의 종 바울은'],
          ],
        ),
      ];
}

void main() {
  testWidgets(
      'Home desktop studio renders hero, library filters, time controls, and bookmarks',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues({});
    final controller = AppController(repository: _FakeBibleRepository());
    await controller.init();
    await controller.toggleBookmark('romans-8', 1);

    await tester.pumpWidget(Romans8App(controller: controller));
    await tester.pumpAndSettle();

    expect(find.text('말씀암송'), findsOneWidget);
    expect(find.text('빈칸 · 암송 연습'), findsOneWidget);
    expect(find.text('소리내어 읽기'), findsOneWidget);
    expect(find.text('말씀 서재'), findsOneWidget);
    expect(find.text('북마크 모음 암송'), findsOneWidget);
    expect(find.text('읽기'), findsOneWidget);

    await tester.ensureVisible(find.text('전체 누적 보기'));
    await tester.pumpAndSettle();
    expect(find.text('전체 누적 보기'), findsOneWidget);
    expect(find.text('한 절씩 보기'), findsOneWidget);

    await tester.ensureVisible(find.text('+30초'));
    await tester.tap(find.text('+30초'));
    await tester.pumpAndSettle();
    expect(controller.settings.timedTotalSeconds, 390);

    await tester.tap(find.text('성경암송').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('시편 1편'));
    await tester.pumpAndSettle();
    expect(controller.currentBook.key, 'psalms-1');
  });

  testWidgets('Home mobile layout navigates cleanly between tabs',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues({});
    final controller = AppController(repository: _FakeBibleRepository());
    await controller.init();

    await tester.pumpWidget(Romans8App(controller: controller));
    await tester.pumpAndSettle();

    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.text('소리내어 읽기'), findsOneWidget);
    await tester.tap(find.text('서재'));
    await tester.pumpAndSettle();
    expect(find.text('말씀 서재'), findsOneWidget);
    await tester.tap(find.text('시편 1편'));
    await tester.pumpAndSettle();
    expect(controller.currentBook.key, 'psalms-1');

    await tester.tap(find.text('북마크'));
    await tester.pumpAndSettle();
    expect(find.text('아직 저장된 북마크가 없습니다'), findsOneWidget);

    await controller.toggleBookmark('romans-8', 1);
    await tester.pumpAndSettle();
    expect(find.text('북마크 모음 암송'), findsOneWidget);
    expect(find.text('빈칸 암송'), findsOneWidget);
    expect(find.text('시간 완주'), findsOneWidget);
    expect(find.text('읽기'), findsOneWidget);
  });

  testWidgets(
      'MemorizeScreen supports verse strip, choseong quick toggle, and settings sheet with Lv.0..5',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues({});
    final controller = AppController(repository: _FakeBibleRepository());
    await controller.init();

    await tester.pumpWidget(
      MaterialApp(home: MemorizeScreen(controller: controller)),
    );
    await tester.pumpAndSettle();

    expect(find.text('듣기'), findsOneWidget);
    expect(find.text('1절'), findsAtLeastNWidgets(1));
    expect(find.text('2절'), findsOneWidget);

    await tester.tap(find.text('2절'));
    await tester.pumpAndSettle();
    expect(find.text('2절 (2/2)'), findsOneWidget);

    await tester.tap(find.text('초성'));
    await tester.pumpAndSettle();
    expect(find.textContaining('· ·'), findsNothing);

    await tester.tap(find.byTooltip('연습 설정'));
    await tester.pumpAndSettle();
    expect(find.text('연습 설정'), findsOneWidget);
    expect(find.text('Lv.0'), findsOneWidget);

    await tester.tap(find.text('Lv.0'));
    await tester.pumpAndSettle();
    expect(controller.settings.blankLevel, 0);

    await tester.tap(find.text('Lv.5'));
    await tester.pumpAndSettle();
    expect(controller.settings.blankLevel, 5);
  });

  testWidgets(
      'TimedResultScreen displays gauge report, transcript, and retry missed verses button',
      (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    final controller = AppController(repository: _FakeBibleRepository());
    await controller.init();
    final verses = controller.selectedVerses;
    final report = KaraokeEngine.gradePassage(
      verses,
      verses.first.text,
      elapsedSeconds: 20,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: TimedResultScreen(controller: controller, report: report),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('완주 리포트'), findsOneWidget);
    expect(find.text('인식된 전체 음성 보기'), findsOneWidget);
    expect(find.text('보완 필요 1구절만 집중 암송'), findsOneWidget);

    await tester.tap(find.text('인식된 전체 음성 보기'));
    await tester.pumpAndSettle();
    expect(find.text(verses.first.text), findsOneWidget);

    String? copied;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String?;
      }
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    expect(find.text('인식 내용 복사'), findsOneWidget);
    await tester.tap(find.text('인식 내용 복사'));
    await tester.pumpAndSettle();
    expect(copied, verses.first.text);
  });

  testWidgets(
      'ReadAloudScreen renders voice-tracked reading cursor and navigates verses',
      (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    final controller = AppController(repository: _FakeBibleRepository());
    await controller.init();

    await tester.pumpWidget(
      MaterialApp(home: ReadAloudScreen(controller: controller)),
    );
    await tester.pumpAndSettle();

    expect(find.text('소리내어 읽기 · 읽음 0/2절'), findsOneWidget);
    expect(find.text('마이크로 읽기 시작'), findsOneWidget);
    expect(find.text('1절'), findsOneWidget);

    await tester.tap(find.byTooltip('다음 구절'));
    await tester.pumpAndSettle();
    expect(find.text('2절'), findsOneWidget);

    await tester.tap(find.byTooltip('처음부터 다시 읽기'));
    await tester.pumpAndSettle();
    expect(find.text('소리내어 읽기 · 읽음 0/2절'), findsOneWidget);
  });

  testWidgets('ReadAloudScreen shows empty state safely when no verses exist',
      (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    final controller = AppController(repository: _FakeBibleRepository());
    await controller.init();

    await tester.pumpWidget(
      MaterialApp(
        home: ReadAloudScreen(
          controller: controller,
          overrideVerses: const [],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('선택한 범위에 구절이 없습니다.'), findsOneWidget);
  });

  testWidgets(
      'MemorizeScreen supports keyboard blank-fill and full-verse typing with strict grading',
      (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    final controller = AppController(repository: _FakeBibleRepository());
    await controller.init();
    await controller.updateSettings(
      controller.settings.copyWith(blankLevel: 1),
    );

    final verse = controller.selectedVerses.first;
    final words = BlankEngine.splitWords(verse.text);
    final blankIndices =
        BlankEngine.pickBlankIndices(words, 1, seedOffset: verse.verseNum)
            .toList()
          ..sort();

    await tester.pumpWidget(
      MaterialApp(home: MemorizeScreen(controller: controller)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('키보드'));
    await tester.pumpAndSettle();
    expect(controller.settings.practiceInputMode, PracticeInputMode.keyboard);
    expect(find.text('Lv.1 · 빈칸 입력'), findsOneWidget);
    expect(
      find.text('${verse.label} · 빈칸 1/${blankIndices.length}'),
      findsOneWidget,
    );

    // Wrong answer gives feedback and reduces first-try score.
    await tester.enterText(find.byType(TextField), '틀린단어');
    await tester.tap(find.text('확인'));
    await tester.pumpAndSettle();
    expect(find.textContaining('다시 확인해 주세요'), findsOneWidget);

    // Solve all blank words in order.
    for (final bi in blankIndices) {
      await tester.enterText(find.byType(TextField), words[bi]);
      await tester.tap(find.text('확인'));
      await tester.pumpAndSettle();
    }
    expect(find.textContaining('빈칸 완료!'), findsOneWidget);
    final expectedPct =
        (((blankIndices.length - 1) / blankIndices.length) * 100).round();
    expect(controller.bestAccuracyFor('romans-8', 1), expectedPct);

    // Switch to full-verse typing via 연습 설정 sheet and grade strictly.
    await tester.tap(find.byTooltip('연습 설정'));
    await tester.pumpAndSettle();
    expect(find.text('빈칸 입력'), findsOneWidget);
    expect(find.text('전체 입력'), findsOneWidget);
    await tester.tap(find.text('전체 입력'));
    await tester.pumpAndSettle();
    Navigator.of(tester.element(find.text('연습 설정'))).pop();
    await tester.pumpAndSettle();

    expect(find.text(verse.label), findsOneWidget);
    await tester.enterText(find.byType(TextField), verse.text);
    await tester.tap(find.text('채점'));
    await tester.pumpAndSettle();
    expect(find.text('100%'), findsOneWidget);
    expect(controller.bestAccuracyFor('romans-8', 1), 100);
  });

  testWidgets(
      'TimedScreen keyboard mode fits mobile width and grades typed passage',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues({});
    final controller = AppController(repository: _FakeBibleRepository());
    await controller.init();
    await controller.updateSettings(
      controller.settings.copyWith(
        practiceInputMode: PracticeInputMode.keyboard,
      ),
    );

    final firstVerse = controller.selectedVerses.first;
    await tester.pumpWidget(
      MaterialApp(home: TimedScreen(controller: controller)),
    );
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('${firstVerse.label} (1/2)'), findsOneWidget);
    expect(find.text('끝내고 채점'), findsOneWidget);

    await tester.enterText(find.byType(TextField), firstVerse.text);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text('끝내고 채점'));
    await tester.pumpAndSettle();

    expect(find.text('완주 리포트'), findsOneWidget);
    expect(find.text('보완 필요 1구절만 집중 암송'), findsOneWidget);
  });

  testWidgets('HomeScreen 66-book picker filters testaments and selects chapter',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues({});
    final controller = AppController(repository: _FakeBibleRepository());
    await controller.init();

    await tester.pumpWidget(Romans8App(controller: controller));
    await tester.pumpAndSettle();

    await tester.tap(find.text('성경 66권').first);
    await tester.pumpAndSettle();
    expect(find.text('구약 39권'), findsOneWidget);
    expect(find.text('신약 27권'), findsOneWidget);

    await tester.tap(find.text('신약 27권'));
    await tester.pumpAndSettle();
    expect(find.text('로마서'), findsOneWidget);

    await tester.tap(find.text('로마서'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('1').last);
    await tester.pumpAndSettle();
    expect(controller.currentBook.key, 'krv-romans-1');
    expect(find.text('장 변경'), findsOneWidget);
  });
}
