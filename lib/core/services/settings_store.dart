import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/bible_book.dart';

class SettingsStore {
  static const _kDark = 'darkMode';
  static const _kBook = 'bookKey';
  static const _kStart = 'startVerse';
  static const _kEnd = 'endVerse';
  static const _kLevel = 'blankLevel';
  static const _kMin = 'timedMinutes';
  static const _kSec = 'timedSeconds';
  static const _kDisplay = 'timedDisplayMode';
  static const _kView = 'timedViewMode';
  static const _kBookmarks = 'bookmarks';
  static const _kBestAcc = 'verseBestAccuracy';

  Future<AppSettings> load() async {
    final prefs = await SharedPreferences.getInstance();
    final dispStr = prefs.getString(_kDisplay) ?? 'full';
    final viewStr = prefs.getString(_kView) ?? 'cumulative';
    final storedBook = prefs.getString(_kBook) ?? AppSettings.defaultBookKey;
    final normalizedBook =
        storedBook == 'romans8' ? AppSettings.defaultBookKey : storedBook;

    final bestAcc = <String, int>{};
    final rawAcc = prefs.getString(_kBestAcc);
    if (rawAcc != null && rawAcc.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawAcc);
        if (decoded is Map) {
          for (final e in decoded.entries) {
            if (e.key is String && e.value is num) {
              bestAcc[e.key as String] = (e.value as num).round().clamp(0, 100);
            }
          }
        }
      } catch (_) {
        // Ignore corrupted progress JSON and start fresh.
      }
    }

    return AppSettings(
      darkMode: prefs.getBool(_kDark) ?? false,
      bookKey: normalizedBook,
      startVerse: prefs.getInt(_kStart) ?? 1,
      endVerse: prefs.getInt(_kEnd) ?? 39,
      blankLevel: (prefs.getInt(_kLevel) ?? 2).clamp(1, 5),
      timedMinutes: (prefs.getInt(_kMin) ?? 6).clamp(0, 60),
      timedSeconds: (prefs.getInt(_kSec) ?? 0).clamp(0, 59),
      timedDisplayMode:
          dispStr == 'blanks' ? TimedDisplayMode.blanks : TimedDisplayMode.full,
      timedViewMode: viewStr == 'single'
          ? TimedViewMode.single
          : TimedViewMode.cumulative,
      bookmarks: (prefs.getStringList(_kBookmarks) ?? const []).toSet(),
      verseBestAccuracy: bestAcc,
    );
  }

  Future<void> save(AppSettings s) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kDark, s.darkMode);
    await prefs.setString(_kBook, s.bookKey);
    await prefs.setInt(_kStart, s.startVerse);
    await prefs.setInt(_kEnd, s.endVerse);
    await prefs.setInt(_kLevel, s.blankLevel);
    await prefs.setInt(_kMin, s.timedMinutes);
    await prefs.setInt(_kSec, s.timedSeconds);
    await prefs.setString(
      _kDisplay,
      s.timedDisplayMode == TimedDisplayMode.blanks ? 'blanks' : 'full',
    );
    await prefs.setString(
      _kView,
      s.timedViewMode == TimedViewMode.single ? 'single' : 'cumulative',
    );
    await prefs.setStringList(_kBookmarks, s.bookmarks.toList()..sort());
    await prefs.setString(_kBestAcc, jsonEncode(s.verseBestAccuracy));
  }
}
