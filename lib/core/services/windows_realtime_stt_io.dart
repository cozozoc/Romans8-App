import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa_onnx;
import '../models/bible_book.dart';
import 'karaoke_engine.dart';

class RealtimeSttModelSpec {
  final WindowsSttEngine engine;
  final String archiveFileName;
  final String archiveUrl;
  final String extractedDirName;
  final int minArchiveBytes;
  final int approxBytes;
  final String shortLabel;
  final String label;
  final String description;

  const RealtimeSttModelSpec({
    required this.engine,
    required this.archiveFileName,
    required this.archiveUrl,
    required this.extractedDirName,
    required this.minArchiveBytes,
    required this.approxBytes,
    required this.shortLabel,
    required this.label,
    required this.description,
  });
}

/// Adaptive RMS-based automatic gain control with noise-floor gating and
/// soft-knee limiting so quiet 100%-volume desktop mics stay in optimal
/// Silero VAD / ASR range without boosting pure silence or clipping spikes.
class StreamingAgc {
  final double targetRms;
  final double maxGain;
  final double minSpeechRms;
  final double initialGain;
  double _gain;
  double _noiseFloorRms;

  StreamingAgc({
    this.targetRms = 0.09,
    this.maxGain = 18.0,
    this.minSpeechRms = 0.0020,
    this.initialGain = 4.0,
    double noiseFloorInit = 0.0008,
  })  : _gain = initialGain,
        _noiseFloorRms = noiseFloorInit;

  double get currentGain => _gain;
  double get noiseFloorRms => _noiseFloorRms;

  void reset() {
    _gain = initialGain;
    _noiseFloorRms = 0.0008;
  }

  static double _tanh(double x) {
    if (x > 10.0) return 1.0;
    if (x < -10.0) return -1.0;
    final e2x = exp(2.0 * x);
    return (e2x - 1.0) / (e2x + 1.0);
  }

  static double _softLimit(double sample) {
    const knee = 0.85;
    const headroom = 0.14;
    final a = sample.abs();
    if (a <= knee) return sample;
    final limited = knee + headroom * _tanh((a - knee) / headroom);
    return sample < 0 ? -limited : limited;
  }

  Float32List process(Float32List samples) {
    if (samples.isEmpty) return Float32List(0);

    double sumSq = 0.0;
    double peak = 0.0;
    for (int i = 0; i < samples.length; i++) {
      final s = samples[i];
      sumSq += s * s;
      final a = s.abs();
      if (a > peak) peak = a;
    }
    final rms = sqrt(sumSq / samples.length);

    if (rms < _noiseFloorRms) {
      _noiseFloorRms = 0.8 * _noiseFloorRms + 0.2 * rms;
    } else if (rms < _noiseFloorRms * 1.8 && rms < 0.006) {
      _noiseFloorRms = 0.985 * _noiseFloorRms + 0.015 * rms;
    }

    final peakLimitGain = peak > 1e-6 ? 0.92 / peak : maxGain;
    final speechGate = max(_noiseFloorRms * 2.2, minSpeechRms);
    final isSpeech = rms > speechGate;

    if (isSpeech) {
      final desired = min((targetRms / rms).clamp(1.0, maxGain), peakLimitGain);
      if (peak * _gain > 0.94) {
        _gain = min(_gain, peakLimitGain).clamp(1.0, maxGain);
      } else if (desired < _gain) {
        _gain = (0.5 * _gain + 0.5 * desired).clamp(1.0, maxGain);
      } else {
        // Responsive ramp-up so opening words (e.g. "나는") are caught promptly.
        _gain = (0.55 * _gain + 0.45 * desired).clamp(1.0, maxGain);
      }
    } else if (peak * _gain > 0.94) {
      _gain = min(_gain, peakLimitGain).clamp(1.0, maxGain);
    }

    final out = Float32List(samples.length);
    for (int i = 0; i < samples.length; i++) {
      out[i] = _softLimit(samples[i] * _gain);
    }
    return out;
  }
}

class RealtimeSttDiagnostics {
  final WindowsSttEngine engine;
  final bool vadLoaded;
  final String vadError;
  final int chunks;
  final int totalSamples;
  final int elapsedMs;
  final double peak;
  final double avgRms;
  final double postAgcPeak;
  final double postAgcRms;
  final double avgGain;
  final double maxGain;
  final int clippedSamples;
  final int segmentsCommitted;
  final int lastSegmentSamples;
  final int maxSegmentSamples;
  final int sampleRate;
  final int minChunkBytes;
  final int maxChunkBytes;

  const RealtimeSttDiagnostics({
    required this.engine,
    this.vadLoaded = false,
    this.vadError = '',
    this.chunks = 0,
    this.totalSamples = 0,
    this.elapsedMs = 0,
    this.peak = 0.0,
    this.avgRms = 0.0,
    this.postAgcPeak = 0.0,
    this.postAgcRms = 0.0,
    this.avgGain = 1.0,
    this.maxGain = 1.0,
    this.clippedSamples = 0,
    this.segmentsCommitted = 0,
    this.lastSegmentSamples = 0,
    this.maxSegmentSamples = 0,
    this.sampleRate = WindowsRealtimeSttService.sampleRate,
    this.minChunkBytes = 0,
    this.maxChunkBytes = 0,
  });

  double get elapsedSec => elapsedMs / 1000.0;
  double get capturedSec => sampleRate <= 0 ? 0.0 : totalSamples / sampleRate;
  double get rateRatio => elapsedSec < 0.5 ? 0.0 : capturedSec / elapsedSec;
  double get lastSegmentSec =>
      sampleRate <= 0 ? 0.0 : lastSegmentSamples / sampleRate;
  double get maxSegmentSec =>
      sampleRate <= 0 ? 0.0 : maxSegmentSamples / sampleRate;

  String toCompactLine() {
    final vadLabel = engine == WindowsSttEngine.zipformerStreaming
        ? '내장 엔드포인트'
        : (vadLoaded ? 'Silero VAD' : '에너지 VAD 대체');
    final ratio = rateRatio > 0 ? '${rateRatio.toStringAsFixed(2)}x' : '-';
    final gainLabel = postAgcPeak > 0
        ? ' → AGC ${postAgcPeak.toStringAsFixed(2)} (${avgGain.toStringAsFixed(1)}x)'
        : '';
    return '$vadLabel · 수음 ${capturedSec.toStringAsFixed(1)}s/${elapsedSec.toStringAsFixed(1)}s ($ratio) · '
        'Peak ${peak.toStringAsFixed(2)}$gainLabel · 구간 $segmentsCommitted';
  }

