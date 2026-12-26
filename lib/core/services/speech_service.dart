import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:speech_to_text/speech_recognition_error.dart';
import 'package:speech_to_text/speech_to_text.dart';
import '../models/bible_book.dart';
import 'korean_stt_aligner.dart';
import 'windows_realtime_stt.dart';
import 'windows_whisper_service.dart';

class SpeechService {
  final SpeechToText _stt = SpeechToText();
  final WindowsWhisperService _winWhisper = WindowsWhisperService();
  final WindowsRealtimeSttService _winRealtime = WindowsRealtimeSttService();
  bool _available = false;
  String? _resolvedLocaleId;

  bool _shouldKeepListening = false;
  bool _continuous = false;
  bool _paused = false;
  bool _restarting = false;
  int _sessionId = 0;
  int _consecutiveErrors = 0;
  WindowsSttEngine _activeWindowsEngine = WindowsSttEngine.senseVoiceRealtime;

  final List<String> _committedSegments = [];
  String _currentUtterance = '';
  String? _targetVerseText;

  void Function(String text, bool isFinal)? _activeOnResult;
  void Function(double? progress, String status)? _activeOnStatus;

  bool get _useWindowsDesktop =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

  /// True on Windows desktop where users can choose offline Sherpa-ONNX or Whisper engines.
  bool get isWindowsDesktop => _useWindowsDesktop;

  /// True only when the active session uses batch record-then-transcribe Whisper.
  bool get isBatchWhisper => isBatchWhisperFor(_activeWindowsEngine);

  bool isBatchWhisperFor(WindowsSttEngine engine) =>
      _useWindowsDesktop && engine == WindowsSttEngine.whisperTurbo;

  bool get isListening {
    if (_useWindowsDesktop) {
      return _activeWindowsEngine == WindowsSttEngine.whisperTurbo
          ? _winWhisper.isRecording
          : _winRealtime.isListening;
    }
    return _stt.isListening;
  }

  String get _combinedTranscript {
    if (_committedSegments.isEmpty) return _currentUtterance;
    if (_currentUtterance.isEmpty) return _committedSegments.join(' ');
    return '${_committedSegments.join(' ')} $_currentUtterance';
  }

  Future<WhisperDiagnostics?> getWindowsWhisperDiagnostics({
    WhisperModelTier tier = WhisperModelTier.accurate,
  }) async {
    if (!_useWindowsDesktop) return null;
    return _winWhisper.getDiagnostics(tier: tier);
  }

  RealtimeSttDiagnostics? get lastRealtimeDiagnostics {
    if (!_useWindowsDesktop) return null;
    if (_activeWindowsEngine == WindowsSttEngine.whisperTurbo) return null;
    return _winRealtime.lastDiagnostics;
  }

  Future<bool> ensureInitialized() async {
    if (_useWindowsDesktop) return true;
    if (_available) return true;
    try {
      _available = await _stt.initialize(
        onError: _handleError,
        onStatus: _handleStatus,
      );
      if (_available) {
        await _resolveKoreanLocale();
      }
    } catch (_) {
      _available = false;
    }
    return _available;
  }

  Future<void> _resolveKoreanLocale() async {
    if (_resolvedLocaleId != null) return;
    try {
      final locales = await _stt.locales();
      for (final target in ['ko_KR', 'ko-KR']) {
        final match = locales.where((l) => l.localeId == target);
        if (match.isNotEmpty) {
          _resolvedLocaleId = match.first.localeId;
          return;
        }
      }
      final anyKo =
          locales.where((l) => l.localeId.toLowerCase().startsWith('ko'));
      if (anyKo.isNotEmpty) {
        _resolvedLocaleId = anyKo.first.localeId;
      }
    } catch (_) {
      // Fallback to default ko_KR if locale query fails.
    }
    _resolvedLocaleId ??= 'ko_KR';
  }

  String _friendlyError(String errorMsg) {
    final lower = errorMsg.toLowerCase();
    if (lower.contains('permission') || lower.contains('not-allowed')) {
      return '마이크 권한이 필요합니다. 브라우저·기기 설정에서 마이크 권한을 허용해 주세요.';
    }
    if (lower.contains('network')) {
      return '네트워크 오류로 음성 인식이 중단되었습니다.';
    }
    if (lower.contains('language')) {
      return '한국어 음성 인식 언어팩을 사용할 수 없습니다.';
    }
    if (lower.contains('audio')) {
      return '오디오 입력 장치를 사용할 수 없습니다.';
    }
    if (lower.contains('busy')) {
      return '음성 인식기가 다른 작업 중입니다. 잠시 후 다시 시도해 주세요.';
    }
    return '음성 인식 상태: $errorMsg';
  }

