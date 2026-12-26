import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import '../models/bible_book.dart';
import 'karaoke_engine.dart';

class WhisperModelSpec {
  final WhisperModelTier tier;
  final String fileName;
  final String url;
  final int minValidBytes;
  final int approxBytes;
  final String label;
  final String description;

  const WhisperModelSpec({
    required this.tier,
    required this.fileName,
    required this.url,
    required this.minValidBytes,
    required this.approxBytes,
    required this.label,
    required this.description,
  });
}

class WhisperDiagnostics {
  final bool hasExecutable;
  final bool hasModel;
  final String? executablePath;
  final String? modelPath;
  final WhisperModelTier tier;

  const WhisperDiagnostics({
    required this.hasExecutable,
    required this.hasModel,
    this.executablePath,
    this.modelPath,
    this.tier = WhisperModelTier.balanced,
  });

  bool get isReady => hasExecutable && hasModel;
}

class WindowsWhisperService {
  static const WhisperModelSpec _fastSpec = WhisperModelSpec(
    tier: WhisperModelTier.fast,
    fileName: 'ggml-base.bin',
    url:
        'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.bin',
    minValidBytes: 120 * 1024 * 1024,
    approxBytes: 147951465,
    label: '빠름 (base · 141MB)',
    description: '저사양 PC용 기본 모델 (한국어 정확도 보통)',
  );

  static const WhisperModelSpec _balancedSpec = WhisperModelSpec(
    tier: WhisperModelTier.balanced,
    fileName: 'ggml-small-q5_1.bin',
    url:
        'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small-q5_1.bin',
    minValidBytes: 160 * 1024 * 1024,
    approxBytes: 190085487,
    label: '추천 (small · 181MB)',
    description: '속도와 한국어 성경 인식 정확도의 균형 모델',
  );

  static const WhisperModelSpec _accurateSpec = WhisperModelSpec(
    tier: WhisperModelTier.accurate,
    fileName: 'ggml-large-v3-turbo-q5_0.bin',
    url:
        'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin',
    minValidBytes: 500 * 1024 * 1024,
    approxBytes: 574041195,
    label: '고정밀 (Turbo · 547MB)',
    description: '한국어 고어체·성경 어휘에 가장 정확한 대형 Turbo 모델',
  );

  static WhisperModelSpec specFor(WhisperModelTier tier) => switch (tier) {
        WhisperModelTier.fast => _fastSpec,
        WhisperModelTier.balanced => _balancedSpec,
        WhisperModelTier.accurate => _accurateSpec,
      };

  static const String modelUrl =
      'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small-q5_1.bin';
  static const String modelFileName = 'ggml-small-q5_1.bin';
  static const int minValidModelBytes = 160 * 1024 * 1024;
  // Neutral style prompt primes archaic Korean Bible orthography without leaking verse text.
  static const String defaultDomainPrompt = '개역개정 성경 본문을 또박또박 낭독합니다.';

  final AudioRecorder _recorder = AudioRecorder();
  bool _recording = false;
  bool _paused = false;
  bool _cancelRequested = false;
  WhisperModelTier _activeTier = WhisperModelTier.balanced;
  String? _currentWavPath;
  http.Client? _activeClient;
  Process? _activeProcess;

  bool get isRecording => _recording;
  bool get isPaused => _paused;