  String formatReport({
    String? verseLabel,
    String? originalText,
    String? recognizedText,
    double? accuracy,
    String? engineLabel,
  }) {
    final lines = <String>[];
    if (verseLabel != null && verseLabel.isNotEmpty) {
      lines.add('[구절] $verseLabel');
    }
    if (originalText != null && originalText.isNotEmpty) {
      lines.add('[원문] $originalText');
    }
    if (recognizedText != null && recognizedText.isNotEmpty) {
      lines.add('[인식] $recognizedText');
    }
    if (accuracy != null) {
      lines.add('[점수] ${(accuracy * 100).round()}%');
    }
    lines.add('[엔진] ${engineLabel ?? WindowsRealtimeSttService.specFor(engine).label}');
    final vadText = engine == WindowsSttEngine.zipformerStreaming
        ? '해당 없음 (Zipformer 내장 엔드포인트)'
        : (vadLoaded
            ? 'Silero VAD 로드됨'
            : (vadError.isNotEmpty ? '에너지 VAD 대체 ($vadError)' : '에너지 VAD 대체'));
    lines.add('[VAD] $vadText');
    final ratioText = rateRatio > 0
        ? '${rateRatio.toStringAsFixed(2)}x'
        : '측정 중';
    lines.add(
      '[오디오] 녹음시간 ${elapsedSec.toStringAsFixed(2)}s / '
      '16kHz환산 ${capturedSec.toStringAsFixed(2)}s (비율 $ratioText) / '
      '청크 $chunks개 ($minChunkBytes~${maxChunkBytes}B)',
    );
    final agcInfo = postAgcPeak > 0
        ? ' → AGC 후 Peak ${postAgcPeak.toStringAsFixed(3)} / '
            'RMS ${postAgcRms.toStringAsFixed(4)} '
            '(평균 ${avgGain.toStringAsFixed(1)}x, 최대 ${maxGain.toStringAsFixed(1)}x)'
        : '';
    lines.add(
      '[음량] 원음 Peak ${peak.toStringAsFixed(3)} / '
      'RMS ${avgRms.toStringAsFixed(4)}$agcInfo / 클리핑 $clippedSamples샘플',
    );
    lines.add(
      '[분할] 확정구간 $segmentsCommitted회 / '
      '최근 ${lastSegmentSec.toStringAsFixed(2)}s / 최장 ${maxSegmentSec.toStringAsFixed(2)}s',
    );
    return lines.join('\n');
  }
}

class WindowsRealtimeSttService {
  static const int sampleRate = 16000;
  static const String _vadFileName = 'silero_vad.int8.onnx';
  static const String _vadUrl =
      'https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/silero_vad.int8.onnx';
  static const int _minVadBytes = 100 * 1024;
  static final RegExp _senseVoiceTagRe = RegExp(r'<\|[^|]*\|>');

  static const RealtimeSttModelSpec _senseVoiceSpec = RealtimeSttModelSpec(
    engine: WindowsSttEngine.senseVoiceRealtime,
    archiveFileName: 'sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17.tar.bz2',
    archiveUrl:
        'https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17.tar.bz2',
    extractedDirName: 'sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17',
    minArchiveBytes: 120 * 1024 * 1024,
    approxBytes: 163002883,
    shortLabel: '실시간 · SenseVoice',
    label: 'SenseVoice · 실시간 (155MB)',
    description: '말하는 즉시 0.1~0.3초 간격으로 인식합니다. 40만 시간 학습 모델로 빠르고 정확합니다 (기본 추천).',
  );

  static const RealtimeSttModelSpec _zipformerSpec = RealtimeSttModelSpec(
    engine: WindowsSttEngine.zipformerStreaming,
    archiveFileName: 'sherpa-onnx-streaming-zipformer-korean-2024-06-16.tar.bz2',
    archiveUrl:
        'https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-streaming-zipformer-korean-2024-06-16.tar.bz2',
    extractedDirName: 'sherpa-onnx-streaming-zipformer-korean-2024-06-16',
    minArchiveBytes: 300 * 1024 * 1024,
    approxBytes: 418218652,
    shortLabel: 'Zipformer · 비권장',
    label: 'Zipformer · 스트리밍 (일상 대화용 · 성경 비권장)',
    description: '일상 대화(KsponSpeech) 학습 모델로 성경 고유명사·문어체 오인식이 잦습니다. SenseVoice · 실시간 사용을 권장합니다.',
  );

  static const RealtimeSttModelSpec _whisperFallbackSpec = RealtimeSttModelSpec(
    engine: WindowsSttEngine.whisperTurbo,
    archiveFileName: 'ggml-large-v3-turbo-q5_0.bin',
    archiveUrl:
        'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin',
    extractedDirName: '',
    minArchiveBytes: 500 * 1024 * 1024,
    approxBytes: 574041195,
    shortLabel: '후처리 · Whisper Turbo',
    label: 'Whisper Turbo · 정밀 (547MB)',
    description: '녹음 후 채점하는 대형 모델입니다. 실시간 대신 정밀한 사후 비교가 필요할 때 선택하세요.',
  );

  static RealtimeSttModelSpec specFor(WindowsSttEngine engine) => switch (engine) {
        WindowsSttEngine.senseVoiceRealtime => _senseVoiceSpec,
        WindowsSttEngine.zipformerStreaming => _zipformerSpec,
        WindowsSttEngine.whisperTurbo => _whisperFallbackSpec,
      };

  static const List<String> _senseVoiceRequiredFiles = [
    'model.int8.onnx',
    'tokens.txt',
  ];

  static const List<String> _zipformerRequiredFiles = [
    'encoder-epoch-99-avg-1.int8.onnx',
    'decoder-epoch-99-avg-1.int8.onnx',
    'joiner-epoch-99-avg-1.int8.onnx',
    'tokens.txt',
  ];

  final AudioRecorder _recorder = AudioRecorder();
  final StreamingAgc _agc = StreamingAgc();
  StreamSubscription<Uint8List>? _audioSub;
  int? _pcmCarryByte;

  Isolate? _isolate;
  ReceivePort? _receivePort;
  StreamSubscription<dynamic>? _workerSub;
  SendPort? _workerSendPort;
  WindowsSttEngine? _loadedEngine;
  Completer<bool>? _initCompleter;
  Completer<String>? _flushCompleter;
  int _flushSeq = 0;
  http.Client? _activeClient;

  bool _listening = false;
  bool _paused = false;
  bool _cancelRequested = false;
  int _sessionId = 0;
  void Function(String text, bool isFinal)? _activeOnResult;
  void Function(double? progress, String status)? _activeOnStatus;
  String _lastTranscript = '';

