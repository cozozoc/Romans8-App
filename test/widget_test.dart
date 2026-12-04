import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:romans8_app/core/models/bible_book.dart';
import 'package:romans8_app/core/services/bible_repository.dart';
import 'package:romans8_app/core/state/app_controller.dart';
import 'package:romans8_app/main.dart';

class _FakeBibleRepository extends BibleRepository {
  @override
  Future<List<BibleBook>> loadBooks() async {
    return const [
      BibleBook(
        key: 'romans8',
        name: '로마서 8장',
        category: 'bible',
        itemUnit: '절',
        startVerse: 1,
        endVerse: 2,
        verses: {
          1: '그러므로 이제 그리스도 예수 안에 있는 자에게는 결코 정죄함이 없나니',
          2: '이는 그리스도 예수 안에 있는 생명의 성령의 법이 죄와 사망의 법에서 너를 해방하였음이라',
        },
      ),
    ];
  }
}

void main() {
  testWidgets('Home screen loads books and renders timed cumulative controls',
      (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    final controller = AppController(repository: _FakeBibleRepository());
    await controller.init();

    await tester.pumpWidget(Romans8App(controller: controller));
    await tester.pumpAndSettle();

    expect(find.text('말씀암송'), findsOneWidget);
    expect(find.text('빈칸 · 음성 암송 시작'), findsOneWidget);
    expect(find.text('전체 누적 보기'), findsOneWidget);
    expect(find.text('한 절씩 보기'), findsOneWidget);
  });
}