  /// Checks whether a 16-bit PCM RIFF/WAVE recording contains mostly silence.
  /// Returns `false` for non-PCM or unrecognized headers so we fail open.
  static bool isWavSilent(
    Uint8List bytes, {
    double rmsThreshold = 0.004,
  }) {
    if (bytes.length < 44) return true;
    final data = ByteData.sublistView(bytes);
    // Check ASCII "RIFF" and "WAVE"
    if (bytes[0] != 0x52 ||
        bytes[1] != 0x49 ||
        bytes[2] != 0x46 ||
        bytes[3] != 0x46 ||
        bytes[8] != 0x57 ||
        bytes[9] != 0x41 ||
        bytes[10] != 0x56 ||
        bytes[11] != 0x45) {
      return false;
    }

    int offset = 12;
    int audioFormat = 1;
    int bitsPerSample = 16;
    int dataOffset = -1;
    int dataSize = 0;

    while (offset + 8 <= bytes.length) {
      final id = String.fromCharCodes(bytes.sublist(offset, offset + 4));
      final chunkSize = data.getUint32(offset + 4, Endian.little);
      final bodyStart = offset + 8;
      if (id == 'fmt ' && chunkSize >= 16 && bodyStart + 16 <= bytes.length) {
        audioFormat = data.getUint16(bodyStart, Endian.little);
        bitsPerSample = data.getUint16(bodyStart + 14, Endian.little);
      } else if (id == 'data') {
        dataOffset = bodyStart;
        dataSize = min(chunkSize, bytes.length - bodyStart);
        break;
      }
      final advance = 8 + chunkSize + (chunkSize.isOdd ? 1 : 0);
      if (advance <= 0) break;
      offset += advance;
    }

    if (dataOffset < 0 || audioFormat != 1 || bitsPerSample != 16) {
      return false;
    }
    final sampleCount = dataSize ~/ 2;
    // Require at least ~0.1s at 16kHz mono to contain speech.
    if (sampleCount < 1600) return true;

    double sumSq = 0.0;
    for (int i = 0; i < sampleCount; i++) {
      final sample = data.getInt16(dataOffset + i * 2, Endian.little) / 32768.0;
      sumSq += sample * sample;
    }
    final rms = sqrt(sumSq / sampleCount);
    return rms < rmsThreshold;
  }

  /// Normalizes quiet 16-bit PCM mono RIFF/WAVE recordings and pads brief
  /// leading/trailing silence so Whisper does not drop soft diphthongs or clip
  /// final syllables. Returns the original bytes for non-PCM headers.
  static Uint8List normalizeAndPadWav(
    Uint8List bytes, {
    double targetPeak = 0.85,
    double maxGain = 16.0,
    double minPeak = 0.005,
    int leadPadMs = 100,
    int trailPadMs = 400,
  }) {
    if (bytes.length < 44) return bytes;
    final data = ByteData.sublistView(bytes);
    if (bytes[0] != 0x52 ||
        bytes[1] != 0x49 ||
        bytes[2] != 0x46 ||
        bytes[3] != 0x46 ||
        bytes[8] != 0x57 ||
        bytes[9] != 0x41 ||
        bytes[10] != 0x56 ||
        bytes[11] != 0x45) {
      return bytes;
    }

    int offset = 12;
    int audioFormat = 1;
    int numChannels = 1;
    int sampleRate = 16000;
    int bitsPerSample = 16;
    int dataOffset = -1;
    int dataSize = 0;

    while (offset + 8 <= bytes.length) {
      final id = String.fromCharCodes(bytes.sublist(offset, offset + 4));
      final chunkSize = data.getUint32(offset + 4, Endian.little);
      final bodyStart = offset + 8;
      if (id == 'fmt ' && chunkSize >= 16 && bodyStart + 16 <= bytes.length) {
        audioFormat = data.getUint16(bodyStart, Endian.little);
        numChannels = data.getUint16(bodyStart + 2, Endian.little);
        sampleRate = data.getUint32(bodyStart + 4, Endian.little);
        bitsPerSample = data.getUint16(bodyStart + 14, Endian.little);
      } else if (id == 'data') {
        dataOffset = bodyStart;
        dataSize = min(chunkSize, bytes.length - bodyStart);
        break;
      }
      final advance = 8 + chunkSize + (chunkSize.isOdd ? 1 : 0);
      if (advance <= 0) break;
      offset += advance;
    }

    if (dataOffset < 0 ||
        audioFormat != 1 ||
        bitsPerSample != 16 ||
        numChannels != 1 ||
        sampleRate <= 0) {
      return bytes;
    }

    final sampleCount = dataSize ~/ 2;
    if (sampleCount == 0) return bytes;

    int peakInt = 0;
    for (int i = 0; i < sampleCount; i++) {
      final s = data.getInt16(dataOffset + i * 2, Endian.little).abs();
      if (s > peakInt) peakInt = s;
    }
    final peak = peakInt / 32768.0;
    final gain = (peak > minPeak && peak < 0.70)
        ? (targetPeak / peak).clamp(1.0, maxGain)
        : 1.0;

    final leadSamples = (sampleRate * leadPadMs) ~/ 1000;
    final trailSamples = (sampleRate * trailPadMs) ~/ 1000;
    final totalSamples = leadSamples + sampleCount + trailSamples;
    final outDataBytes = totalSamples * 2;
    final out = Uint8List(44 + outDataBytes);
    final od = ByteData.sublistView(out);

    // RIFF header
    out[0] = 0x52; out[1] = 0x49; out[2] = 0x46; out[3] = 0x46; // RIFF
    od.setUint32(4, 36 + outDataBytes, Endian.little);
    out[8] = 0x57; out[9] = 0x41; out[10] = 0x56; out[11] = 0x45; // WAVE
    // fmt chunk
    out[12] = 0x66; out[13] = 0x6D; out[14] = 0x74; out[15] = 0x20; // fmt 
    od.setUint32(16, 16, Endian.little);
    od.setUint16(20, 1, Endian.little); // PCM
    od.setUint16(22, 1, Endian.little); // mono
    od.setUint32(24, sampleRate, Endian.little);
    od.setUint32(28, sampleRate * 2, Endian.little);
    od.setUint16(32, 2, Endian.little);
    od.setUint16(34, 16, Endian.little);
    // data chunk
    out[36] = 0x64; out[37] = 0x61; out[38] = 0x74; out[39] = 0x61; // data
    od.setUint32(40, outDataBytes, Endian.little);

    for (int i = 0; i < sampleCount; i++) {
      final raw = data.getInt16(dataOffset + i * 2, Endian.little);
      final scaled = (raw * gain).round().clamp(-32768, 32767);
      od.setInt16(44 + (leadSamples + i) * 2, scaled, Endian.little);
    }
    return out;
  }

