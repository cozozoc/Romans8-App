import 'dart:async';
import 'package:material_ui/material_ui.dart';
import '../../core/models/bible_book.dart';
import '../../core/services/tts_service.dart';
import '../../core/state/app_controller.dart';
import '../../core/theme/app_theme.dart';

class ReadAloudScreen extends StatefulWidget {
  final AppController controller;
  final List<VerseEntry>? overrideVerses;
  final String? titleOverride;
  final int initialIndex;
  final bool autoPlay;

  const ReadAloudScreen({
    super.key,
    required this.controller,
    this.overrideVerses,
    this.titleOverride,
    this.initialIndex = 0,
    this.autoPlay = false,
  });

  @override
  State<ReadAloudScreen> createState() => _ReadAloudScreenState();
}

class _ReadAloudScreenState extends State<ReadAloudScreen> {
  static const List<double> _speedOptions = [0.8, 1.0, 1.2, 1.4];
  static const List<int> _repeatOptions = [1, 3, 0]; // 0 = infinite loop

  final TtsService _tts = TtsService();
  final ScrollController _scrollController = ScrollController();

  late final List<VerseEntry> _verses;
  late final List<GlobalKey> _rowKeys;

  int _activeIdx = 0;
  int _repeatDone = 0;
  bool _playing = false;
  bool _initializing = true;
  bool _koreanVoiceMissing = false;
  String _statusMsg = '';
  int _progressStart = -1;
  int _progressEnd = -1;
  int _spokenPrefixLen = 0;
  int _playToken = 0;
  Timer? _gapTimer;

  String _bookKeyFor(VerseEntry v) =>
      v.bookKey.isNotEmpty ? v.bookKey : widget.controller.currentBook.key;

  @override
  void initState() {
    super.initState();
    _verses = widget.overrideVerses ?? widget.controller.selectedVerses;
    _activeIdx = _verses.isEmpty
        ? 0
        : widget.initialIndex.clamp(0, _verses.length - 1);
    _rowKeys = List.generate(_verses.length, (_) => GlobalKey());
    _initTts();
  }

  Future<void> _initTts() async {
    final s = widget.controller.settings;
    final ok = await _tts.ensureInitialized(
      speed: s.ttsSpeed,
      preferredVoiceName: s.ttsVoiceName,
    );
    if (!mounted) return;
    setState(() {
      _initializing = false;
      _koreanVoiceMissing = ok && _tts.koreanVoiceMissing;
      if (!ok) {
        _statusMsg = '이 기기에서 음성 합성을 초기화할 수 없습니다.';
      }
    });
    if (ok && widget.autoPlay && _verses.isNotEmpty) {
      unawaited(_playVerse(_activeIdx, resetRepeat: true));
    }
  }

  @override
  void dispose() {
    _playToken++;
    _gapTimer?.cancel();
    _tts.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _cancelPendingGap() {
    _gapTimer?.cancel();
    _gapTimer = null;
  }

  Future<void> _playVerse(int idx, {bool resetRepeat = true}) async {
    if (_verses.isEmpty || _initializing) return;
    final clamped = idx.clamp(0, _verses.length - 1);
    _cancelPendingGap();
    final token = ++_playToken;

    final s = widget.controller.settings;
    final verse = _verses[clamped];
    final spoken = TtsService.prepareTextForSpeech(
      verse,
      readLabel: s.ttsReadLabel,
    );
    final rawBody = TtsService.prepareTextForSpeech(verse, readLabel: false);
    final prefixLen = spoken.endsWith(rawBody)
        ? spoken.length - rawBody.length
        : (spoken.length - rawBody.length).clamp(0, spoken.length);

    setState(() {
      _activeIdx = clamped;
      if (resetRepeat) _repeatDone = 0;
      _playing = true;
      _statusMsg = '';
      _progressStart = -1;
      _progressEnd = -1;
      _spokenPrefixLen = prefixLen;
    });

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _scrollToVerse(clamped);
    });

