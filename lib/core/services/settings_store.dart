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
  static const _kTtsSpeed = 'ttsSpeed';
  static const _kTtsRepeat = 'ttsRepeatCount';
  static const _kTtsReadLabel = 'ttsReadLabel';
  static const _kTtsVoice = 'ttsVoiceName';
  static const _kPracticeInput = 'practiceInputMode';
  static const _kWhisperTier = 'whisperModelTier';
  static const _kWindowsSttEngine = 'windowsSttEngine';

  Future<AppSettings> load() async {
    final prefs = await SharedPreferences.getInstance();
    final dispStr = prefs.getString(_kDisplay) ?? 'full';
    final viewStr = prefs.getString(_kView) ?? 'cumulative';
    final inputStr = prefs.getString(_kPracticeInput) ?? 'voice';
    final tierStr = prefs.getString(_kWhisperTier) ?? 'balanced';
    final tier = switch (tierStr) {
      'fast' => WhisperModelTier.fast,
      'accurate' => WhisperModelTier.accurate,
      _ => WhisperModelTier.balanced,
    };
    final engineStr =
        prefs.getString(_kWindowsSttEngine) ?? 'senseVoiceRealtime';
    final engine = switch (engineStr) {
      'zipformerStreaming' => WindowsSttEngine.zipformerStreaming,
      'whisperTurbo' => WindowsSttEngine.whisperTurbo,
      _ => WindowsSttEngine.senseVoiceRealtime,
    };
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

    final rawRepeat = prefs.getInt(_kTtsRepeat) ?? 1;
    final validRepeat = (rawRepeat == 0 || rawRepeat == 3) ? rawRepeat : 1;

    return AppSettings(
      darkMode: prefs.getBool(_kDark) ?? false,
      bookKey: normalizedBook,
      startVerse: prefs.getInt(_kStart) ?? 1,
      endVerse: prefs.getInt(_kEnd) ?? 39,
      blankLevel: (prefs.getInt(_kLevel) ?? 2).clamp(0, 5),
      timedMinutes: (prefs.getInt(_kMin) ?? 6).clamp(0, 60),
      timedSeconds: (prefs.getInt(_kSec) ?? 0).clamp(0, 59),
      timedDisplayMode:
          dispStr == 'blanks' ? TimedDisplayMode.blanks : TimedDisplayMode.full,
      timedViewMode: viewStr == 'single'
          ? TimedViewMode.single
          : TimedViewMode.cumulative,
      bookmarks: (prefs.getStringList(_kBookmarks) ?? const []).toSet(),
      verseBestAccuracy: bestAcc,
      ttsSpeed: (prefs.getDouble(_kTtsSpeed) ?? 1.0).clamp(0.6, 1.6),
      ttsRepeatCount: validRepeat,
      ttsReadLabel: prefs.getBool(_kTtsReadLabel) ?? false,
      ttsVoiceName: prefs.getString(_kTtsVoice) ?? '',
      practiceInputMode: inputStr == 'keyboard'
          ? PracticeInputMode.keyboard
          : PracticeInputMode.voice,
      whisperModelTier: tier,
      windowsSttEngine: engine,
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
    await prefs.setDouble(_kTtsSpeed, s.ttsSpeed);
    await prefs.setInt(_kTtsRepeat, s.ttsRepeatCount);
    await prefs.setBool(_kTtsReadLabel, s.ttsReadLabel);
    await prefs.setString(_kTtsVoice, s.ttsVoiceName);
    await prefs.setString(
      _kPracticeInput,
      s.practiceInputMode == PracticeInputMode.keyboard ? 'keyboard' : 'voice',
    );
    await prefs.setString(_kWhisperTier, s.whisperModelTier.name);
    await prefs.setString(_kWindowsSttEngine, s.windowsSttEngine.name);
  }
}