  Future<WhisperDiagnostics> getDiagnostics({
    WhisperModelTier tier = WhisperModelTier.balanced,
  }) async {
    final exe = await _findWhisperExe();
    final model = await _getModelFile(tier);
    final readyModel = await isModelReady(tier: tier);
    return WhisperDiagnostics(
      hasExecutable: exe != null,
      hasModel: readyModel,
      executablePath: exe?.path,
      modelPath: readyModel ? model.path : null,
      tier: tier,
    );
  }

  Future<File?> _findWhisperExe() async {
    final exeDir = File(Platform.resolvedExecutable).parent;
    final sep = Platform.pathSeparator;
    final bundledCandidates = [
      File('${exeDir.path}${sep}whisper${sep}whisper-cli.exe'),
      File('${exeDir.path}${sep}whisper${sep}Release${sep}whisper-cli.exe'),
      File('${exeDir.path}${sep}whisper-cli.exe'),
    ];
    for (final f in bundledCandidates) {
      if (await f.exists()) return f;
    }
    final supportDir = await getApplicationSupportDirectory();
    final appLocal = File(
      '${supportDir.path}${sep}whisper${sep}whisper-cli.exe',
    );
    if (await appLocal.exists()) return appLocal;
    return null;
  }

  Future<File> _getModelFile(WhisperModelTier tier) async {
    final spec = specFor(tier);
    final supportDir = await getApplicationSupportDirectory();
    final sep = Platform.pathSeparator;
    final modelsDir = Directory('${supportDir.path}${sep}models');
    if (!await modelsDir.exists()) {
      await modelsDir.create(recursive: true);
    }
    return File('${modelsDir.path}$sep${spec.fileName}');
  }

  Future<bool> isModelReady({
    WhisperModelTier tier = WhisperModelTier.balanced,
  }) async {
    final spec = specFor(tier);
    final f = await _getModelFile(tier);
    if (!await f.exists()) return false;
    return (await f.length()) >= spec.minValidBytes;
  }

  Future<void> _cleanupStaleRecordings(Directory tmpDir) async {
    try {
      final cutoff = DateTime.now().subtract(const Duration(minutes: 30));
      await for (final entity in tmpDir.list(followLinks: false)) {
        if (entity is! File) continue;
        final name = entity.uri.pathSegments.isNotEmpty
            ? entity.uri.pathSegments.last
            : '';
        if (!name.startsWith('romans8_rec_') || !name.endsWith('.wav')) {
          continue;
        }
        final stat = await entity.stat();
        if (stat.modified.isBefore(cutoff)) {
          await entity.delete();
        }
      }
    } catch (_) {}
  }

