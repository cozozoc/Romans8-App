import 'package:flutter/foundation.dart';
import '../models/bible_book.dart';
import '../services/bible_repository.dart';
import '../services/karaoke_engine.dart';
import '../services/settings_store.dart';

class AppController extends ChangeNotifier {
  static const int masteryThresholdPct = 80;

  final BibleRepository repository;
  final SettingsStore store;

  List<BibleBook> books = const [];
  AppSettings settings = const AppSettings();
  bool ready = false;
  String? loadError;

  AppController({
    BibleRepository? repository,
    SettingsStore? store,
  })  : repository = repository ?? BibleRepository(),
        store = store ?? SettingsStore();

  BibleBook get currentBook {
    if (books.isEmpty) {
      return const BibleBook(
        key: AppSettings.defaultBookKey,
        name: '로마서 8장',
        category: 'training',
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

  List<VerseEntry> get bookmarkedEntries {
    if (books.isEmpty || settings.bookmarks.isEmpty) return const [];
    final entries = <VerseEntry>[];
    for (final b in books) {
      for (int v = b.startVerse; v <= b.endVerse; v++) {
        if (settings.bookmarks.contains('${b.key}:$v')) {
          final entry = b.entryFor(v);
          if (entry != null) entries.add(entry);
        }
      }
    }
    return entries;
  }

  int? bestAccuracyFor(String bookKey, int verseNum) =>
      settings.verseBestAccuracy['$bookKey:$verseNum'];

  int masteredCountFor(List<VerseEntry> verses) {
    int count = 0;
    for (final v in verses) {
      if (v.bookKey.isEmpty) continue;
      final best = bestAccuracyFor(v.bookKey, v.verseNum);
      if (best != null && best >= masteryThresholdPct) count++;
    }
    return count;
  }

  Future<void> init() async {
    loadError = null;
    try {
      books = await repository.loadBooks();
      final loaded = await store.load();
      if (books.isEmpty) {
        settings = loaded;
        ready = true;
        notifyListeners();
        return;
      }
      final book = books.firstWhere(
        (b) => b.key == loaded.bookKey,
        orElse: () => books.first,
      );
      final sv = loaded.startVerse.clamp(book.startVerse, book.endVerse);
      final ev = loaded.endVerse.clamp(sv, book.endVerse);
      settings = loaded.copyWith(bookKey: book.key, startVerse: sv, endVerse: ev);
    } catch (e) {
      loadError = '본문 데이터를 불러오지 못했습니다: $e';
    } finally {
      ready = true;
      notifyListeners();
    }
  }

  Future<void> updateSettings(AppSettings next) async {
    settings = next;
    notifyListeners();
    await store.save(next);
  }

  Future<void> selectBook(String key) async {
    if (books.isEmpty) return;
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

  Future<void> recordVerseAccuracy(
    String bookKey,
    int verseNum,
    double accuracy,
  ) async {
    if (bookKey.isEmpty) return;
    final pct = (accuracy * 100).round().clamp(0, 100);
    final k = '$bookKey:$verseNum';
    final prev = settings.verseBestAccuracy[k];
    if (prev != null && pct <= prev) return;
    final next = Map<String, int>.from(settings.verseBestAccuracy)..[k] = pct;
    await updateSettings(settings.copyWith(verseBestAccuracy: next));
  }

  Future<void> recordPassageResults(List<VerseGradeResult> results) async {
    final next = Map<String, int>.from(settings.verseBestAccuracy);
    bool changed = false;
    for (final r in results) {
      final bk = r.verse.bookKey;
      if (bk.isEmpty) continue;
      final pct = (r.accuracy * 100).round().clamp(0, 100);
      final k = '$bk:${r.verse.verseNum}';
      final prev = next[k];
      if (prev == null || pct > prev) {
        next[k] = pct;
        changed = true;
      }
    }
    if (changed) {
      await updateSettings(settings.copyWith(verseBestAccuracy: next));
    }
  }
}
