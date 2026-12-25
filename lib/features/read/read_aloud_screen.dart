import 'package:material_ui/material_ui.dart';
import '../../core/models/bible_book.dart';
import '../../core/services/blank_engine.dart';
import '../../core/services/karaoke_engine.dart';
import '../../core/services/speech_service.dart';
import '../../core/services/windows_realtime_stt.dart';
import '../../core/state/app_controller.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/mic_pulse_button.dart';
import '../../core/widgets/pill_segment.dart';

class ReadAloudScreen extends StatefulWidget {
  final AppController controller;
  final List<VerseEntry>? overrideVerses;
  final String? titleOverride;
  final int initialIndex;

  const ReadAloudScreen({
    super.key,
    required this.controller,
    this.overrideVerses,
    this.titleOverride,
    this.initialIndex = 0,
  });

  @override
  State<ReadAloudScreen> createState() => _ReadAloudScreenState();
}

class _ReadAloudScreenState extends State<ReadAloudScreen> {
  final SpeechService _speech = SpeechService();
  final ScrollController _scrollController = ScrollController();

  late final List<VerseEntry> _verses;
  late final List<GlobalKey> _rowKeys;

  int _activeIdx = 0;
  final Set<int> _completedVerses = {};
  ReadingCursorState _cursor = const ReadingCursorState();
  final Set<int> _stickyReadWordIndices = {};

  bool _listening = false;
  bool _starting = false;
  String _statusMsg = '';
  double? _downloadProgress;
  String _liveTranscript = '';
  int _consumedNormChars = 0;
  bool _allCompleted = false;

  String _bookKeyFor(VerseEntry v) =>
      v.bookKey.isNotEmpty ? v.bookKey : widget.controller.currentBook.key;

  WindowsSttEngine get _realtimeEngine {
    final saved = widget.controller.settings.windowsSttEngine;
    // Batch Whisper cannot drive a live word-by-word cursor.
    return saved == WindowsSttEngine.zipformerStreaming
        ? WindowsSttEngine.zipformerStreaming
        : WindowsSttEngine.senseVoiceRealtime;
  }

  bool get _fallbackFromWhisper =>
      _speech.isWindowsDesktop &&
      widget.controller.settings.windowsSttEngine ==
          WindowsSttEngine.whisperTurbo;

  @override
  void initState() {
    super.initState();
    _verses = widget.overrideVerses ?? widget.controller.selectedVerses;
    _activeIdx = _verses.isEmpty
        ? 0
        : widget.initialIndex.clamp(0, _verses.length - 1);
    _rowKeys = List.generate(_verses.length, (_) => GlobalKey());
    if (_verses.isNotEmpty) {
      _cursor = KaraokeEngine.trackReadingCursor(_verses[_activeIdx], '');
    }
  }