  Future<void> ensureModelDownloaded({
    WhisperModelTier tier = WhisperModelTier.balanced,
    void Function(double progress, String status)? onStatus,
  }) async {
    if (await isModelReady(tier: tier)) return;
    final spec = specFor(tier);
    final target = await _getModelFile(tier);
    final tmp = File('${target.path}.tmp');
    final approxMb = (spec.approxBytes / (1024 * 1024)).round();
    onStatus?.call(
      0.0,
      '온디바이스 한국어 모델(${spec.label}) 다운로드 중… (1회, 약 ${approxMb}MB)',
    );

    final client = http.Client();
    _activeClient = client;
    IOSink? sink;
    try {
      final req = http.Request('GET', Uri.parse(spec.url));
      final resp = await client.send(req);
      if (_cancelRequested) {
        throw const _CancelledException();
      }
      if (resp.statusCode != 200) {
        throw Exception('모델 다운로드 실패 (HTTP ${resp.statusCode})');
      }
      final total = resp.contentLength ?? spec.approxBytes;
      int received = 0;
      sink = tmp.openWrite();
      int lastReportedPct = -1;
      await for (final chunk in resp.stream) {
        if (_cancelRequested) {
          throw const _CancelledException();
        }
        sink.add(chunk);
        received += chunk.length;
        final pct = ((received / total) * 100).clamp(0, 99).round();
        if (pct != lastReportedPct) {
          lastReportedPct = pct;
          final mb = (received / (1024 * 1024)).toStringAsFixed(1);
          onStatus?.call(
            (received / total).clamp(0.0, 0.99),
            '${spec.label} 다운로드 중… $pct% ($mb MB)',
          );
        }
      }
      await sink.flush();
      await sink.close();
      sink = null;

      if (_cancelRequested) {
        throw const _CancelledException();
      }
      if (received < spec.minValidBytes) {
        throw Exception('모델 파일 다운로드가 불완전합니다. 네트워크 연결을 확인한 뒤 다시 시도해 주세요.');
      }

      if (await target.exists()) await target.delete();
      await tmp.rename(target.path);
      onStatus?.call(1.0, '${spec.label} 준비 완료!');
    } on _CancelledException {
      await _safeDelete(tmp);
      rethrow;
    } catch (_) {
      await _safeDelete(tmp);
      rethrow;
    } finally {
      if (sink != null) {
        try {
          await sink.close();
        } catch (_) {}
      }
      if (identical(_activeClient, client)) {
        _activeClient = null;
      }
      client.close();
    }
  }

  Future<bool> startRecording({
    WhisperModelTier tier = WhisperModelTier.balanced,
    void Function(double? progress, String status)? onStatus,
  }) async {
    _cancelRequested = false;
    _paused = false;
    _activeTier = tier;

    final exe = await _findWhisperExe();
    if (_cancelRequested) return false;
    if (exe == null) {
      onStatus?.call(
        null,
        'whisper-cli.exe를 찾을 수 없습니다. 최신 Windows 배포 ZIP의 whisper 폴더를 함께 압축 해제해 주세요.',
      );
      return false;
    }

    if (!await isModelReady(tier: tier)) {
      try {
        await ensureModelDownloaded(
          tier: tier,
          onStatus: (p, msg) => onStatus?.call(p, msg),
        );
      } on _CancelledException {
        return false;
      }
    }
    if (_cancelRequested) return false;

    final hasPerm = await _recorder.hasPermission();
    if (_cancelRequested) return false;
    if (!hasPerm) {
      onStatus?.call(
        null,
        'Windows 마이크 권한이 거부되었습니다. 설정 > 개인 정보 > 마이크를 확인해 주세요.',
      );
      return false;
    }

    final tmpDir = await getTemporaryDirectory();
    unawaited(_cleanupStaleRecordings(tmpDir));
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
    if (_cancelRequested) {
      await cancel();
      return false;
    }
    _recording = true;
    final spec = specFor(tier);
    onStatus?.call(
      null,
      '녹음 중 (${spec.label})… 마친 뒤 완료 버튼을 눌러 주세요.',
    );
    return true;
  }

  Future<void> pauseRecording() async {
    if (!_recording || _paused) return;
    try {
      await _recorder.pause();
      _paused = true;
    } catch (_) {}
  }

