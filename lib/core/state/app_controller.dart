import 'package:flutter/foundation.dart';
import '../models/bible_book.dart';
import '../services/bible_repository.dart';
import '../services/settings_store.dart';

class AppController extends ChangeNotifier {
  final BibleRepository repository;
  final SettingsStore store;

  List<BibleBook> books = const [];
  AppSettings settings = const AppSettings();
  bool ready = false;

  AppController({
    BibleRepository? repository,
    SettingsStore? store,
  })  : repository = repository ?? BibleRepository(),
        store = store ?? SettingsStore();

  BibleBook get currentBook {
    if (books.isEmpty) {
      return const BibleBook(
        key: 'romans8',
        name: '로마서 8장',
        category: 'bible',
        itemUnit: '절',
        startVerse: 1,
        endVerse: 1,
        verses: {1: '로딩 중…'},
      );
    }
    return books.firstWhere(
      (b) => b.key == settings.bookKey,
      orElse: () => books.first,
    );
  }

  List<VerseEntry> get selectedVerses =>
      currentBook.sliceVerses(settings.startVerse, settings.endVerse);

  Future<void> init() async {
    books = await repository.loadBooks();
    final loaded = await store.load();
    final book = books.firstWhere(
      (b) => b.key == loaded.bookKey,
      orElse: () => books.first,
    );
    final sv = loaded.startVerse.clamp(book.startVerse, book.endVerse);
    final ev = loaded.endVerse.clamp(sv, book.endVerse);
    settings = loaded.copyWith(bookKey: book.key, startVerse: sv, endVerse: ev);
    ready = true;
    notifyListeners();
  }

  Future<void> updateSettings(AppSettings next) async {
    settings = next;
    notifyListeners();
    await store.save(next);
  }

  Future<void> selectBook(String key) async {
    final book = books.firstWhere(
      (b) => b.key == key,
      orElse: () => books.first,
    );
    await updateSettings(settings.copyWith(
      bookKey: book.key,
      startVerse: book.startVerse,
      endVerse: book.endVerse,
    ));
  }

  Future<void> toggleDarkMode() async {
    await updateSettings(settings.copyWith(darkMode: !settings.darkMode));
  }

  bool isBookmarked(String bookKey, int verseNum) =>
      settings.bookmarks.contains('$bookKey:$verseNum');

  Future<void> toggleBookmark(String bookKey, int verseNum) async {
    final next = Set<String>.from(settings.bookmarks);
    final k = '$bookKey:$verseNum';
    if (next.contains(k)) {
      next.remove(k);
    } else {
      next.add(k);
    }
    await updateSettings(settings.copyWith(bookmarks: next));
  }
}