  void _commitCurrentUtterance() {
    final trimmed = _currentUtterance.trim();
    if (trimmed.isNotEmpty) {
      _committedSegments.add(trimmed);
      _currentUtterance = '';
    }
  }

  void _handleStatus(String status) {
    if (!_shouldKeepListening || _paused || !_continuous) return;
    if (status == SpeechToText.doneStatus ||
        status == SpeechToText.notListeningStatus) {
      _commitCurrentUtterance();
      _scheduleRestart(_sessionId);
    }
  }

  void _handleError(SpeechRecognitionError error) {
    if (!_shouldKeepListening) return;
    final msg = error.errorMsg.toLowerCase();
    final isRecoverable =
        msg.contains('no_match') || msg.contains('speech_timeout');

    if (_continuous && !_paused && isRecoverable) {
      _consecutiveErrors++;
      if (_consecutiveErrors <= 12) {
        _commitCurrentUtterance();
        _scheduleRestart(_sessionId);
        return;
      }
    }

    if (!_continuous && isRecoverable) {
      _activeOnStatus?.call(null, '인식된 음성이 없습니다. 다시 시도해 주세요.');
      return;
    }

    _activeOnStatus?.call(null, _friendlyError(error.errorMsg));
    if (error.permanent) {
      _shouldKeepListening = false;
    }
  }

  void _scheduleRestart(int sessionId) {
    if (_restarting || !_shouldKeepListening || _paused || !_continuous) return;
    _restarting = true;
    Future<void>.delayed(const Duration(milliseconds: 250), () async {
      _restarting = false;
      if (sessionId != _sessionId || !_shouldKeepListening || _paused) return;
      await _beginNativeListen(sessionId, _resolvedLocaleId ?? 'ko_KR');
    });
  }

  Future<bool> _beginNativeListen(int sessionId, String localeId) async {
    try {
      if (_stt.isListening) return true;
      await _stt.listen(
        listenOptions: SpeechListenOptions(
          localeId: localeId,
          listenMode: ListenMode.dictation,
          partialResults: true,
          cancelOnError: false,
          listenFor: _continuous
              ? const Duration(minutes: 2)
              : const Duration(seconds: 45),
          pauseFor: _continuous
              ? const Duration(seconds: 8)
              : const Duration(seconds: 5),
        ),
        onResult: (res) {
          if (sessionId != _sessionId) return;
          _consecutiveErrors = 0;
          String chosen = res.recognizedWords;
          final target = _targetVerseText;
          if (target != null &&
              target.isNotEmpty &&
              res.alternates.length > 1) {
            final alts = res.alternates
                .map((a) => a.recognizedWords.trim())
                .where((s) => s.isNotEmpty)
                .toList();
            if (alts.length > 1) {
              final best =
                  KoreanSttAligner.selectBestTranscript(target, [alts]);
              if (best.isNotEmpty) chosen = best;
            }
          }
          _currentUtterance = chosen;
          if (_continuous) {
            if (res.finalResult) {
              _commitCurrentUtterance();
              _activeOnResult?.call(_combinedTranscript, false);
            } else {
              _activeOnResult?.call(_combinedTranscript, false);
            }
          } else {
            _activeOnResult?.call(chosen, res.finalResult);
            if (res.finalResult) {
              _shouldKeepListening = false;
            }
          }
        },
      );
      return true;
    } catch (e) {
      _activeOnStatus?.call(null, '음성 인식 시작 실패: $e');
      return false;
    }
  }

