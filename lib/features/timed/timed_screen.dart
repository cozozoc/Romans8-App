import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';
import '../../core/models/bible_book.dart';
import '../../core/services/blank_engine.dart';
import '../../core/services/karaoke_engine.dart';
import '../../core/services/speech_service.dart';
import '../../core/state/app_controller.dart';
import '../../core/theme/app_theme.dart';
import 'timed_result_screen.dart';

class TimedScreen extends StatefulWidget {
  final AppController controller;
  final List<VerseEntry>? overrideVerses;
  final String? titleOverride;

  const TimedScreen({
    super.key,
    required this.controller,
    this.overrideVerses,
    this.titleOverride,
  });

  @override
  State<TimedScreen> createState() => _TimedScreenState();
}

class _TimedScreenState extends State<TimedScreen>
    with SingleTickerProviderStateMixin {
  final SpeechService _speech = SpeechService();
  final ScrollController _scrollController = ScrollController();
  late final Ticker _ticker;
  late final List<VerseEntry> _verses;
  late final TimedKaraokeSchedule _schedule;
  late final List<Set<int>> _blankSets;
  late final List<GlobalKey> _rowKeys;

  double _accumulatedMs = 0;
  double _elapsedMs = 0;
  int _activeVi = 0;
  int _lastRenderKey = -1;
  bool _paused = false;
  bool _finished = false;
  bool _transcribing = false;
  String _spokenTranscript = '';
  String _micStatus = '';
  double? _downloadProgress;
  bool _micActive = false;

  @override
  void initState() {
    super.initState();
    final s = widget.controller.settings;
    _verses = widget.overrideVerses ?? widget.controller.selectedVerses;
    _schedule = KaraokeEngine.buildSchedule(
      _verses,
      s.timedTotalSeconds * 1000.0,
    );
    _blankSets = _verses.map((v) {
      if (s.timedDisplayMode != TimedDisplayMode.blanks) return <int>{};
      return BlankEngine.pickBlankIndices(
        BlankEngine.splitWords(v.text),
        s.blankLevel,
        seedOffset: v.verseNum,
      );
    }).toList();
    _rowKeys = List.generate(_verses.length, (_) => GlobalKey());

    _ticker = createTicker(_onTick);
    if (_verses.isNotEmpty) {
      _startMicAndTicker();
    }
  }

  Future<void> _startMicAndTicker() async {
    try {
      final ok = await _speech.startListening(
        continuous: true,
        onStatus: (p, msg) {
          if (!mounted || _finished) return;
          setState(() {
            _downloadProgress = p;
            _micStatus = msg;
          });
        },
        onResult: (text, _) {
          if (!mounted || _finished) return;
          setState(() => _spokenTranscript = text);
        },
      );
      if (!mounted || _finished) return;
      setState(() {
        _micActive = ok;
        _downloadProgress = null;
      });
    } catch (e) {
      if (!mounted || _finished) return;
      setState(() {
        _micActive = false;
        _downloadProgress = null;
        _micStatus = '마이크 준비 오류: $e';
      });
    }
    if (mounted && !_finished && !_paused) {
      _ticker.start();
    }
  }

  int _computeRenderKey(double ms, int vi, int remainSec) {
    if (vi >= _schedule.verses.length) return -1;
    final vs = _schedule.verses[vi];
    int sylCursor = 0;
    for (final wt in vs.words) {
      if (wt.isSep) continue;
      if (ms < wt.startMs) break;
      for (final syl in wt.syllables) {
        if (ms >= syl.startMs) {
          sylCursor++;
        } else {
          break;
        }
      }
      if (ms < wt.endMs) break;
    }
    // Pack active verse, syllable cursor, and remaining seconds to avoid 60-120fps rebuilds.
    return (vi * 1000000) + (sylCursor * 1000) + (remainSec % 1000);
  }

  void _onTick(Duration elapsed) {
    if (_finished || _paused || _verses.isEmpty) return;
    final ms = _accumulatedMs + elapsed.inMilliseconds.toDouble();
    if (ms >= _schedule.totalDurationMs) {
      _elapsedMs = _schedule.totalDurationMs;
      _finishNow();
      return;
    }

    int nextVi = _activeVi;
    while (nextVi < _schedule.verses.length - 1 &&
        ms >= _schedule.verses[nextVi].endMs) {
      nextVi++;
    }
    final changedVerse = nextVi != _activeVi;
    final remainSec = ((_schedule.totalDurationMs - ms) / 1000)
        .ceil()
        .clamp(0, widget.controller.settings.timedTotalSeconds);
    final renderKey = _computeRenderKey(ms, nextVi, remainSec);

    _elapsedMs = ms;
    _activeVi = nextVi;

    if (changedVerse || renderKey != _lastRenderKey) {
      _lastRenderKey = renderKey;
      setState(() {});
    }

    if (changedVerse &&
        widget.controller.settings.timedViewMode == TimedViewMode.cumulative) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _finished) return;
        _scrollToVerse(nextVi);
      });
    }
  }

  void _scrollToVerse(int index) {
    if (index < 0 || index >= _rowKeys.length) return;
    final ctx = _rowKeys[index].currentContext;
    if (ctx != null) {
      Scrollable.ensureVisible(
        ctx,
        alignment: 0.42,
        duration: const Duration(milliseconds: 350),
        curve: Curves.easeOutCubic,
      );
      return;
    }
    // Fallback when ListView.builder has not mounted an off-screen row.
    if (_scrollController.hasClients && _schedule.verses.length > 1) {
      final maxExtent = _scrollController.position.maxScrollExtent;
      final ratio = index / (_schedule.verses.length - 1);
      _scrollController.animateTo(
        (maxExtent * ratio).clamp(0.0, maxExtent),
        duration: const Duration(milliseconds: 350),
        curve: Curves.easeOutCubic,
      );
    }
  }

  Future<void> _togglePause() async {
    if (_finished || _transcribing || _verses.isEmpty) return;
    if (_paused) {
      setState(() {
        _paused = false;
        _lastRenderKey = -1;
      });
      await _speech.resume();
      if (mounted && !_finished && !_paused) {
        _ticker.start();
      }
    } else {
      _accumulatedMs = _elapsedMs;
      _ticker.stop();
      setState(() => _paused = true);
      await _speech.pause();
    }
  }

  Future<void> _finishNow() async {
    if (_finished) return;
    _finished = true;
    _paused = false;
    _ticker.stop();
    if (mounted && _speech.isBatchWhisper && _micActive) {
      setState(() {
        _transcribing = true;
        _micStatus = '로컬 Whisper(오프라인)로 전체 암송을 채점하는 중…';
      });
    }
    final batchText = await _speech.stopAndTranscribe(
      onStatus: (p, msg) {
        if (!mounted) return;
        setState(() {
          _downloadProgress = p;
          _micStatus = msg;
        });
      },
    );
    final finalTranscript =
        batchText.isNotEmpty ? batchText : _spokenTranscript;
    if (!mounted) return;
    final report = KaraokeEngine.gradePassage(
      _verses,
      finalTranscript,
      elapsedSeconds: (_elapsedMs / 1000).round(),
    );
    await widget.controller.recordPassageResults(report.results);
    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(
        builder: (_) => TimedResultScreen(
          controller: widget.controller,
          report: report,
          overrideVerses: widget.overrideVerses,
          titleOverride: widget.titleOverride,
        ),
      ),
    );
  }

  @override
  void dispose() {
    _ticker.dispose();
    _scrollController.dispose();
    _speech.cancel();
    _speech.dispose();
    super.dispose();
  }

  String _fmt(int sec) {
    final mm = (sec ~/ 60).toString().padLeft(2, '0');
    final ss = (sec % 60).toString().padLeft(2, '0');
    return '$mm:$ss';
  }

  String _plainBlankText(VerseSchedule vs, Set<int> blankSet) {
    final buf = StringBuffer();
    for (final wt in vs.words) {
      if (wt.isSep) {
        buf.write('\n');
      } else if (blankSet.contains(wt.wordIdx)) {
        buf.write('${'_' * wt.text.length.clamp(2, 5)} ');
      } else {
        buf.write('${wt.text} ');
      }
    }
    return buf.toString().trimRight();
  }

  InlineSpan _buildActiveWordSpan(
    WordTiming wt,
    bool isBlank,
    ColorScheme cs,
  ) {
    if (wt.isSep) {
      return const TextSpan(text: '\n');
    }
    if (isBlank) {
      final sung = _elapsedMs >= wt.endMs;
      final current = !sung && _elapsedMs >= wt.startMs;
      return TextSpan(
        text: '${'_' * wt.text.length.clamp(2, 5)} ',
        style: TextStyle(
          fontWeight: FontWeight.w800,
          color: sung || current ? cs.primary : cs.outline,
          backgroundColor: current
              ? cs.primaryContainer
              : (sung ? cs.primaryContainer.withValues(alpha: 0.45) : null),
        ),
      );
    }

    return TextSpan(
      children: [
        for (final syl in wt.syllables)
          TextSpan(
            text: syl.char,
            style: TextStyle(
              fontWeight:
                  _elapsedMs >= syl.startMs ? FontWeight.w800 : FontWeight.w500,
              color: _elapsedMs >= syl.startMs
                  ? cs.primary
                  : cs.onSurfaceVariant,
              backgroundColor: (_elapsedMs >= syl.startMs &&
                      _elapsedMs < syl.endMs &&
                      syl.endMs > syl.startMs)
                  ? cs.primaryContainer
                  : null,
            ),
          ),
        const TextSpan(text: ' '),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final s = widget.controller.settings;
    final book = widget.controller.currentBook;

    if (_verses.isEmpty) {
      return Scaffold(
        appBar: AppBar(title: Text(widget.titleOverride ?? book.name)),
        body: const Center(child: Text('선택한 범위에 구절이 없습니다.')),
      );
    }

    final totalMs = _schedule.totalDurationMs;
    final remainSec =
        ((totalMs - _elapsedMs) / 1000).ceil().clamp(0, s.timedTotalSeconds);
    final pct = totalMs > 0 ? (_elapsedMs / totalMs).clamp(0.0, 1.0) : 0.0;
    final isCum = s.timedViewMode == TimedViewMode.cumulative;
    final isWarn = remainSec <= 30 && remainSec > 10;
    final isCrit = remainSec <= 10;
    final headerName = widget.titleOverride ?? book.name;

    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop && !_finished) {
          _finished = true;
          _ticker.stop();
          _speech.cancel();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            '$headerName · ${isCum ? "전체 누적" : "한 절씩"} (${_activeVi + 1}/${_verses.length})',
          ),
          actions: [
            Container(
              margin: const EdgeInsets.only(right: 12),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: isCrit
                    ? cs.errorContainer
                    : (isWarn
                        ? AppTheme.warningBackground(theme.brightness)
                        : cs.primaryContainer),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                _paused ? '일시정지 ${_fmt(remainSec)}' : '남은 ${_fmt(remainSec)}',
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  color: isCrit
                      ? cs.onErrorContainer
                      : (isWarn
                          ? AppTheme.warningForeground(theme.brightness)
                          : cs.onPrimaryContainer),
                ),
              ),
            ),
          ],
        ),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 860),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  LinearProgressIndicator(
                    value: pct,
                    minHeight: 8,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  const SizedBox(height: 12),
                  Expanded(
                    child: Card(
                      child: isCum
                          ? ListView.builder(
                              controller: _scrollController,
                              padding: const EdgeInsets.all(16),
                              itemCount: _schedule.verses.length,
                              itemBuilder: (context, vi) {
                                final vs = _schedule.verses[vi];
                                final isActive = vi == _activeVi;
                                final isDone = vi < _activeVi;
                                final blankSet = _blankSets[vi];
                                return Container(
                                  key: _rowKeys[vi],
                                  margin: const EdgeInsets.only(bottom: 10),
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 12, vertical: 10),
                                  decoration: BoxDecoration(
                                    color: isActive
                                        ? cs.surfaceContainerHighest
                                            .withValues(alpha: 0.65)
                                        : Colors.transparent,
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border(
                                      left: BorderSide(
                                        width: 3.5,
                                        color: isActive
                                            ? cs.primary
                                            : Colors.transparent,
                                      ),
                                    ),
                                  ),
                                  child: Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.baseline,
                                    textBaseline: TextBaseline.alphabetic,
                                    children: [
                                      SizedBox(
                                        width: widget.overrideVerses != null
                                            ? 112
                                            : 46,
                                        child: Text(
                                          widget.overrideVerses != null
                                              ? vs.label
                                              : '${vs.verseNum}${book.itemUnit}',
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w800,
                                            color: isActive || isDone
                                                ? cs.primary
                                                : cs.onSurfaceVariant,
                                          ),
                                        ),
                                      ),
                                      Expanded(
                                        child: isActive
                                            ? Text.rich(
                                                TextSpan(
                                                  style: const TextStyle(
                                                    fontSize: 19,
                                                    height: 1.7,
                                                  ),
                                                  children: [
                                                    for (final wt in vs.words)
                                                      _buildActiveWordSpan(
                                                        wt,
                                                        blankSet.contains(
                                                            wt.wordIdx),
                                                        cs,
                                                      ),
                                                  ],
                                                ),
                                              )
                                            : Text(
                                                _plainBlankText(vs, blankSet),
                                                style: TextStyle(
                                                  fontSize: 19,
                                                  height: 1.7,
                                                  fontWeight: isDone
                                                      ? FontWeight.w700
                                                      : FontWeight.w500,
                                                  color: isDone
                                                      ? cs.primary
                                                      : cs.onSurfaceVariant,
                                                ),
                                              ),
                                      ),
                                    ],
                                  ),
                                );
                              },
                            )
                          : Center(
                              child: SingleChildScrollView(
                                padding: const EdgeInsets.all(24),
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Chip(
                                      label: Text(
                                        _schedule.verses[_activeVi].label,
                                        style: const TextStyle(
                                            fontWeight: FontWeight.w800),
                                      ),
                                    ),
                                    const SizedBox(height: 18),
                                    Text.rich(
                                      TextSpan(
                                        style: const TextStyle(
                                          fontSize: 24,
                                          height: 1.75,
                                        ),
                                        children: [
                                          for (final wt in _schedule
                                              .verses[_activeVi].words)
                                            _buildActiveWordSpan(
                                              wt,
                                              _blankSets[_activeVi]
                                                  .contains(wt.wordIdx),
                                              cs,
                                            ),
                                        ],
                                      ),
                                      textAlign: TextAlign.center,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 10),
                    decoration: BoxDecoration(
                      color:
                          cs.surfaceContainerHighest.withValues(alpha: 0.55),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            if (_transcribing)
                              const SizedBox(
                                width: 16,
                                height: 16,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              )
                            else
                              Icon(
                                _paused
                                    ? Icons.pause_circle_outline_rounded
                                    : Icons.mic_rounded,
                                size: 18,
                                color: _paused
                                    ? cs.onSurfaceVariant
                                    : (_micActive ? cs.error : cs.outline),
                              ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                _paused
                                    ? '일시정지됨 · 계속 버튼을 누르면 이어서 진행합니다.'
                                    : (_spokenTranscript.isNotEmpty
                                        ? _spokenTranscript
                                        : (_micStatus.isNotEmpty
                                            ? _micStatus
                                            : (_micActive
                                                ? '노래방 색 변화에 맞춰 끝까지 암송해 주세요…'
                                                : '마이크 없이 페이스 연습 중입니다.'))),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                        if (_downloadProgress != null) ...[
                          const SizedBox(height: 6),
                          LinearProgressIndicator(
                            value: _downloadProgress!.clamp(0.0, 1.0),
                            borderRadius: BorderRadius.circular(999),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      OutlinedButton(
                        onPressed: _transcribing
                            ? null
                            : () => Navigator.of(context).pop(),
                        child: const Text('중단'),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton.icon(
                        onPressed: _transcribing ? null : _togglePause,
                        icon: Icon(_paused
                            ? Icons.play_arrow_rounded
                            : Icons.pause_rounded),
                        label: Text(_paused ? '계속' : '일시정지'),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: _transcribing ? null : _finishNow,
                          icon: const Icon(Icons.check_circle_outline_rounded),
                          label: Text(
                            _transcribing
                                ? '채점 중…'
                                : '끝내고 채점',
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