    await _tts.setSpeed(s.ttsSpeed);
    final started = await _tts.speak(
      text: spoken,
      onProgress: (start, end, _) {
        if (!mounted || token != _playToken) return;
        setState(() {
          _progressStart = start;
          _progressEnd = end;
        });
      },
      onComplete: () {
        if (!mounted || token != _playToken) return;
        _handleVerseFinished(token);
      },
      onError: (err) {
        if (!mounted || token != _playToken) return;
        setState(() {
          _playing = false;
          _statusMsg = err;
          _progressStart = -1;
          _progressEnd = -1;
        });
      },
    );

    if (!started && mounted && token == _playToken) {
      setState(() {
        _playing = false;
        _progressStart = -1;
        _progressEnd = -1;
      });
    }
  }

  void _handleVerseFinished(int token) {
    final repeatTarget = widget.controller.settings.ttsRepeatCount;
    final nextRepeatDone = _repeatDone + 1;

    // Repeat current verse when looping infinitely (0) or below repeatTarget.
    if (repeatTarget == 0 || nextRepeatDone < repeatTarget) {
      setState(() {
        _repeatDone = nextRepeatDone;
        _progressStart = -1;
        _progressEnd = -1;
      });
      _gapTimer = Timer(const Duration(milliseconds: 800), () {
        if (!mounted || token != _playToken) return;
        unawaited(_playVerse(_activeIdx, resetRepeat: false));
      });
      return;
    }

    if (_activeIdx < _verses.length - 1) {
      setState(() {
        _progressStart = -1;
        _progressEnd = -1;
      });
      _gapTimer = Timer(const Duration(milliseconds: 450), () {
        if (!mounted || token != _playToken) return;
        unawaited(_playVerse(_activeIdx + 1, resetRepeat: true));
      });
      return;
    }

    // Reached end of passage.
    setState(() {
      _playing = false;
      _repeatDone = 0;
      _progressStart = -1;
      _progressEnd = -1;
      _statusMsg = '선택한 말씀 낭독을 모두 마쳤습니다.';
    });
  }

  Future<void> _stop() async {
    _playToken++;
    _cancelPendingGap();
    await _tts.stop();
    if (!mounted) return;
    setState(() {
      _playing = false;
      _repeatDone = 0;
      _progressStart = -1;
      _progressEnd = -1;
    });
  }

  Future<void> _togglePlay() async {
    if (_playing) {
      await _stop();
    } else {
      await _playVerse(_activeIdx, resetRepeat: true);
    }
  }

  Future<void> _stepVerse(int delta) async {
    final next = (_activeIdx + delta).clamp(0, _verses.length - 1);
    if (next == _activeIdx) return;
    if (_playing) {
      await _playVerse(next, resetRepeat: true);
    } else {
      setState(() {
        _activeIdx = next;
        _repeatDone = 0;
        _progressStart = -1;
        _progressEnd = -1;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _scrollToVerse(next);
      });
    }
  }

  void _scrollToVerse(int index) {
    if (index < 0 || index >= _rowKeys.length) return;
    final ctx = _rowKeys[index].currentContext;
    if (ctx != null) {
      Scrollable.ensureVisible(
        ctx,
        alignment: 0.35,
        duration: const Duration(milliseconds: 350),
        curve: Curves.easeOutCubic,
      );
      return;
    }
    if (_scrollController.hasClients && _verses.length > 1) {
      final maxExtent = _scrollController.position.maxScrollExtent;
      final ratio = index / (_verses.length - 1);
      _scrollController.animateTo(
        (maxExtent * ratio).clamp(0.0, maxExtent),
        duration: const Duration(milliseconds: 350),
        curve: Curves.easeOutCubic,
      );
    }
  }

  Future<void> _cycleSpeed() async {
    final s = widget.controller.settings;
    int nextIdx = 0;
    for (int i = 0; i < _speedOptions.length; i++) {
      if ((_speedOptions[i] - s.ttsSpeed).abs() < 0.05) {
        nextIdx = (i + 1) % _speedOptions.length;
        break;
      }
    }
    final nextSpeed = _speedOptions[nextIdx];
    await widget.controller.updateSettings(s.copyWith(ttsSpeed: nextSpeed));
    await _tts.setSpeed(nextSpeed);
    if (mounted) setState(() {});
  }

  Future<void> _cycleRepeat() async {
    final s = widget.controller.settings;
    final idx = _repeatOptions.indexOf(s.ttsRepeatCount);
    final next = _repeatOptions[(idx + 1) % _repeatOptions.length];
    await widget.controller.updateSettings(s.copyWith(ttsRepeatCount: next));
    if (mounted) {
      setState(() => _repeatDone = 0);
    }
  }

  Future<void> _toggleReadLabel() async {
    final s = widget.controller.settings;
    await widget.controller
        .updateSettings(s.copyWith(ttsReadLabel: !s.ttsReadLabel));
    if (mounted) setState(() {});
  }

  String _repeatLabel(int repeatCount) {
    if (repeatCount == 0) return '무한 반복';
    if (repeatCount == 3) return '3회 반복';
    return '1회 읽기';
  }

  Future<void> _showVoiceSheet() async {
    final voices = _tts.koreanVoices;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) {
        final p = ctx.palette;
        return Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '한국어 낭독 음성 선택',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                  color: p.ink,
                ),
              ),
              const SizedBox(height: 12),
              if (voices.isEmpty)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: p.warningSoft,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Text(
                    '기기에 설치된 한국어 TTS 음성이 감지되지 않았습니다.\n'
                    'Windows: 설정 > 시간 및 언어 > 언어 및 지역 > 한국어 > 음성 옵션\n'
                    'Android: 설정 > 일반 > 텍스트 음성 변환(TTS) > 한국어 음성 데이터 설치',
                    style: TextStyle(
                      fontSize: 13,
                      color: p.warning,
                      height: 1.55,
                    ),
                  ),
                )
              else
                Flexible(
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: voices.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 6),
                    itemBuilder: (_, i) {
                      final v = voices[i];
                      final active = _tts.activeVoice == v;
                      return Material(
                        color: active ? p.accentSoft : p.recessed,
                        borderRadius: BorderRadius.circular(14),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(14),
                          onTap: () async {
                            await _tts.setVoice(v);
                            await widget.controller.updateSettings(
                              widget.controller.settings
                                  .copyWith(ttsVoiceName: v.name),
                            );
                            if (ctx.mounted) Navigator.of(ctx).pop();
                            if (mounted) setState(() {});
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 14, vertical: 12),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                color: active ? p.accent : p.border,
                              ),
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  active
                                      ? Icons.check_circle_rounded
                                      : Icons.record_voice_over_outlined,
                                  size: 19,
                                  color: active ? p.accent : p.inkMuted,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        v.displayName,
                                        style: TextStyle(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w800,
                                          color: active ? p.accent : p.ink,
                                        ),
                                      ),
                                      Text(
                                        v.locale,
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          color: p.inkMuted,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  int _mapSpokenOffsetToDisplay(List<String> parts, int spokenOffset) {
    int sPos = 0;
    int dPos = 0;
    for (int i = 0; i < parts.length; i++) {
      final len = parts[i].length;
      if (spokenOffset <= sPos + len) {
        return dPos + (spokenOffset - sPos).clamp(0, len);
      }
      sPos += len;
      dPos += len;
      if (i < parts.length - 1) {
        if (spokenOffset < sPos + 2) {
          return dPos;
        }
        sPos += 2; // '. '
        dPos += 1; // '\n'
      }
    }
    return dPos;
  }

  Widget _buildActiveVerseText(VerseEntry v, AppPalette p) {
    final parts = v.text
        .split(RegExp(r'\s*/\s*'))
        .map((part) => part.replaceAll(RegExp(r'\s+'), ' ').trim())
        .where((part) => part.isNotEmpty)
        .toList();
    final displayText = parts.join('\n');
    final relStartRaw = _progressStart - _spokenPrefixLen;
    final relEndRaw = _progressEnd - _spokenPrefixLen;
    final relStart = relStartRaw >= 0
        ? _mapSpokenOffsetToDisplay(parts, relStartRaw)
        : -1;
    final relEnd = relEndRaw >= 0
        ? _mapSpokenOffsetToDisplay(parts, relEndRaw)
        : -1;
    final canHighlight = _playing &&
        relStart >= 0 &&
        relEnd > relStart &&
        relStart < displayText.length;

    if (!canHighlight) {
      return Text(
        displayText,
        style: TextStyle(
          fontSize: 21,
          height: 1.85,
          fontWeight: FontWeight.w600,
          color: p.ink,
        ),
      );
    }

    final safeEnd = relEnd.clamp(relStart, displayText.length);
    return Text.rich(
      TextSpan(
        style: TextStyle(
          fontSize: 21,
          height: 1.85,
          fontWeight: FontWeight.w600,
          color: p.ink,
        ),
        children: [
          TextSpan(
            text: displayText.substring(0, relStart),
            style: TextStyle(color: p.accent),
          ),
          TextSpan(
            text: displayText.substring(relStart, safeEnd),
            style: TextStyle(
              color: p.gold,
              backgroundColor: p.goldSoft,
              fontWeight: FontWeight.w800,
            ),
          ),
          TextSpan(
            text: displayText.substring(safeEnd),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final s = widget.controller.settings;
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
    final progress = (_activeIdx + 1) / _verses.length;
    final repeatCount = s.ttsRepeatCount;

    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          _playToken++;
          _cancelPendingGap();
          _tts.stop();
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
                '소리내어 읽기 · ${_activeIdx + 1}/${_verses.length}',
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
            IconButton(
              tooltip: '음성 선택',
              onPressed: _initializing ? null : _showVoiceSheet,
              icon: Icon(
                Icons.record_voice_over_outlined,
                color: _koreanVoiceMissing ? p.warning : p.ink,
              ),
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
                  valueColor: AlwaysStoppedAnimation<Color>(p.gold),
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
                        final bk = _bookKeyFor(v);
                        final starred =
                            widget.controller.isBookmarked(bk, v.verseNum);

                        return GestureDetector(
                          onTap: () => _playVerse(i, resetRepeat: true),
                          child: AnimatedContainer(
                            key: _rowKeys[i],
                            duration: const Duration(milliseconds: 240),
                            curve: Curves.easeOutCubic,
                            margin: const EdgeInsets.only(bottom: 10),
                            padding: EdgeInsets.symmetric(
                              horizontal: isActive ? 20 : 14,
                              vertical: isActive ? 18 : 12,
                            ),
                            decoration: BoxDecoration(
                              color: isActive ? p.surface : Colors.transparent,
                              borderRadius: BorderRadius.circular(22),
                              border: Border.all(
                                color: isActive
                                    ? p.gold.withValues(alpha: 0.5)
                                    : Colors.transparent,
                                width: isActive ? 1.4 : 1,
                              ),
                              boxShadow: isActive ? p.cardShadow : null,
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Text(
                                      widget.overrideVerses != null
                                          ? v.label
                                          : '${v.verseNum}${book.itemUnit}',
                                      style: TextStyle(
                                        fontSize: isActive ? 13 : 12,
                                        fontWeight: FontWeight.w800,
                                        color: isActive ? p.gold : p.inkMuted,
                                        fontFeatures: AppTheme.tabular,
                                      ),
                                    ),
                                    if (isActive &&
                                        _playing &&
                                        repeatCount != 1) ...[
                                      const SizedBox(width: 8),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 8, vertical: 2),
                                        decoration: BoxDecoration(
                                          color: p.goldSoft,
                                          borderRadius:
                                              BorderRadius.circular(999),
                                        ),
                                        child: Text(
                                          repeatCount == 0
                                              ? '${_repeatDone + 1}회째'
                                              : '${_repeatDone + 1}/$repeatCount회',
                                          style: TextStyle(
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.w800,
                                            color: p.gold,
                                            fontFeatures: AppTheme.tabular,
                                          ),
                                        ),
                                      ),
                                    ],
                                    const Spacer(),
                                    if (isActive && _playing)
                                      Padding(
                                        padding:
                                            const EdgeInsets.only(right: 4),
                                        child: Icon(
                                          Icons.graphic_eq_rounded,
                                          size: 17,
                                          color: p.gold,
                                        ),
                                      ),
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
                                const SizedBox(height: 6),
                                isActive
                                    ? _buildActiveVerseText(v, p)
                                    : Text(
                                        v.text.replaceAll(
                                            RegExp(r'\s*/\s*'), '\n'),
                                        style: TextStyle(
                                          fontSize: 17.5,
                                          height: 1.65,
                                          color: p.inkMuted,
                                        ),
                                      ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),

                  // Status or voice warning strip
                  if (_statusMsg.isNotEmpty || _koreanVoiceMissing)
                    Container(
                      margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 10),
                      decoration: BoxDecoration(
                        color:
                            _koreanVoiceMissing ? p.warningSoft : p.surface,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: _koreanVoiceMissing
                              ? p.warning.withValues(alpha: 0.35)
                              : p.border,
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            _koreanVoiceMissing
                                ? Icons.info_outline_rounded
                                : Icons.check_circle_outline_rounded,
                            size: 17,
                            color: _koreanVoiceMissing ? p.warning : p.accent,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _statusMsg.isNotEmpty
                                  ? _statusMsg
                                  : '한국어 TTS 음성이 설치되어 있지 않습니다. 우측 상단 음성 아이콘에서 안내를 확인하세요.',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: _koreanVoiceMissing
                                    ? p.warning
                                    : p.inkMuted,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),

                  // Floating Bottom Audio Player Dock
                  Container(
                    margin: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: p.surface,
                      borderRadius: BorderRadius.circular(24),
                      border: Border.all(color: p.border),
                      boxShadow: p.dockShadow,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            _controlPill(
                              p,
                              icon: Icons.speed_rounded,
                              label: '${s.ttsSpeed.toStringAsFixed(1)}×',
                              active: (s.ttsSpeed - 1.0).abs() > 0.05,
                              onTap: _cycleSpeed,
                            ),
                            const SizedBox(width: 8),
                            _controlPill(
                              p,
                              icon: Icons.repeat_rounded,
                              label: _repeatLabel(repeatCount),
                              active: repeatCount != 1,
                              onTap: _cycleRepeat,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: _controlPill(
                                p,
                                icon: Icons.tag_rounded,
                                label: '번호 읽기',
                                active: s.ttsReadLabel,
                                onTap: _toggleReadLabel,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            _navCircle(
                              p,
                              tooltip: '이전 구절',
                              icon: Icons.skip_previous_rounded,
                              onTap: _activeIdx > 0
                                  ? () => _stepVerse(-1)
                                  : null,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Material(
                                color: _playing ? p.gold : p.accent,
                                borderRadius: BorderRadius.circular(18),
                                child: InkWell(
                                  borderRadius: BorderRadius.circular(18),
                                  onTap: _initializing ? null : _togglePlay,
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 20, vertical: 14),
                                    child: Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        Icon(
                                          _playing
                                              ? Icons.stop_rounded
                                              : Icons.volume_up_rounded,
                                          size: 20,
                                          color: _playing
                                              ? Colors.white
                                              : Theme.of(context)
                                                  .colorScheme
                                                  .onPrimary,
                                        ),
                                        const SizedBox(width: 8),
                                        Text(
                                          _playing ? '낭독 정지' : '소리내어 읽기',
                                          style: TextStyle(
                                            fontSize: 14.5,
                                            fontWeight: FontWeight.w800,
                                            color: _playing
                                                ? Colors.white
                                                : Theme.of(context)
                                                    .colorScheme
                                                    .onPrimary,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            _navCircle(
                              p,
                              tooltip: '다음 구절',
                              icon: Icons.skip_next_rounded,
                              onTap: _activeIdx < _verses.length - 1
                                  ? () => _stepVerse(1)
                                  : null,
                            ),
                          ],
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

  Widget _controlPill(
    AppPalette p, {
    required IconData icon,
    required String label,
    required bool active,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
        decoration: BoxDecoration(
          color: active ? p.goldSoft : p.recessed,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: active ? p.gold.withValues(alpha: 0.45) : p.border,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 15, color: active ? p.gold : p.inkMuted),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  color: active ? p.gold : p.inkMuted,
                  fontFeatures: AppTheme.tabular,
                ),
              ),
            ),
          ],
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
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                color: onTap == null ? Colors.transparent : p.border,
              ),
            ),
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