  // Read-only session diagnostics (does not modify audio or decoding).
  WindowsSttEngine _diagEngine = WindowsSttEngine.senseVoiceRealtime;
  bool _diagVadLoaded = false;
  String _diagVadError = '';
  int _diagChunks = 0;
  int _diagTotalSamples = 0;
  double _diagPeak = 0.0;
  double _diagSumSq = 0.0;
  double _diagPostPeak = 0.0;
  double _diagPostSumSq = 0.0;
  double _diagGainSum = 0.0;
  double _diagMaxGain = 1.0;
  int _diagClipped = 0;
  int _diagSegments = 0;
  int _diagLastSegSamples = 0;
  int _diagMaxSegSamples = 0;
  int _diagMinChunkBytes = 0;
  int _diagMaxChunkBytes = 0;
  final Stopwatch _diagWatch = Stopwatch();

  bool get isListening => _listening;
  bool get isPaused => _paused;

  RealtimeSttDiagnostics? get lastDiagnostics {
    if (_diagChunks == 0 && _diagWatch.elapsedMilliseconds == 0 && _diagSegments == 0) {
      return null;
    }
    final avgRms = _diagTotalSamples > 0
        ? sqrt(_diagSumSq / _diagTotalSamples)
        : 0.0;
    final postRms = _diagTotalSamples > 0
        ? sqrt(_diagPostSumSq / _diagTotalSamples)
        : 0.0;
    final avgGain = _diagChunks > 0 ? _diagGainSum / _diagChunks : 1.0;
    return RealtimeSttDiagnostics(
      engine: _diagEngine,
      vadLoaded: _diagVadLoaded,
      vadError: _diagVadError,
      chunks: _diagChunks,
      totalSamples: _diagTotalSamples,
      elapsedMs: _diagWatch.elapsedMilliseconds,
      peak: _diagPeak,
      avgRms: avgRms,
      postAgcPeak: _diagPostPeak,
      postAgcRms: postRms,
      avgGain: avgGain,
      maxGain: _diagMaxGain,
      clippedSamples: _diagClipped,
      segmentsCommitted: _diagSegments,
      lastSegmentSamples: _diagLastSegSamples,
      maxSegmentSamples: _diagMaxSegSamples,
      minChunkBytes: _diagMinChunkBytes,
      maxChunkBytes: _diagMaxChunkBytes,
    );
  }

  void _resetSessionDiagnostics(WindowsSttEngine engine) {
    _diagEngine = engine;
    _diagChunks = 0;
    _diagTotalSamples = 0;
    _diagPeak = 0.0;
    _diagSumSq = 0.0;
    _diagPostPeak = 0.0;
    _diagPostSumSq = 0.0;
    _diagGainSum = 0.0;
    _diagMaxGain = 1.0;
    _diagClipped = 0;
    _diagSegments = 0;
    _diagLastSegSamples = 0;
    _diagMaxSegSamples = 0;
    _diagMinChunkBytes = 0;
    _diagMaxChunkBytes = 0;
    _diagWatch.reset();
    _agc.reset();
  }

  void _recordChunkDiagnostics(
    Uint8List rawChunk,
    Float32List rawSamples,
    Float32List boostedSamples,
    double appliedGain,
  ) {
    _diagChunks++;
    final lenBytes = rawChunk.length;
    if (_diagMinChunkBytes == 0 || lenBytes < _diagMinChunkBytes) {
      _diagMinChunkBytes = lenBytes;
    }
    if (lenBytes > _diagMaxChunkBytes) {
      _diagMaxChunkBytes = lenBytes;
    }
    _diagTotalSamples += rawSamples.length;
    _diagGainSum += appliedGain;
    if (appliedGain > _diagMaxGain) _diagMaxGain = appliedGain;
    for (int i = 0; i < rawSamples.length; i++) {
      final s = rawSamples[i];
      final a = s.abs();
      if (a > _diagPeak) _diagPeak = a;
      if (a >= 0.995) _diagClipped++;
      _diagSumSq += s * s;

      final b = boostedSamples[i];
      final ba = b.abs();
      if (ba > _diagPostPeak) _diagPostPeak = ba;
      _diagPostSumSq += b * b;
    }
  }

  /// Converts little-endian 16-bit PCM bytes into normalized [-1.0, 1.0] float32 samples.
  static Float32List pcm16ToFloat32(Uint8List bytes) {
    final sampleCount = bytes.length ~/ 2;
    final out = Float32List(sampleCount);
    final data = ByteData.sublistView(bytes);
    for (int i = 0; i < sampleCount; i++) {
      out[i] = data.getInt16(i * 2, Endian.little) / 32768.0;
    }
    return out;
  }

  /// Computes root-mean-square energy of normalized float32 samples.
  static double computeRms(Float32List samples) {
    if (samples.isEmpty) return 0.0;
    double sumSq = 0.0;
    for (int i = 0; i < samples.length; i++) {
      final s = samples[i];
      sumSq += s * s;
    }
    return sqrt(sumSq / samples.length);
  }

  /// Gently boosts quiet laptop mic audio while avoiding clipping loud voices.
  static Float32List normalizePcmSamples(
    Float32List samples, {
    double targetPeak = 0.85,
    double maxGain = 6.0,
    double minPeak = 0.008,
  }) {
    if (samples.isEmpty) return samples;
    double peak = 0.0;
    for (int i = 0; i < samples.length; i++) {
      final a = samples[i].abs();
      if (a > peak) peak = a;
    }
    if (peak <= minPeak || peak >= 0.72) {
      return Float32List.fromList(samples);
    }
    final gain = (targetPeak / peak).clamp(1.0, maxGain);
    final out = Float32List(samples.length);
    for (int i = 0; i < samples.length; i++) {
      out[i] = (samples[i] * gain).clamp(-1.0, 1.0);
    }
    return out;
  }

  /// Removes SenseVoice control tokens (`<|ko|>`, `<|NEUTRAL|>`) and Whisper tags.
  static String cleanRealtimeText(String raw) {
    final withoutTags = raw.replaceAll(_senseVoiceTagRe, ' ');
    return KaraokeEngine.stripWhisperArtifacts(withoutTags);
  }

  static String combineSegments(List<String> committed, String active) {
    final a = active.trim();
    if (committed.isEmpty) return a;
    if (a.isEmpty) return committed.join(' ');
    return '${committed.join(' ')} $a';
  }

