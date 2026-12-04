import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

class WindowsWhisperService {
  static const String modelUrl =
      'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.bin';
  static const String modelFileName = 'ggml-base.bin';

  final AudioRecorder _recorder = AudioRecorder();
  bool _recording = false;
  String? _currentWavPath;

  bool get isRecording => _recording;

  Future<File?> _findWhisperExe() async {
    final exeDir = File(Platform.resolvedExecutable).parent;
    final bundledCandidates = [
      File('${exeDir.path}${Platform.pathSeparator}whisper${Platform.pathSeparator}whisper-cli.exe'),
      File('${exeDir.path}${Platform.pathSeparator}whisper${Platform.pathSeparator}Release${Platform.pathSeparator}whisper-cli.exe'),
      File('${exeDir.path}${Platform.pathSeparator}whisper-cli.exe'),
    ];
    for (final f in bundledCandidates) {
      if (await f.exists()) return f;
    }
    final supportDir = await getApplicationSupportDirectory();
    final appLocal = File(
      '${supportDir.path}${Platform.pathSeparator}whisper${Platform.pathSeparator}whisper-cli.exe',
    );
    if (await appLocal.exists()) return appLocal;
    return null;
  }

  Future<File> _getModelFile() async {
    final supportDir = await getApplicationSupportDirectory();
    final modelsDir = Directory('${supportDir.path}${Platform.pathSeparator}models');
    if (!await modelsDir.exists()) {
      await modelsDir.create(recursive: true);
    }
    return File('${modelsDir.path}${Platform.pathSeparator}$modelFileName');
  }

  Future<bool> isModelReady() async {
    final f = await _getModelFile();
    if (!await f.exists()) return false;
    // ggml-base.bin is ~141 MB; guard against tiny partial files
    return (await f.length()) > 50 * 1024 * 1024;
  }

  Future<void> ensureModelDownloaded({
    void Function(double progress, String status)? onStatus,
  }) async {
    if (await isModelReady()) return;
    final target = await _getModelFile();
    final tmp = File('${target.path}.tmp');
    onStatus?.call(0.0, '온디바이스 한국어 음성 모델 다운로드 중… (1회만 다운로드, 약 141MB)');

    final client = http.Client();
    try {
      final req = http.Request('GET', Uri.parse(modelUrl));
      final resp = await client.send(req);
      if (resp.statusCode != 200) {
        throw Exception('모델 다운로드 실패 (HTTP ${resp.statusCode})');
      }
      final total = resp.contentLength ?? (147 * 1024 * 1024);
      int received = 0;
      final sink = tmp.openWrite();
      int lastReportedPct = -1;
      await for (final chunk in resp.stream) {
        sink.add(chunk);
        received += chunk.length;
        final pct = ((received / total) * 100).clamp(0, 99).round();
        if (pct != lastReportedPct) {
          lastReportedPct = pct;
          final mb = (received / (1024 * 1024)).toStringAsFixed(1);
          onStatus?.call(
            received / total,
            '온디바이스 한국어 모델 다운로드 중… $pct% ($mb MB)',
          );
        }
      }
      await sink.flush();
      await sink.close();
      if (await target.exists()) await target.delete();
      await tmp.rename(target.path);
      onStatus?.call(1.0, '온디바이스 한국어 모델 준비 완료!');
    } catch (e) {
      if (await tmp.exists()) {
        try {
          await tmp.delete();
        } catch (_) {}
      }
      rethrow;
    } finally {
      client.close();
    }
  }

  Future<bool> startRecording({
    void Function(double? progress, String status)? onStatus,
  }) async {
    final exe = await _findWhisperExe();
    if (exe == null) {
      onStatus?.call(
        null,
        'whisper-cli.exe를 찾을 수 없습니다. 최신 Windows 배포 ZIP의 whisper 폴더를 함께 압축 해제해 주세요.',
      );
      return false;
    }

    if (!await isModelReady()) {
      await ensureModelDownloaded(
        onStatus: (p, msg) => onStatus?.call(p, msg),
      );
    }

    final hasPerm = await _recorder.hasPermission();
    if (!hasPerm) {
      onStatus?.call(null, 'Windows 마이크 권한이 거부되었습니다. 설정 > 개인 정보 > 마이크를 확인해 주세요.');
      return false;
    }

    final tmpDir = await getTemporaryDirectory();
    final wavPath =
        '${tmpDir.path}${Platform.pathSeparator}romans8_rec_${DateTime.now().millisecondsSinceEpoch}.wav';
    _currentWavPath = wavPath;

    await _recorder.start(
      const RecordConfig(
        encoder: AudioEncoder.wav,
        sampleRate: 16000,
        numChannels: 1,
      ),
      path: wavPath,
    );
    _recording = true;
    onStatus?.call(null, '🎙 녹음 중… 암송을 마친 뒤 완료 버튼을 누르면 로컬 Whisper가 즉시 채점합니다.');
    return true;
  }

  Future<String> stopAndTranscribe({
    String? promptHint,
    void Function(double? progress, String status)? onStatus,
  }) async {
    if (!_recording) return '';
    _recording = false;
    final recordedPath = await _recorder.stop() ?? _currentWavPath;
    _currentWavPath = null;
    if (recordedPath == null) return '';

    final wavFile = File(recordedPath);
    if (!await wavFile.exists() || (await wavFile.length()) < 1024) {
      return '';
    }

    try {
      final exe = await _findWhisperExe();
      final model = await _getModelFile();
      if (exe == null || !await model.exists()) return '';

      onStatus?.call(null, '🧠 로컬 Whisper(오프라인)로 한국어 음성을 인식하는 중…');

      final args = <String>[
        '-m',
        model.path,
        '-l',
        'ko',
        '-nt',
        '-np',
        '-f',
        wavFile.path,
      ];
      if (promptHint != null && promptHint.trim().isNotEmpty) {
        final trimmed = promptHint.trim();
        args.addAll([
          '--prompt',
          trimmed.length > 220 ? trimmed.substring(0, 220) : trimmed,
        ]);
      }

      final result = await Process.run(
        exe.path,
        args,
        workingDirectory: exe.parent.path,
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      );
      if (result.exitCode != 0) {
        onStatus?.call(null, '음성 인식 오류 (code ${result.exitCode})');
        return '';
      }
      final transcript = (result.stdout as String)
          .replaceAll(RegExp(r'\[[^\]]*\]'), ' ')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      return transcript;
    } finally {
      try {
        if (await wavFile.exists()) await wavFile.delete();
      } catch (_) {}
    }
  }

  Future<void> cancel() async {
    if (_recording) {
      _recording = false;
      try {
        await _recorder.stop();
      } catch (_) {}
    }
    if (_currentWavPath != null) {
      try {
        final f = File(_currentWavPath!);
        if (await f.exists()) await f.delete();
      } catch (_) {}
      _currentWavPath = null;
    }
  }

  void dispose() {
    _recorder.dispose();
  }
}