  Future<bool> startListening({
    required void Function(String text, bool isFinal) onResult,
    void Function(double? progress, String status)? onStatus,
    String localeId = 'ko_KR',
    bool continuous = false,
    String? targetVerseText,
    WhisperModelTier whisperModelTier = WhisperModelTier.accurate,
    WindowsSttEngine windowsSttEngine = WindowsSttEngine.senseVoiceRealtime,
  }) async {
    final sessionId = ++_sessionId;
    _committedSegments.clear();
    _currentUtterance = '';
    _targetVerseText = targetVerseText;
    _consecutiveErrors = 0;
    _paused = false;
    _continuous = continuous;
    _activeOnResult = onResult;
    _activeOnStatus = onStatus;

    if (_useWindowsDesktop) {
      _activeWindowsEngine = windowsSttEngine;
      _shouldKeepListening = true;
      if (windowsSttEngine == WindowsSttEngine.whisperTurbo) {
        final ok = await _winWhisper.startRecording(
          tier: whisperModelTier,
          onStatus: onStatus,
        );
        if (!ok || sessionId != _sessionId) {
          if (sessionId == _sessionId) _shouldKeepListening = false;
          return false;
        }
        return true;
      }

      final ok = await _winRealtime.startListening(
        engine: windowsSttEngine,
        onStatus: onStatus,
        onResult: (text, isFinal) {
          if (sessionId != _sessionId) return;
          _currentUtterance = text;
          onResult(text, isFinal);
        },
      );
      if (!ok || sessionId != _sessionId) {
        if (sessionId == _sessionId) _shouldKeepListening = false;
        return false;
      }
      return true;
    }

    final ok = await ensureInitialized();
    if (sessionId != _sessionId) return false;
    if (!ok) {
      onStatus?.call(null, '이 기기에서 음성 인식을 초기화할 수 없습니다. 마이크 권한을 확인해 주세요.');
      return false;
    }
    _shouldKeepListening = true;
    final targetLocale = _resolvedLocaleId ?? localeId;
    final started = await _beginNativeListen(sessionId, targetLocale);
    if (!started && sessionId == _sessionId) {
      _shouldKeepListening = false;
    }
    return started;
  }

  Future<void> pause() async {
    if (_paused) return;
    _paused = true;
    if (_useWindowsDesktop) {
      if (_activeWindowsEngine == WindowsSttEngine.whisperTurbo) {
        await _winWhisper.pauseRecording();
      } else {
        await _winRealtime.pause();
      }
      return;
    }
    _commitCurrentUtterance();
    try {
      if (_stt.isListening) {
        await _stt.stop();
      }
    } catch (_) {}
  }

  Future<void> resume() async {
    if (!_paused || !_shouldKeepListening) return;
    _paused = false;
    if (_useWindowsDesktop) {
      if (_activeWindowsEngine == WindowsSttEngine.whisperTurbo) {
        await _winWhisper.resumeRecording();
      } else {
        await _winRealtime.resume();
      }
      return;
    }
    await _beginNativeListen(_sessionId, _resolvedLocaleId ?? 'ko_KR');
  }

  Future<String> stopAndTranscribe({
    void Function(double? progress, String status)? onStatus,
    WhisperModelTier? whisperModelTier,
  }) async {
    _shouldKeepListening = false;
    _paused = false;
    _sessionId++;

    if (_useWindowsDesktop) {
      if (_activeWindowsEngine == WindowsSttEngine.whisperTurbo) {
        return _winWhisper.stopAndTranscribe(
          tier: whisperModelTier,
          onStatus: onStatus,
        );
      }
      final flushed = await _winRealtime.stopAndFlush(onStatus: onStatus);
      return flushed.isNotEmpty ? flushed : _currentUtterance;
    }
    try {
      if (_stt.isListening) {
        await _stt.stop();
      }
    } catch (_) {}
    _commitCurrentUtterance();
    return _combinedTranscript;
  }

  Future<void> stop() async {
    _shouldKeepListening = false;
    _paused = false;
    _sessionId++;

    if (_useWindowsDesktop) {
      if (_activeWindowsEngine == WindowsSttEngine.whisperTurbo) {
        await _winWhisper.cancel();
      } else {
        await _winRealtime.cancel();
      }
      return;
    }
    try {
      if (_stt.isListening) {
        await _stt.stop();
      }
    } catch (_) {}
  }

  Future<void> cancel() async {
    _shouldKeepListening = false;
    _paused = false;
    _sessionId++;
    _committedSegments.clear();
    _currentUtterance = '';
    _targetVerseText = null;

    if (_useWindowsDesktop) {
      await _winWhisper.cancel();
      await _winRealtime.cancel();
      return;
    }
    try {
      if (_stt.isListening) {
        await _stt.cancel();
      }
    } catch (_) {}
  }

  void dispose() {
    _shouldKeepListening = false;
    _sessionId++;
    _winWhisper.dispose();
    _winRealtime.dispose();
  }
}