  Future<Directory> _modelsRootDir() async {
    final support = await getApplicationSupportDirectory();
    final dir = Directory(
      '${support.path}${Platform.pathSeparator}models${Platform.pathSeparator}sherpa',
    );
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<Directory> _modelDirFor(WindowsSttEngine engine) async {
    final root = await _modelsRootDir();
    final spec = specFor(engine);
    return Directory('${root.path}${Platform.pathSeparator}${spec.extractedDirName}');
  }

  Future<File> _vadFile() async {
    final root = await _modelsRootDir();
    return File('${root.path}${Platform.pathSeparator}$_vadFileName');
  }

  Future<bool> isModelReady(WindowsSttEngine engine) async {
    if (engine == WindowsSttEngine.whisperTurbo) return false;
    final dir = await _modelDirFor(engine);
    if (!await dir.exists()) return false;
    final requiredFiles = engine == WindowsSttEngine.senseVoiceRealtime
        ? _senseVoiceRequiredFiles
        : _zipformerRequiredFiles;
    for (final name in requiredFiles) {
      final f = File('${dir.path}${Platform.pathSeparator}$name');
      if (!await f.exists()) return false;
      final minSize = name.endsWith('.onnx') ? 100 * 1024 : 1024;
      if ((await f.length()) < minSize) return false;
    }
    return true;
  }

  Future<void> _downloadToFile({
    required String url,
    required File target,
    required int minValidBytes,
    required int approxBytes,
    required String label,
    void Function(double progress, String status)? onStatus,
  }) async {
    final tmp = File('${target.path}.tmp');
    final client = http.Client();
    _activeClient = client;
    IOSink? sink;
    try {
      final req = http.Request('GET', Uri.parse(url));
      final resp = await client.send(req);
      if (_cancelRequested) throw const _CancelledException();
      if (resp.statusCode != 200) {
        throw Exception('모델 다운로드 실패 (HTTP ${resp.statusCode})');
      }
      final total = resp.contentLength ?? approxBytes;
      int received = 0;
      int lastPct = -1;
      sink = tmp.openWrite();
      await for (final chunk in resp.stream) {
        if (_cancelRequested) throw const _CancelledException();
        sink.add(chunk);
        received += chunk.length;
        final pct = ((received / total) * 100).clamp(0, 99).round();
        if (pct != lastPct) {
          lastPct = pct;
          final mb = (received / (1024 * 1024)).toStringAsFixed(1);
          onStatus?.call(
            (received / total).clamp(0.0, 0.99),
            '$label 다운로드 중… $pct% ($mb MB)',
          );
        }
      }
      await sink.flush();
      await sink.close();
      sink = null;
      if (_cancelRequested) throw const _CancelledException();
      if (received < minValidBytes) {
        throw Exception('모델 파일 다운로드가 불완전합니다. 네트워크 연결을 확인한 뒤 다시 시도해 주세요.');
      }
      if (await target.exists()) await target.delete();
      await tmp.rename(target.path);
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
      if (identical(_activeClient, client)) _activeClient = null;
      client.close();
    }
  }

  Future<void> ensureModelDownloaded(
    WindowsSttEngine engine, {
    void Function(double? progress, String status)? onStatus,
  }) async {
    if (engine == WindowsSttEngine.whisperTurbo) return;
    final spec = specFor(engine);
    final root = await _modelsRootDir();

    if (!await isModelReady(engine)) {
      final approxMb = (spec.approxBytes / (1024 * 1024)).round();
      onStatus?.call(
        0.0,
        '${spec.shortLabel} 모델 다운로드 중… (1회, 약 ${approxMb}MB)',
      );
      final archiveFile =
          File('${root.path}${Platform.pathSeparator}${spec.archiveFileName}');
      try {
        await _downloadToFile(
          url: spec.archiveUrl,
          target: archiveFile,
          minValidBytes: spec.minArchiveBytes,
          approxBytes: spec.approxBytes,
          label: spec.shortLabel,
          onStatus: (p, msg) => onStatus?.call(p, msg),
        );
        if (_cancelRequested) throw const _CancelledException();
        onStatus?.call(null, '${spec.shortLabel} 모델 압축 해제 중… (잠시만 기다려 주세요)');

        final tarExe = Platform.isWindows ? 'tar.exe' : 'tar';
        final result = await Process.run(
          tarExe,
          ['-xf', spec.archiveFileName],
          workingDirectory: root.path,
        );
        if (result.exitCode != 0) {
          throw Exception('모델 압축 해제 실패 (code ${result.exitCode})');
        }
        await _cleanupUnusedExtractedFiles(engine);
        if (!await isModelReady(engine)) {
          throw Exception('압축 해제 후 필요한 모델 파일을 찾지 못했습니다.');
        }
      } finally {
        await _safeDelete(archiveFile);
      }
    }

    if (engine == WindowsSttEngine.senseVoiceRealtime) {
      final vad = await _vadFile();
      if (!await vad.exists() || (await vad.length()) < _minVadBytes) {
        try {
          await _downloadToFile(
            url: _vadUrl,
            target: vad,
            minValidBytes: _minVadBytes,
            approxBytes: 212860,
            label: '음성 구간 감지기(VAD)',
            onStatus: (p, msg) => onStatus?.call(p, msg),
          );
        } catch (_) {
          // Optional VAD: energy fallback stays active if download fails.
        }
      }
    }
    onStatus?.call(1.0, '${spec.shortLabel} 준비 완료!');
  }

  Future<void> _cleanupUnusedExtractedFiles(WindowsSttEngine engine) async {
    if (engine != WindowsSttEngine.zipformerStreaming) return;
    final dir = await _modelDirFor(engine);
    final sep = Platform.pathSeparator;
    // Remove full-precision fp32 duplicates and demo wavs (~300MB) after keeping int8.
    for (final name in const [
      'encoder-epoch-99-avg-1.onnx',
      'decoder-epoch-99-avg-1.onnx',
      'joiner-epoch-99-avg-1.onnx',
    ]) {
      await _safeDelete(File('${dir.path}$sep$name'));
    }
    final wavs = Directory('${dir.path}${sep}test_wavs');
    try {
      if (await wavs.exists()) await wavs.delete(recursive: true);
    } catch (_) {}
  }

  Future<bool> _ensureWorkerReady(
    WindowsSttEngine engine, {
    void Function(double? progress, String status)? onStatus,
  }) async {
    if (_loadedEngine == engine && _workerSendPort != null && _isolate != null) {
      return true;
    }
    await _disposeWorker();

    final spec = specFor(engine);
    onStatus?.call(null, '${spec.shortLabel} 엔진 초기화 중…');

    final receivePort = ReceivePort();
    _receivePort = receivePort;
    final initCompleter = Completer<bool>();
    _initCompleter = initCompleter;
    SendPort? readyPort;

    final modelDir = await _modelDirFor(engine);
    final vad = await _vadFile();
    final hasVad =
        engine == WindowsSttEngine.senseVoiceRealtime &&
        await vad.exists() &&
        (await vad.length()) >= _minVadBytes;
    final dllDir = File(Platform.resolvedExecutable).parent.path;
    final threads = Platform.numberOfProcessors.clamp(2, 6);

    _workerSub = receivePort.listen((dynamic msg) {
      if (msg is SendPort) {
        readyPort = msg;
        msg.send(<String, dynamic>{
          'cmd': 'init',
          'engine': engine.name,
          'modelDir': modelDir.path,
          'vadPath': hasVad ? vad.path : '',
          'dllDir': dllDir,
          'threads': threads,
        });
        return;
      }
      if (msg is! Map) return;
      final type = msg['type'] as String? ?? '';
      switch (type) {
        case 'ready':
          _workerSendPort = readyPort;
          _loadedEngine = engine;
          _diagVadLoaded = msg['vadLoaded'] as bool? ?? false;
          _diagVadError = msg['vadError'] as String? ?? '';
          if (!initCompleter.isCompleted) initCompleter.complete(true);
          break;
        case 'diag':
          _diagSegments = msg['segments'] as int? ?? _diagSegments;
          _diagLastSegSamples =
              msg['lastSegSamples'] as int? ?? _diagLastSegSamples;
          _diagMaxSegSamples =
              msg['maxSegSamples'] as int? ?? _diagMaxSegSamples;
          break;
        case 'error':
          final err = msg['message'] as String? ?? '음성 인식 엔진 초기화 실패';
          _activeOnStatus?.call(null, err);
          if (!initCompleter.isCompleted) {
            onStatus?.call(null, err);
            initCompleter.complete(false);
          }
          break;
        case 'transcript':
          if (!_listening) return;
          final text = msg['text'] as String? ?? '';
          if (text != _lastTranscript) {
            _lastTranscript = text;
            _activeOnResult?.call(text, false);
          }
          break;
        case 'flushed':
          final seq = msg['seq'] as int? ?? -1;
          final text = msg['text'] as String? ?? '';
          if (seq == _flushSeq) {
            if (text.isNotEmpty) _lastTranscript = text;
            final c = _flushCompleter;
            _flushCompleter = null;
            if (c != null && !c.isCompleted) c.complete(text);
          }
          break;
      }
    });

    try {
      _isolate = await Isolate.spawn(
        _sttIsolateEntry,
        receivePort.sendPort,
        errorsAreFatal: true,
      );
      final ok = await initCompleter.future.timeout(
        const Duration(seconds: 60),
        onTimeout: () {
          onStatus?.call(null, '${spec.shortLabel} 초기화 시간이 초과되었습니다.');
          return false;
        },
      );
      if (!ok) {
        await _disposeWorker();
      }
      return ok;
    } catch (e) {
      onStatus?.call(null, '${spec.shortLabel} 초기화 오류: $e');
      await _disposeWorker();
      return false;
    } finally {
      if (identical(_initCompleter, initCompleter)) _initCompleter = null;
    }
  }

  Future<bool> startListening({
    required WindowsSttEngine engine,
    required void Function(String text, bool isFinal) onResult,
    void Function(double? progress, String status)? onStatus,
  }) async {
    _cancelRequested = false;
    _paused = false;
    _lastTranscript = '';
    _pcmCarryByte = null;
    _activeOnResult = onResult;
    _activeOnStatus = onStatus;
    final mySession = ++_sessionId;

    try {
      await ensureModelDownloaded(engine, onStatus: onStatus);
    } on _CancelledException {
      return false;
    } catch (e) {
      onStatus?.call(null, '모델 준비 오류: $e');
      return false;
    }
    if (_cancelRequested || mySession != _sessionId) return false;

    final workerOk = await _ensureWorkerReady(engine, onStatus: onStatus);
    if (!workerOk || _cancelRequested || mySession != _sessionId) {
      return false;
    }

    final hasPerm = await _recorder.hasPermission();
    if (_cancelRequested || mySession != _sessionId) return false;
    if (!hasPerm) {
      onStatus?.call(
        null,
        'Windows 마이크 권한이 거부되었습니다. 설정 > 개인 정보 > 마이크를 확인해 주세요.',
      );
      return false;
    }

    _resetSessionDiagnostics(engine);
    _workerSendPort?.send(const <String, dynamic>{'cmd': 'start'});

    try {
      final stream = await _recorder.startStream(
        const RecordConfig(
          encoder: AudioEncoder.pcm16bits,
          sampleRate: sampleRate,
          numChannels: 1,
        ),
      );
      if (_cancelRequested || mySession != _sessionId) {
        await _recorder.stop();
        return false;
      }
      _listening = true;
      _diagWatch.start();
      await _audioSub?.cancel();
      _audioSub = stream.listen(
        (chunk) {
          if (!_listening || _paused || chunk.isEmpty) return;
          final aligned = _alignPcm16Bytes(chunk);
          if (aligned.isEmpty) return;
          final samples = pcm16ToFloat32(aligned);
          final boosted = _agc.process(samples);
          _recordChunkDiagnostics(chunk, samples, boosted, _agc.currentGain);
          _workerSendPort?.send(<String, dynamic>{
            'cmd': 'audio',
            'pcm': TransferableTypedData.fromList([boosted]),
          });
        },
        onError: (Object err) {
          _activeOnStatus?.call(null, '마이크 스트림 오류: $err');
        },
      );
      final spec = specFor(engine);
      onStatus?.call(null, '${spec.shortLabel} 듣는 중… 바로 말씀해 주세요.');
      return true;
    } catch (e) {
      onStatus?.call(null, '실시간 마이크 시작 실패: $e');
      return false;
    }
  }

  Uint8List _alignPcm16Bytes(Uint8List chunk) {
    Uint8List combined;
    if (_pcmCarryByte != null) {
      combined = Uint8List(chunk.length + 1);
      combined[0] = _pcmCarryByte!;
      combined.setRange(1, combined.length, chunk);
      _pcmCarryByte = null;
    } else {
      combined = chunk;
    }
    if (combined.length.isOdd) {
      _pcmCarryByte = combined.last;
      return Uint8List.sublistView(combined, 0, combined.length - 1);
    }
    return combined;
  }

  Future<void> pause() async {
    if (!_listening || _paused) return;
    _paused = true;
    _diagWatch.stop();
    _workerSendPort?.send(const <String, dynamic>{'cmd': 'pause'});
    try {
      await _recorder.pause();
    } catch (_) {}
  }

  Future<void> resume() async {
    if (!_listening || !_paused) return;
    _paused = false;
    _diagWatch.start();
    _workerSendPort?.send(const <String, dynamic>{'cmd': 'resume'});
    try {
      await _recorder.resume();
    } catch (_) {}
  }

  Future<String> stopAndFlush({
    void Function(double? progress, String status)? onStatus,
  }) async {
    if (!_listening) return _lastTranscript;
    _listening = false;
    _paused = false;
    _diagWatch.stop();
    _pcmCarryByte = null;
    _sessionId++;

    await _audioSub?.cancel();
    _audioSub = null;
    try {
      await _recorder.stop();
    } catch (_) {}

    final sendPort = _workerSendPort;
    if (sendPort == null) return _lastTranscript;

    final seq = ++_flushSeq;
    final completer = Completer<String>();
    _flushCompleter = completer;
    sendPort.send(<String, dynamic>{'cmd': 'flush', 'seq': seq});

    try {
      final result = await completer.future.timeout(
        const Duration(seconds: 6),
        onTimeout: () => _lastTranscript,
      );
      return result.isNotEmpty ? result : _lastTranscript;
    } finally {
      if (identical(_flushCompleter, completer)) _flushCompleter = null;
    }
  }

  Future<void> cancel() async {
    _cancelRequested = true;
    _listening = false;
    _paused = false;
    _diagWatch.stop();
    _pcmCarryByte = null;
    _sessionId++;

    final client = _activeClient;
    if (client != null) {
      _activeClient = null;
      client.close();
    }

    final pending = _flushCompleter;
    _flushCompleter = null;
    if (pending != null && !pending.isCompleted) {
      pending.complete('');
    }

    await _audioSub?.cancel();
    _audioSub = null;
    try {
      await _recorder.stop();
    } catch (_) {}
    _workerSendPort?.send(const <String, dynamic>{'cmd': 'reset'});
  }

  Future<void> _disposeWorker() async {
    final sp = _workerSendPort;
    _workerSendPort = null;
    _loadedEngine = null;
    if (sp != null) {
      try {
        sp.send(const <String, dynamic>{'cmd': 'dispose'});
      } catch (_) {}
    }
    final pendingInit = _initCompleter;
    _initCompleter = null;
    if (pendingInit != null && !pendingInit.isCompleted) {
      pendingInit.complete(false);
    }
    final pendingFlush = _flushCompleter;
    _flushCompleter = null;
    if (pendingFlush != null && !pendingFlush.isCompleted) {
      pendingFlush.complete('');
    }
    await _workerSub?.cancel();
    _workerSub = null;
    _receivePort?.close();
    _receivePort = null;
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
  }

  Future<void> _safeDelete(File f) async {
    try {
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  void dispose() {
    unawaited(cancel());
    unawaited(_disposeWorker());
    _recorder.dispose();
  }
}

class _CancelledException implements Exception {
  const _CancelledException();
}

void _sttIsolateEntry(SendPort mainPort) {
  final port = ReceivePort();
  mainPort.send(port.sendPort);

  final worker = _SherpaWorker(mainPort);
  port.listen((dynamic raw) {
    if (raw is! Map) return;
    final cmd = raw['cmd'] as String? ?? '';
    switch (cmd) {
      case 'init':
        worker.init(
          engineName: raw['engine'] as String? ?? '',
          modelDir: raw['modelDir'] as String? ?? '',
          vadPath: raw['vadPath'] as String? ?? '',
          dllDir: raw['dllDir'] as String? ?? '',
          threads: raw['threads'] as int? ?? 2,
        );
        break;
      case 'start':
        worker.start();
        break;
      case 'audio':
        final ttd = raw['pcm'] as TransferableTypedData?;
        if (ttd != null) {
          worker.pushAudio(ttd.materialize().asFloat32List());
        }
        break;
      case 'pause':
        worker.paused = true;
        break;
      case 'resume':
        worker.paused = false;
        break;
      case 'reset':
        worker.reset();
        break;
      case 'flush':
        final seq = raw['seq'] as int? ?? 0;
        worker.flush(seq);
        break;
      case 'dispose':
        worker.dispose();
        port.close();
        break;
    }
  });
}

class _SherpaWorker {
  final SendPort _mainPort;
  static const int _sampleRate = 16000;
  static const int _vadWindow = 512;
  static const int _minPartialSamples = 5600; // 0.35s
  static const int _partialStepSamples = 1600; // 0.10s new audio
  static const int _partialIntervalMs = 360;
  static const int _maxSegmentSamples = 16000 * 16; // 16s safety cap for long verses
  static const int _preRollMaxSamples = 5600; // 0.35s pre-roll to preserve opening word
  static const int _fallbackSilenceCommitSamples = 13600; // 0.85s
  static const double _fallbackSpeechRms = 0.025;

  String _engineName = '';
  sherpa_onnx.OfflineRecognizer? _offlineRec;
  sherpa_onnx.OnlineRecognizer? _onlineRec;
  sherpa_onnx.OnlineStream? _onlineStream;
  sherpa_onnx.VoiceActivityDetector? _vad;

  bool paused = false;
  final List<String> _committed = [];
  String _activeText = '';
  String _lastEmitted = '';

  final List<double> _activeBuffer = [];
  final List<double> _preRollBuffer = [];
  final List<double> _vadCarry = [];
  int _samplesSinceDecode = 0;
  int _silenceSamples = 0;
  bool _hasSpeechInBuffer = false;
  DateTime _lastDecodeAt = DateTime.fromMillisecondsSinceEpoch(0);
  int _committedSegmentsCount = 0;
  int _lastSegSamples = 0;
  int _maxSegSamples = 0;

  _SherpaWorker(this._mainPort);

  void _recordSegmentDiag(int sampleCount) {
    _committedSegmentsCount++;
    _lastSegSamples = sampleCount;
    if (sampleCount > _maxSegSamples) _maxSegSamples = sampleCount;
    _mainPort.send(<String, dynamic>{
      'type': 'diag',
      'segments': _committedSegmentsCount,
      'lastSegSamples': _lastSegSamples,
      'maxSegSamples': _maxSegSamples,
    });
  }

  void init({
    required String engineName,
    required String modelDir,
    required String vadPath,
    required String dllDir,
    required int threads,
  }) {
    try {
      try {
        sherpa_onnx.initBindings();
      } catch (_) {
        sherpa_onnx.initBindings(dllDir);
      }

      dispose();
      _engineName = engineName;
      final sep = Platform.pathSeparator;
      String vadError = '';

      if (engineName == WindowsSttEngine.senseVoiceRealtime.name) {
        final cfg = sherpa_onnx.OfflineRecognizerConfig(
          model: sherpa_onnx.OfflineModelConfig(
            senseVoice: sherpa_onnx.OfflineSenseVoiceModelConfig(
              model: '$modelDir${sep}model.int8.onnx',
              language: 'ko',
              useInverseTextNormalization: true,
            ),
            tokens: '$modelDir${sep}tokens.txt',
            numThreads: threads,
            debug: false,
          ),
        );
        _offlineRec = sherpa_onnx.OfflineRecognizer(cfg);

        if (vadPath.isNotEmpty) {
          try {
            final vadCfg = sherpa_onnx.VadModelConfig(
              sileroVad: sherpa_onnx.SileroVadModelConfig(
                model: vadPath,
                threshold: 0.35,
                minSilenceDuration: 0.85,
                minSpeechDuration: 0.10,
                windowSize: _vadWindow,
                maxSpeechDuration: 15.0,
              ),
              sampleRate: _sampleRate,
              numThreads: 1,
              debug: false,
            );
            _vad = sherpa_onnx.VoiceActivityDetector(
              config: vadCfg,
              bufferSizeInSeconds: 30,
            );
          } catch (e) {
            _vad = null;
            vadError = '$e';
          }
        } else {
          vadError = 'VAD 파일 없음';
        }
      } else if (engineName == WindowsSttEngine.zipformerStreaming.name) {
        final cfg = sherpa_onnx.OnlineRecognizerConfig(
          model: sherpa_onnx.OnlineModelConfig(
            transducer: sherpa_onnx.OnlineTransducerModelConfig(
              encoder: '$modelDir${sep}encoder-epoch-99-avg-1.int8.onnx',
              decoder: '$modelDir${sep}decoder-epoch-99-avg-1.int8.onnx',
              joiner: '$modelDir${sep}joiner-epoch-99-avg-1.int8.onnx',
            ),
            tokens: '$modelDir${sep}tokens.txt',
            numThreads: threads.clamp(2, 4),
            debug: false,
          ),
          enableEndpoint: true,
          rule1MinTrailingSilence: 3.0,
          rule2MinTrailingSilence: 1.8,
          rule3MinUtteranceLength: 30,
        );
        _onlineRec = sherpa_onnx.OnlineRecognizer(cfg);
        _onlineStream = _onlineRec!.createStream();
      } else {
        throw Exception('지원하지 않는 실시간 엔진입니다: $engineName');
      }
      _mainPort.send(<String, dynamic>{
        'type': 'ready',
        'vadLoaded': _vad != null,
        'vadError': vadError,
      });
    } catch (e) {
      dispose();
      _mainPort.send(<String, dynamic>{
        'type': 'error',
        'message': '실시간 음성 엔진 초기화 실패: $e',
      });
    }
  }

  void start() {
    paused = false;
    reset();
  }

  void reset() {
    _committed.clear();
    _activeText = '';
    _lastEmitted = '';
    _activeBuffer.clear();
    _preRollBuffer.clear();
    _vadCarry.clear();
    _samplesSinceDecode = 0;
    _silenceSamples = 0;
    _hasSpeechInBuffer = false;
    _lastDecodeAt = DateTime.fromMillisecondsSinceEpoch(0);
    _committedSegmentsCount = 0;
    _lastSegSamples = 0;
    _maxSegSamples = 0;
    _onlineSamplesSinceEndpoint = 0;
    _vad?.reset();
    final online = _onlineRec;
    final stream = _onlineStream;
    if (online != null && stream != null) {
      online.reset(stream);
    }
  }

  void pushAudio(Float32List samples) {
    if (paused || samples.isEmpty) return;
    if (_engineName == WindowsSttEngine.zipformerStreaming.name) {
      _pushOnline(samples);
    } else {
      _pushSenseVoice(samples);
    }
  }

  int _onlineSamplesSinceEndpoint = 0;

  void _pushOnline(Float32List samples) {
    final rec = _onlineRec;
    final stream = _onlineStream;
    if (rec == null || stream == null) return;
    _onlineSamplesSinceEndpoint += samples.length;
    stream.acceptWaveform(samples: samples, sampleRate: _sampleRate);
    while (rec.isReady(stream)) {
      rec.decode(stream);
    }
    final text = WindowsRealtimeSttService.cleanRealtimeText(
      rec.getResult(stream).text,
    );
    _activeText = text;
    if (rec.isEndpoint(stream)) {
      if (text.isNotEmpty) {
        _committed.add(text);
        _recordSegmentDiag(_onlineSamplesSinceEndpoint);
      }
      _onlineSamplesSinceEndpoint = 0;
      _activeText = '';
      rec.reset(stream);
    }
    _emitIfChanged();
  }

  void _pushSenseVoice(Float32List samples) {
    final rec = _offlineRec;
    if (rec == null) return;

    final vad = _vad;
    if (vad != null) {
      _vadCarry.addAll(samples);
      while (_vadCarry.length >= _vadWindow) {
        final frame = Float32List(_vadWindow);
        for (int i = 0; i < _vadWindow; i++) {
          frame[i] = _vadCarry[i];
        }
        _vadCarry.removeRange(0, _vadWindow);
        vad.acceptWaveform(frame);
      }

      // Commit any finished speech segments produced by Silero VAD.
      bool poppedAny = false;
      while (!vad.isEmpty()) {
        final seg = vad.front();
        vad.pop();
        poppedAny = true;
        if (seg.samples.length >= 2400) {
          final text = _decodeOffline(seg.samples);
          if (text.isNotEmpty) _committed.add(text);
          _recordSegmentDiag(seg.samples.length);
        }
      }
      if (poppedAny) {
        _activeBuffer.clear();
        _activeText = '';
        _samplesSinceDecode = 0;
        _hasSpeechInBuffer = false;
        _emitIfChanged();
      }

      if (vad.isDetected()) {
        if (!_hasSpeechInBuffer && _preRollBuffer.isNotEmpty) {
          _activeBuffer.addAll(_preRollBuffer);
          _samplesSinceDecode += _preRollBuffer.length;
          _preRollBuffer.clear();
        }
        _hasSpeechInBuffer = true;
        _activeBuffer.addAll(samples);
        _samplesSinceDecode += samples.length;
        if (_activeBuffer.length > _maxSegmentSamples) {
          final len = _activeBuffer.length;
          final text = _decodeOffline(Float32List.fromList(_activeBuffer));
          if (text.isNotEmpty) _committed.add(text);
          _recordSegmentDiag(len);
          _activeBuffer.clear();
          _preRollBuffer.clear();
          _activeText = '';
          _samplesSinceDecode = 0;
          _hasSpeechInBuffer = false;
          _emitIfChanged();
        } else {
          _maybePartialDecode();
        }
      } else {
        // Keep trailing samples gently while speech hasn't flushed yet;
        // otherwise maintain a short pre-roll window so opening words aren't clipped.
        if (_hasSpeechInBuffer) {
          _activeBuffer.addAll(samples);
          _samplesSinceDecode += samples.length;
        } else {
          _preRollBuffer.addAll(samples);
          if (_preRollBuffer.length > _preRollMaxSamples) {
            _preRollBuffer.removeRange(
              0,
              _preRollBuffer.length - _preRollMaxSamples,
            );
          }
        }
      }
      return;
    }

    // Energy-based VAD fallback when Silero VAD file is unavailable.
    final rms = WindowsRealtimeSttService.computeRms(samples);
    if (rms >= _fallbackSpeechRms) {
      if (!_hasSpeechInBuffer && _preRollBuffer.isNotEmpty) {
        _activeBuffer.addAll(_preRollBuffer);
        _samplesSinceDecode += _preRollBuffer.length;
        _preRollBuffer.clear();
      }
      _hasSpeechInBuffer = true;
      _silenceSamples = 0;
      _activeBuffer.addAll(samples);
      _samplesSinceDecode += samples.length;
    } else if (_hasSpeechInBuffer) {
      _activeBuffer.addAll(samples);
      _silenceSamples += samples.length;
      _samplesSinceDecode += samples.length;
      if (_silenceSamples >= _fallbackSilenceCommitSamples) {
        final len = _activeBuffer.length;
        final text = _decodeOffline(Float32List.fromList(_activeBuffer));
        if (text.isNotEmpty) _committed.add(text);
        _recordSegmentDiag(len);
        _activeBuffer.clear();
        _preRollBuffer.clear();
        _activeText = '';
        _samplesSinceDecode = 0;
        _silenceSamples = 0;
        _hasSpeechInBuffer = false;
        _emitIfChanged();
        return;
      }
    } else {
      _preRollBuffer.addAll(samples);
      if (_preRollBuffer.length > _preRollMaxSamples) {
        _preRollBuffer.removeRange(
          0,
          _preRollBuffer.length - _preRollMaxSamples,
        );
      }
    }

    if (_hasSpeechInBuffer && _activeBuffer.length >= _maxSegmentSamples) {
      final len = _activeBuffer.length;
      final text = _decodeOffline(Float32List.fromList(_activeBuffer));
      if (text.isNotEmpty) _committed.add(text);
      _recordSegmentDiag(len);
      _activeBuffer.clear();
      _preRollBuffer.clear();
      _activeText = '';
      _samplesSinceDecode = 0;
      _silenceSamples = 0;
      _hasSpeechInBuffer = false;
      _emitIfChanged();
      return;
    }

    if (_hasSpeechInBuffer) {
      _maybePartialDecode();
    }
  }

  void _maybePartialDecode() {
    if (_activeBuffer.length < _minPartialSamples ||
        _samplesSinceDecode < _partialStepSamples) {
      return;
    }
    final now = DateTime.now();
    if (now.difference(_lastDecodeAt).inMilliseconds < _partialIntervalMs) {
      return;
    }
    _lastDecodeAt = now;
    _samplesSinceDecode = 0;
    final partial = _decodeOffline(Float32List.fromList(_activeBuffer));
    if (partial.isNotEmpty) {
      _activeText = partial;
      _emitIfChanged();
    }
  }

  String _decodeOffline(Float32List agcSamples) {
    final rec = _offlineRec;
    if (rec == null || agcSamples.length < 1600) return '';
    // Samples are already AGC-leveled; apply only a gentle peak polish to avoid
    // amplifying quiet room-noise segments.
    final normalized = WindowsRealtimeSttService.normalizePcmSamples(
      agcSamples,
      targetPeak: 0.82,
      maxGain: 2.0,
      minPeak: 0.05,
    );
    final stream = rec.createStream();
    try {
      stream.acceptWaveform(samples: normalized, sampleRate: _sampleRate);
      rec.decode(stream);
      final raw = rec.getResult(stream).text;
      return WindowsRealtimeSttService.cleanRealtimeText(raw);
    } finally {
      stream.free();
    }
  }

  void flush(int seq) {
    if (_engineName == WindowsSttEngine.zipformerStreaming.name) {
      final rec = _onlineRec;
      final stream = _onlineStream;
      if (rec != null && stream != null) {
        // Feed 0.4s trailing zeros so the transducer emits final trailing syllables.
        stream.acceptWaveform(
          samples: Float32List(6400),
          sampleRate: _sampleRate,
        );
        stream.inputFinished();
        while (rec.isReady(stream)) {
          rec.decode(stream);
        }
        final tail = WindowsRealtimeSttService.cleanRealtimeText(
          rec.getResult(stream).text,
        );
        if (tail.isNotEmpty) {
          _committed.add(tail);
          _recordSegmentDiag(_onlineSamplesSinceEndpoint);
        }
        _onlineSamplesSinceEndpoint = 0;
        _activeText = '';
        rec.reset(stream);
      }
    } else {
      final vad = _vad;
      bool committedFromVad = false;
      if (vad != null) {
        if (_vadCarry.isNotEmpty) {
          final padded = Float32List(_vadWindow);
          for (int i = 0; i < _vadCarry.length && i < _vadWindow; i++) {
            padded[i] = _vadCarry[i];
          }
          vad.acceptWaveform(padded);
          _vadCarry.clear();
        }
        vad.flush();
        while (!vad.isEmpty()) {
          final seg = vad.front();
          vad.pop();
          committedFromVad = true;
          if (seg.samples.length >= 1600) {
            final text = _decodeOffline(seg.samples);
            if (text.isNotEmpty) _committed.add(text);
            _recordSegmentDiag(seg.samples.length);
          }
        }
        vad.reset();
      }
      if (!committedFromVad && _activeBuffer.length >= 2400) {
        final buf = Float32List.fromList(_activeBuffer);
        if (WindowsRealtimeSttService.computeRms(buf) >= 0.015) {
          final tail = _decodeOffline(buf);
          if (tail.isNotEmpty) _committed.add(tail);
          _recordSegmentDiag(buf.length);
        }
      }
      _activeBuffer.clear();
      _preRollBuffer.clear();
      _vadCarry.clear();
      _activeText = '';
      _hasSpeechInBuffer = false;
    }

    final combined =
        WindowsRealtimeSttService.combineSegments(_committed, _activeText);
    _lastEmitted = combined;
    _mainPort.send(<String, dynamic>{
      'type': 'flushed',
      'seq': seq,
      'text': combined,
    });
  }

  void _emitIfChanged() {
    final combined =
        WindowsRealtimeSttService.combineSegments(_committed, _activeText);
    if (combined == _lastEmitted || combined.isEmpty) return;
    _lastEmitted = combined;
    _mainPort.send(<String, dynamic>{
      'type': 'transcript',
      'text': combined,
    });
  }

  void dispose() {
    _vad?.free();
    _vad = null;
    _onlineStream?.free();
    _onlineStream = null;
    _onlineRec?.free();
    _onlineRec = null;
    _offlineRec?.free();
    _offlineRec = null;
  }
}