  Future<void> resumeRecording() async {
    if (!_recording || !_paused) return;
    try {
      await _recorder.resume();
      _paused = false;
    } catch (_) {}
  }

  Future<String> stopAndTranscribe({
    WhisperModelTier? tier,
    void Function(double? progress, String status)? onStatus,
  }) async {
    if (!_recording) return '';
    _recording = false;
    _paused = false;
    final effectiveTier = tier ?? _activeTier;
    final recordedPath = await _recorder.stop() ?? _currentWavPath;
    _currentWavPath = null;
    if (recordedPath == null) return '';

    final wavFile = File(recordedPath);
    try {
      if (!await wavFile.exists() || (await wavFile.length()) < 1024) {
        return '';
      }
      final wavBytes = await wavFile.readAsBytes();
      if (isWavSilent(wavBytes)) {
        onStatus?.call(
          null,
          '녹음된 음성이 너무 작거나 무음입니다. 마이크를 확인한 뒤 다시 말씀해 주세요.',
        );
        return '';
      }

      final exe = await _findWhisperExe();
      final model = await _getModelFile(effectiveTier);
      if (exe == null || !await model.exists() || _cancelRequested) return '';

      final spec = specFor(effectiveTier);
      onStatus?.call(null, '로컬 Whisper(${spec.label})로 한국어 음성을 인식하는 중…');

      final processedBytes = normalizeAndPadWav(wavBytes);
      if (!identical(processedBytes, wavBytes)) {
        await wavFile.writeAsBytes(processedBytes, flush: true);
      }

      final threads = Platform.numberOfProcessors.clamp(2, 8);
      final args = <String>[
        '-m',
        model.path,
        '-l',
        'ko',
        '-nt',
        '-np',
        '-sns',
        '-nf',
        '-bs',
        '1',
        '-bo',
        '1',
        '-t',
        '$threads',
        '--prompt',
        defaultDomainPrompt,
        '-f',
        wavFile.path,
      ];

      final process = await Process.start(
        exe.path,
        args,
        workingDirectory: exe.parent.path,
      );
      _activeProcess = process;

      const utf8Safe = Utf8Decoder(allowMalformed: true);
      final stdoutFuture = process.stdout.transform(utf8Safe).join();
      final stderrFuture = process.stderr.transform(utf8Safe).join();

      final baseTimeout =
          effectiveTier == WhisperModelTier.accurate ? 180 : 120;
      final maxTimeout = effectiveTier == WhisperModelTier.accurate ? 360 : 260;
      final timeoutSec = (baseTimeout + (wavBytes.length ~/ (100 * 1024)))
          .clamp(baseTimeout, maxTimeout);
      int exitCode;
      try {
        exitCode = await process.exitCode.timeout(
          Duration(seconds: timeoutSec),
        );
      } on TimeoutException {
        process.kill();
        onStatus?.call(null, '음성 인식 시간이 초과되었습니다. 더 짧은 범위 또는 빠른 모델로 시도해 주세요.');
        return '';
      } finally {
        if (identical(_activeProcess, process)) {
          _activeProcess = null;
        }
      }

      final stdoutStr = await stdoutFuture;
      await stderrFuture;

      if (_cancelRequested) return '';
      if (exitCode != 0) {
        onStatus?.call(null, '음성 인식 오류 (code $exitCode)');
        return '';
      }
      return KaraokeEngine.stripWhisperArtifacts(stdoutStr);
    } finally {
      await _safeDelete(wavFile);
    }
  }

  Future<void> cancel() async {
    _cancelRequested = true;
    _paused = false;

    final client = _activeClient;
    if (client != null) {
      _activeClient = null;
      client.close();
    }

    final proc = _activeProcess;
    if (proc != null) {
      _activeProcess = null;
      try {
        proc.kill();
      } catch (_) {}
    }

    if (_recording) {
      _recording = false;
      try {
        await _recorder.stop();
      } catch (_) {}
    }
    if (_currentWavPath != null) {
      await _safeDelete(File(_currentWavPath!));
      _currentWavPath = null;
    }
  }

  Future<void> _safeDelete(File f) async {
    try {
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  void dispose() {
    unawaited(cancel());
    _recorder.dispose();
  }
}

class _CancelledException implements Exception {
  const _CancelledException();
}