  @override
  void dispose() {
    _speech.cancel();
    _speech.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  int _currentNormalizedLen() {
    return KaraokeEngine.normalizeKorean(
      KaraokeEngine.stripWhisperArtifacts(_liveTranscript),
    ).length;
  }

  void _resetCursorForVerse(int idx, {bool consumeExistingSpeech = true}) {
    _activeIdx = idx.clamp(0, _verses.length - 1);
    _stickyReadWordIndices.clear();
    if (consumeExistingSpeech) {
      _consumedNormChars = _currentNormalizedLen();
    }
    _cursor = KaraokeEngine.trackReadingCursor(_verses[_activeIdx], '');
  }

  void _applyTranscript(String fullText) {
    if (_verses.isEmpty || _allCompleted) return;
    _liveTranscript = fullText;
    final cleanFull = KaraokeEngine.normalizeKorean(
      KaraokeEngine.stripWhisperArtifacts(fullText),
    );
    if (_consumedNormChars > cleanFull.length) {
      _consumedNormChars = cleanFull.length;
    }

    bool advancedAny = false;
    bool finishedAll = false;
    int safety = 0;

    while (_activeIdx < _verses.length && safety < _verses.length + 2) {
      safety++;
      final tail = cleanFull.substring(_consumedNormChars);
      final nextVerse =
          _activeIdx + 1 < _verses.length ? _verses[_activeIdx + 1] : null;
      final state = KaraokeEngine.trackReadingCursor(
        _verses[_activeIdx],
        tail,
        nextVerse: nextVerse,
      );

      if (state.verseComplete) {
        _completedVerses.add(_activeIdx);
        _consumedNormChars =
            (_consumedNormChars + state.consumedNormChars).clamp(
          0,
          cleanFull.length,
        );
        _stickyReadWordIndices.clear();
        advancedAny = true;

        if (_activeIdx < _verses.length - 1) {
          _activeIdx++;
          _cursor = KaraokeEngine.trackReadingCursor(_verses[_activeIdx], '');
          continue;
        } else {
          finishedAll = true;
          _allCompleted = true;
          _cursor = state;
          break;
        }
      } else {
        _stickyReadWordIndices.addAll(state.readWordIndices);
        _cursor = ReadingCursorState(
          readWordIndices: Set<int>.from(_stickyReadWordIndices),
          nextWordIdx: state.nextWordIdx,
          matchedWords: _stickyReadWordIndices.length,
          totalWords: state.totalWords,
          verseComplete: false,
          consumedNormChars: state.consumedNormChars,
        );
        break;
      }
    }

    if (finishedAll) {
      _listening = false;
      _statusMsg = '선택한 말씀 ${_verses.length}절을 모두 소리내어 읽었습니다!';
      _speech.stop();
    }

    if (mounted) {
      setState(() {});
    }

    if (advancedAny) {
      final target = _activeIdx;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _scrollToVerse(target);
      });
    }
  }

  Future<void> _toggleMic() async {
    if (_verses.isEmpty || _starting) return;
    if (_listening) {
      await _speech.stop();
      if (!mounted) return;
      setState(() {
        _listening = false;
        _downloadProgress = null;
        if (_statusMsg.contains('듣는 중')) _statusMsg = '';
      });
      return;
    }

    if (_allCompleted) {
      _restartAll();
    }

    final engine = _realtimeEngine;
    setState(() {
      _starting = true;
      _liveTranscript = '';
      _consumedNormChars = 0;
      _downloadProgress = null;
      _statusMsg = _speech.isWindowsDesktop
          ? '${WindowsRealtimeSttService.specFor(engine).shortLabel} 준비 중…'
          : '마이크를 준비하는 중…';
    });

    try {
      final ok = await _speech.startListening(
        continuous: true,
        windowsSttEngine: engine,
        onStatus: (p, msg) {
          if (!mounted) return;
          setState(() {
            _downloadProgress = p;
            _statusMsg = msg;
          });
        },
        onResult: (text, _) {
          if (!mounted) return;
          _applyTranscript(text);
        },
      );
      if (!mounted) return;
      if (!ok) {
        setState(() {
          _starting = false;
          _listening = false;
          _downloadProgress = null;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              _statusMsg.isNotEmpty
                  ? _statusMsg
                  : '마이크 음성 인식을 시작할 수 없습니다. 마이크 권한을 확인해 주세요.',
            ),
          ),
        );
        return;
      }
      setState(() {
        _starting = false;
        _listening = true;
        _downloadProgress = null;
        if (_fallbackFromWhisper) {
          _statusMsg = '실시간 커서 추적을 위해 SenseVoice 엔진을 사용합니다. 본문을 소리내어 읽어 주세요.';
        } else if (!_statusMsg.contains('듣는 중')) {
          _statusMsg = '본문을 소리내어 읽어 주세요. 읽은 단어에 맞춰 커서가 이동합니다.';
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _starting = false;
        _listening = false;
        _downloadProgress = null;
        _statusMsg = '마이크 시작 오류: $e';
      });
    }
  }

  void _jumpToVerse(int idx) {
    if (_verses.isEmpty) return;
    final next = idx.clamp(0, _verses.length - 1);
    setState(() {
      _allCompleted = false;
      _resetCursorForVerse(next, consumeExistingSpeech: true);
      if (_statusMsg.contains('모두 소리내어')) _statusMsg = '';
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _scrollToVerse(next);
    });
  }

  void _restartAll() {
    setState(() {
      _completedVerses.clear();
      _allCompleted = false;
      _statusMsg = '';
      _liveTranscript = '';
      _consumedNormChars = 0;
      _resetCursorForVerse(0, consumeExistingSpeech: false);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _scrollToVerse(0);
    });
  }

  void _scrollToVerse(int index) {
    if (index < 0 || index >= _rowKeys.length) return;
    final ctx = _rowKeys[index].currentContext;
    if (ctx != null) {
      Scrollable.ensureVisible(
        ctx,
        alignment: 0.32,
        duration: const Duration(milliseconds: 320),
        curve: Curves.easeOutCubic,
      );
      return;
    }
    if (_scrollController.hasClients && _verses.length > 1) {
      final maxExtent = _scrollController.position.maxScrollExtent;
      final ratio = index / (_verses.length - 1);
      _scrollController.animateTo(
        (maxExtent * ratio).clamp(0.0, maxExtent),
        duration: const Duration(milliseconds: 320),
        curve: Curves.easeOutCubic,
      );
    }
  }

  Future<void> _showEngineSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, sheetSetState) {
            final p = ctx.palette;
            final current = _realtimeEngine;
            return SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '실시간 읽기 엔진 (Windows 오프라인)',
                      style: TextStyle(
                        fontSize: 16.5,
                        fontWeight: FontWeight.w800,
                        color: p.ink,
                      ),
                    ),
                    const SizedBox(height: 12),
                    PillSegment<WindowsSttEngine>(
                      height: 40,
                      value: current,
                      onChanged: (next) async {
                        if (_listening) {
                          await _speech.stop();
                        }
                        await widget.controller.updateSettings(
                          widget.controller.settings
                              .copyWith(windowsSttEngine: next),
                        );
                        if (mounted) {
                          setState(() => _listening = false);
                        }
                        sheetSetState(() {});
                      },
                      options: const [
                        PillSegmentOption(
                          value: WindowsSttEngine.senseVoiceRealtime,
                          label: 'SenseVoice · 실시간',
                        ),
                        PillSegmentOption(
                          value: WindowsSttEngine.zipformerStreaming,
                          label: 'Zipformer · 스트리밍',
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Text(
                      WindowsRealtimeSttService.specFor(current).description,
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.5,
                        color: p.inkMuted,
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildActiveVerseWords(VerseEntry v, AppPalette p) {
    final tokens = BlankEngine.splitWords(v.text);
    final readSet = _cursor.readWordIndices;
    final nextIdx = _cursor.nextWordIdx;

    return Wrap(
      spacing: 6,
      runSpacing: 9,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (int i = 0; i < tokens.length; i++)
          if (tokens[i] == '/')
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: Text(
                '/',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: p.inkFaint,
                ),
              ),
            )
          else
            _buildWordChip(
              word: tokens[i],
              isRead: readSet.contains(i),
              isCursor: !_allCompleted && i == nextIdx,
              p: p,
            ),
      ],
    );
  }

  Widget _buildWordChip({
    required String word,
    required bool isRead,
    required bool isCursor,
    required AppPalette p,
  }) {
    if (isCursor) {
      return AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: p.goldSoft,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: _listening ? p.gold : p.gold.withValues(alpha: 0.55),
            width: _listening ? 1.8 : 1.2,
          ),
        ),
        child: Text(
          word,
          style: TextStyle(
            fontSize: 21,
            height: 1.35,
            fontWeight: FontWeight.w800,
            color: p.gold,
          ),
        ),
      );
    }

    if (isRead) {
      return AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
        decoration: BoxDecoration(
          color: p.successSoft,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(
          word,
          style: TextStyle(
            fontSize: 20.5,
            height: 1.35,
            fontWeight: FontWeight.w700,
            color: p.success,
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
      child: Text(
        word,
        style: TextStyle(
          fontSize: 20.5,
          height: 1.35,
          fontWeight: FontWeight.w600,
          color: p.ink,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final book = widget.controller.currentBook;

    if (_verses.isEmpty) {
      return Scaffold(
        appBar: AppBar(title: Text(widget.titleOverride ?? book.name)),
        body: Center(
          child: Text(
            '선택한 범위에 구절이 없습니다.',
            style: TextStyle(color: p.inkMuted),
          ),
        ),
      );
    }

    final headerName = widget.titleOverride ?? book.name;
    final doneCount = _completedVerses.length;
    final progress = doneCount / _verses.length;
    final curWordTail = _liveTranscript.isEmpty
        ? ''
        : _liveTranscript;

    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          _speech.cancel();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                headerName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 15.5,
                  fontWeight: FontWeight.w800,
                  color: p.ink,
                ),
              ),
              Text(
                '소리내어 읽기 · 읽음 $doneCount/${_verses.length}절',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: p.inkMuted,
                  fontFeatures: AppTheme.tabular,
                ),
              ),
            ],
          ),
          actions: [
            if (_speech.isWindowsDesktop)
              IconButton(
                tooltip: '음성 인식 엔진',
                onPressed: _showEngineSheet,
                icon: Icon(Icons.tune_rounded, color: p.ink),
              ),
            IconButton(
              tooltip: '처음부터 다시 읽기',
              onPressed: _restartAll,
              icon: Icon(Icons.restart_alt_rounded, color: p.inkMuted),
            ),
            const SizedBox(width: 6),
          ],
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(3),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: LinearProgressIndicator(
                  value: progress,
                  minHeight: 3,
                  backgroundColor: p.recessed,
                  valueColor: AlwaysStoppedAnimation<Color>(p.success),
                ),
              ),
            ),
          ),
        ),
        body: SafeArea(
          top: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 860),
              child: Column(
                children: [
                  Expanded(
                    child: ListView.builder(
                      controller: _scrollController,
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
                      itemCount: _verses.length,
                      itemBuilder: (context, i) {
                        final v = _verses[i];
                        final isActive = i == _activeIdx;
                        final isDone = _completedVerses.contains(i);
                        final bk = _bookKeyFor(v);
                        final starred =
                            widget.controller.isBookmarked(bk, v.verseNum);

                        return GestureDetector(
                          onTap: () => _jumpToVerse(i),
                          child: AnimatedContainer(
                            key: _rowKeys[i],
                            duration: const Duration(milliseconds: 220),
                            curve: Curves.easeOutCubic,
                            margin: const EdgeInsets.only(bottom: 10),
                            padding: EdgeInsets.symmetric(
                              horizontal: isActive ? 20 : 14,
                              vertical: isActive ? 18 : 12,
                            ),
                            decoration: BoxDecoration(
                              color: isActive
                                  ? p.surface
                                  : (isDone
                                      ? p.successSoft.withValues(alpha: 0.45)
                                      : Colors.transparent),
                              borderRadius: BorderRadius.circular(22),
                              border: Border.all(
                                color: isActive
                                    ? (_listening
                                        ? p.gold
                                        : p.gold.withValues(alpha: 0.55))
                                    : (isDone
                                        ? p.success.withValues(alpha: 0.25)
                                        : Colors.transparent),
                                width: isActive ? 1.6 : 1,
                              ),
                              boxShadow: isActive ? p.cardShadow : null,
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Container(
                                      padding: EdgeInsets.symmetric(
                                        horizontal: isActive ? 9 : 0,
                                        vertical: isActive ? 3 : 0,
                                      ),
                                      decoration: isActive
                                          ? BoxDecoration(
                                              color: p.goldSoft,
                                              borderRadius:
                                                  BorderRadius.circular(999),
                                            )
                                          : null,
                                      child: Text(
                                        widget.overrideVerses != null
                                            ? v.label
                                            : '${v.verseNum}${book.itemUnit}',
                                        style: TextStyle(
                                          fontSize: isActive ? 12.5 : 12,
                                          fontWeight: FontWeight.w800,
                                          color: isActive
                                              ? p.gold
                                              : (isDone
                                                  ? p.success
                                                  : p.inkMuted),
                                          fontFeatures: AppTheme.tabular,
                                        ),
                                      ),
                                    ),
                                    if (isDone) ...[
                                      const SizedBox(width: 8),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 7,
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          color: p.successSoft,
                                          borderRadius:
                                              BorderRadius.circular(999),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(
                                              Icons.check_rounded,
                                              size: 12,
                                              color: p.success,
                                            ),
                                            const SizedBox(width: 3),
                                            Text(
                                              '읽음',
                                              style: TextStyle(
                                                fontSize: 10.5,
                                                fontWeight: FontWeight.w800,
                                                color: p.success,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ] else if (isActive && _listening) ...[
                                      const SizedBox(width: 8),
                                      Text(
                                        '커서 추적 중 · ${_cursor.matchedWords}/${_cursor.totalWords}',
                                        style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w700,
                                          color: p.gold,
                                          fontFeatures: AppTheme.tabular,
                                        ),
                                      ),
                                    ],
                                    const Spacer(),
                                    InkWell(
                                      borderRadius: BorderRadius.circular(999),
                                      onTap: () async {
                                        await widget.controller
                                            .toggleBookmark(bk, v.verseNum);
                                        if (mounted) setState(() {});
                                      },
                                      child: Padding(
                                        padding: const EdgeInsets.all(4),
                                        child: Icon(
                                          starred
                                              ? Icons.star_rounded
                                              : Icons.star_outline_rounded,
                                          size: 19,
                                          color: starred ? p.gold : p.inkFaint,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                isActive
                                    ? _buildActiveVerseWords(v, p)
                                    : Text(
                                        v.text.replaceAll(
                                            RegExp(r'\s*/\s*'), '\n'),
                                        style: TextStyle(
                                          fontSize: 17.5,
                                          height: 1.65,
                                          color: isDone
                                              ? p.inkMuted.withValues(alpha: 0.78)
                                              : p.inkMuted,
                                        ),
                                      ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),

                  // Live mic recognition status bar
                  Container(
                    margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 11),
                    decoration: BoxDecoration(
                      color: _allCompleted ? p.successSoft : p.surface,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: _allCompleted
                            ? p.success.withValues(alpha: 0.45)
                            : (_listening
                                ? p.danger.withValues(alpha: 0.45)
                                : p.border),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            if (_starting)
                              SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: p.accent,
                                ),
                              )
                            else
                              Icon(
                                _allCompleted
                                    ? Icons.check_circle_rounded
                                    : (_listening
                                        ? Icons.graphic_eq_rounded
                                        : Icons.mic_none_rounded),
                                size: 18,
                                color: _allCompleted
                                    ? p.success
                                    : (_listening ? p.danger : p.accent),
                              ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                _listening && curWordTail.isNotEmpty
                                    ? curWordTail
                                    : (_statusMsg.isNotEmpty
                                        ? _statusMsg
                                        : '마이크를 켜고 본문을 소리내어 읽으면 자동으로 다음 절로 이동합니다.'),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: _allCompleted ? p.success : p.ink,
                                ),
                              ),
                            ),
                            if (_listening && _cursor.totalWords > 0) ...[
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 3),
                                decoration: BoxDecoration(
                                  color: p.goldSoft,
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  '${_cursor.matchedWords}/${_cursor.totalWords}',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w800,
                                    color: p.gold,
                                    fontFeatures: AppTheme.tabular,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                        if (_speech.isWindowsDesktop) ...[
                          const SizedBox(height: 5),
                          Text(
                            WindowsRealtimeSttService.specFor(_realtimeEngine)
                                .shortLabel,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: p.inkFaint,
                            ),
                          ),
                        ],
                        if (_downloadProgress != null) ...[
                          const SizedBox(height: 8),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(999),
                            child: LinearProgressIndicator(
                              value: _downloadProgress!.clamp(0.0, 1.0),
                              minHeight: 5,
                              backgroundColor: p.recessed,
                              valueColor:
                                  AlwaysStoppedAnimation<Color>(p.accent),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),

                  // Bottom Mic Control Dock
                  Container(
                    margin: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
                    decoration: BoxDecoration(
                      color: p.surface,
                      borderRadius: BorderRadius.circular(24),
                      border: Border.all(color: p.border),
                      boxShadow: p.dockShadow,
                    ),
                    child: Row(
                      children: [
                        _navCircle(
                          p,
                          tooltip: '이전 구절',
                          icon: Icons.chevron_left_rounded,
                          onTap: _activeIdx > 0
                              ? () => _jumpToVerse(_activeIdx - 1)
                              : null,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: MicPulseButton(
                            listening: _listening,
                            processing: _starting,
                            label: _starting
                                ? '마이크 준비 중…'
                                : (_listening
                                    ? '읽기 중지'
                                    : (_allCompleted
                                        ? '처음부터 다시 읽기'
                                        : '마이크로 읽기 시작')),
                            onPressed: _toggleMic,
                          ),
                        ),
                        const SizedBox(width: 12),
                        _navCircle(
                          p,
                          tooltip: '다음 구절',
                          icon: Icons.chevron_right_rounded,
                          onTap: _activeIdx < _verses.length - 1
                              ? () => _jumpToVerse(_activeIdx + 1)
                              : null,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _navCircle(
    AppPalette p, {
    required String tooltip,
    required IconData icon,
    required VoidCallback? onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: onTap == null ? p.recessed.withValues(alpha: 0.5) : p.recessed,
        shape: CircleBorder(
          side: BorderSide(color: p.border),
        ),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: SizedBox(
            width: 48,
            height: 48,
            child: Icon(
              icon,
              size: 24,
              color: onTap == null ? p.inkFaint : p.ink,
            ),
          ),
        ),
      ),
    );
  }
}
