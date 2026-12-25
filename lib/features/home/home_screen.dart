import 'package:material_ui/material_ui.dart';
import '../../core/models/bible_book.dart';
import '../../core/services/karaoke_engine.dart';
import '../../core/state/app_controller.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/brand_mark.dart';
import '../../core/widgets/level_track.dart';
import '../../core/widgets/pill_segment.dart';
import '../../core/widgets/progress_ring.dart';
import '../memorize/memorize_screen.dart';
import '../read/read_aloud_screen.dart';
import '../timed/timed_screen.dart';

class HomeScreen extends StatefulWidget {
  final AppController controller;

  const HomeScreen({super.key, required this.controller});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  String _selectedCategory = 'all';
  String _testamentFilter = 'all'; // 'all' | 'ot' | 'nt'
  String _searchQuery = '';
  int _mobileTab = 0;

  static const _categories = <(String, String)>[
    ('all', '전체'),
    ('bible-66', '성경 66권'),
    ('bible-memory', '성경암송'),
    ('training', '훈련교재'),
    ('eunice', '유니게'),
  ];

  String _categoryLabel(String cat) {
    if (cat == 'bible-ot') return '구약 · 개역한글';
    if (cat == 'bible-nt') return '신약 · 개역한글';
    for (final c in _categories) {
      if (c.$1 == cat) return c.$2;
    }
    return '훈련교재';
  }

  String _formatClock(int totalSec) {
    final mm = (totalSec ~/ 60).toString().padLeft(2, '0');
    final ss = (totalSec % 60).toString().padLeft(2, '0');
    return '$mm:$ss';
  }

  void _setTimedSeconds(int totalSec) {
    final clamped = totalSec.clamp(15, 3600);
    final s = widget.controller.settings;
    widget.controller.updateSettings(
      s.copyWith(
        timedMinutes: clamped ~/ 60,
        timedSeconds: clamped % 60,
      ),
    );
  }

  List<BibleBook> _filteredBooks(List<BibleBook> all) {
    final q = _searchQuery.trim().toLowerCase();
    return all.where((b) {
      if (_selectedCategory != 'all' && b.category != _selectedCategory) {
        return false;
      }
      if (q.isNotEmpty && !b.name.toLowerCase().contains(q)) {
        return false;
      }
      return true;
    }).toList();
  }

  int _bookMasteredCount(BibleBook book) {
    final entries = book.sliceVerses(book.startVerse, book.endVerse);
    return widget.controller.masteredCountFor(entries);
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final p = context.palette;
        final s = controller.settings;

        if (!controller.ready) {
          return Scaffold(
            body: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const BrandMark(size: 56),
                  const SizedBox(height: 16),
                  CircularProgressIndicator(strokeWidth: 2.5, color: p.accent),
                ],
              ),
            ),
          );
        }

        if (controller.loadError != null) {
          return Scaffold(
            body: Center(
              child: Padding(
                padding: const EdgeInsets.all(28),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.error_outline_rounded, size: 48, color: p.danger),
                    const SizedBox(height: 12),
                    Text(controller.loadError!, textAlign: TextAlign.center),
                    const SizedBox(height: 16),
                    FilledButton.icon(
                      onPressed: controller.init,
                      icon: const Icon(Icons.refresh_rounded),
                      label: const Text('다시 시도'),
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        return LayoutBuilder(
          builder: (context, constraints) {
            final isWide = constraints.maxWidth >= 920;
            return Scaffold(
              appBar: PreferredSize(
                preferredSize: const Size.fromHeight(68),
                child: _buildHeader(p, s, isWide),
              ),
              body: isWide
                  ? _buildDesktopLayout(p, s)
                  : _buildMobileTabBody(p, s),
              bottomNavigationBar: isWide
                  ? null
                  : Container(
                      decoration: BoxDecoration(
                        border: Border(top: BorderSide(color: p.border)),
                      ),
                      child: NavigationBar(
                        selectedIndex: _mobileTab,
                        onDestinationSelected: (i) =>
                            setState(() => _mobileTab = i),
                        destinations: [
                          const NavigationDestination(
                            icon: Icon(Icons.home_outlined),
                            selectedIcon: Icon(Icons.home_rounded),
                            label: '오늘',
                          ),
                          const NavigationDestination(
                            icon: Icon(Icons.auto_stories_outlined),
                            selectedIcon: Icon(Icons.auto_stories_rounded),
                            label: '서재',
                          ),
                          NavigationDestination(
                            icon: Badge(
                              isLabelVisible:
                                  controller.bookmarkedEntries.isNotEmpty,
                              backgroundColor: p.gold,
                              label: Text(
                                '${controller.bookmarkedEntries.length}',
                                style: const TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              child: const Icon(Icons.star_outline_rounded),
                            ),
                            selectedIcon: const Icon(Icons.star_rounded),
                            label: '북마크',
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

  Widget _buildHeader(AppPalette p, AppSettings s, bool isWide) {
    final totalMastered = widget.controller.settings.verseBestAccuracy.values
        .where((pct) => pct >= AppController.masteryThresholdPct)
        .length;
    return SafeArea(
      bottom: false,
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: isWide ? 1200 : 820),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 16, 10),
            child: Row(
              children: [
                const BrandMark(size: 38),
                const SizedBox(width: 12),
                Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '말씀암송',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.3,
                        color: p.ink,
                        height: 1.15,
                      ),
                    ),
                    Text(
                      '오프라인 성경 암송 스튜디오',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: p.inkMuted,
                        height: 1.25,
                      ),
                    ),
                  ],
                ),
                const Spacer(),
                if (totalMastered > 0)
                  Container(
                    margin: const EdgeInsets.only(right: 8),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                    decoration: BoxDecoration(
                      color: p.goldSoft,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: p.gold.withValues(alpha: 0.3)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.workspace_premium_rounded,
                            size: 14, color: p.gold),
                        const SizedBox(width: 4),
                        Text(
                          '달성 $totalMastered절',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                            color: p.gold,
                            fontFeatures: AppTheme.tabular,
                          ),
                        ),
                      ],
                    ),
                  ),
                IconButton(
                  tooltip: s.darkMode ? '라이트 모드' : '다크 모드',
                  style: IconButton.styleFrom(
                    backgroundColor: p.surface,
                    side: BorderSide(color: p.border),
                  ),
                  onPressed: widget.controller.toggleDarkMode,
                  icon: Icon(
                    s.darkMode
                        ? Icons.light_mode_rounded
                        : Icons.dark_mode_outlined,
                    size: 19,
                    color: p.ink,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDesktopLayout(AppPalette p, AppSettings s) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1200),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 430,
                child: ListView(
                  padding: const EdgeInsets.only(bottom: 24),
                  children: [
                    _buildHeroCard(p, s),
                    if (widget.controller.bookmarkedEntries.isNotEmpty) ...[
                      const SizedBox(height: 14),
                      _buildBookmarksBanner(p),
                    ],
                    const SizedBox(height: 14),
                    _buildSettingsPanel(p, s),
                  ],
                ),
              ),
              const SizedBox(width: 20),
              Expanded(
                child: _buildLibraryPanel(p, isWide: true),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMobileTabBody(AppPalette p, AppSettings s) {
    if (_mobileTab == 1) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
        child: _buildLibraryPanel(p, isWide: false),
      );
    }
    if (_mobileTab == 2) {
      return _buildBookmarksPage(p);
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
      children: [
        _buildHeroCard(p, s),
        const SizedBox(height: 14),
        _buildSettingsPanel(p, s),
        if (widget.controller.bookmarkedEntries.isNotEmpty) ...[
          const SizedBox(height: 14),
          _buildBookmarksBanner(p),
        ],
      ],
    );
  }

  Widget _buildHeroCard(AppPalette p, AppSettings s) {
    final book = widget.controller.currentBook;
    final verses = widget.controller.selectedVerses;
    final mastered = widget.controller.masteredCountFor(verses);
    final masteryRatio = verses.isEmpty ? 0.0 : mastered / verses.length;
    final totalSec = s.timedTotalSeconds;
    final recSec = KaraokeEngine.recommendedDurationSeconds(verses);

    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [p.heroStart, p.heroEnd],
        ),
        borderRadius: BorderRadius.circular(26),
        boxShadow: [
          BoxShadow(
            color: p.heroStart.withValues(alpha: 0.28),
            blurRadius: 28,
            offset: const Offset(0, 14),
            spreadRadius: -8,
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(26),
        child: Stack(
          children: [
            // Subtle warm gold corner glow
            Positioned(
              top: -40,
              right: -30,
              child: Container(
                width: 160,
                height: 160,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      p.gold.withValues(alpha: 0.22),
                      p.gold.withValues(alpha: 0.0),
                    ],
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(22),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 9,
                                vertical: 3.5,
                              ),
                              decoration: BoxDecoration(
                                color: p.heroInk.withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                _categoryLabel(book.category),
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: p.heroInk,
                                ),
                              ),
                            ),
                            const SizedBox(height: 12),
                            Text(
                              book.name,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 22,
                                fontWeight: FontWeight.w800,
                                letterSpacing: -0.45,
                                color: p.heroInk,
                                height: 1.25,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              '${s.startVerse}${book.itemUnit} ~ ${s.endVerse}${book.itemUnit} · 총 ${verses.length}${book.itemUnit}',
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                                color: p.heroInkMuted,
                                fontFeatures: AppTheme.tabular,
                              ),
                            ),
                            if (widget.controller.isCurrentBookKrv) ...[
                              const SizedBox(height: 10),
                              Wrap(
                                spacing: 6,
                                runSpacing: 6,
                                children: [
                                  _heroChapterBtn(
                                    p,
                                    label: '이전 장',
                                    icon: Icons.chevron_left_rounded,
                                    onTap: () =>
                                        widget.controller.stepKrvChapter(-1),
                                  ),
                                  _heroChapterBtn(
                                    p,
                                    label: '장 변경',
                                    icon: Icons.grid_view_rounded,
                                    onTap: () {
                                      final parsed =
                                          KrvBook.parseChapterKey(book.key);
                                      if (parsed == null) return;
                                      final kb = widget.controller
                                          .findKrvBook(parsed.$1);
                                      if (kb != null) {
                                        _showChapterPicker(kb, isWide: true);
                                      }
                                    },
                                  ),
                                  _heroChapterBtn(
                                    p,
                                    label: '다음 장',
                                    icon: Icons.chevron_right_rounded,
                                    trailing: true,
                                    onTap: () =>
                                        widget.controller.stepKrvChapter(1),
                                  ),
                                ],
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(width: 14),
                      ProgressRing(
                        progress: masteryRatio,
                        size: 74,
                        strokeWidth: 6.5,
                        color: p.gold,
                        trackColor: p.heroInk.withValues(alpha: 0.18),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '${(masteryRatio * 100).round()}%',
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w800,
                                color: p.heroInk,
                                fontFeatures: AppTheme.tabular,
                              ),
                            ),
                            Text(
                              '$mastered/${verses.length}',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w600,
                                color: p.heroInkMuted,
                                fontFeatures: AppTheme.tabular,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 18),
                  Row(
                    children: [
                      _heroMetaChip(
                        p,
                        Icons.grid_view_rounded,
                        s.blankLevel == 0
                            ? 'Lv.0 · 전체'
                            : 'Lv.${s.blankLevel} · ${s.blankLevel * 20}%',
                      ),
                      const SizedBox(width: 8),
                      _heroMetaChip(
                        p,
                        Icons.timer_outlined,
                        '목표 ${_formatClock(totalSec)}',
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: _heroMetaChip(
                          p,
                          Icons.auto_awesome_rounded,
                          '추천 ${_formatClock(recSec)}',
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 18),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        elevation: 0,
                        minimumSize: const Size(0, 48),
                        backgroundColor: const Color(0xFFFAF6EE),
                        foregroundColor: const Color(0xFF1A3D37),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                        textStyle: const TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 14.5,
                        ),
                      ),
                      icon: const Icon(Icons.play_arrow_rounded, size: 20),
                      label: const Text(
                        '빈칸 · 암송 연습',
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onPressed: verses.isEmpty
                          ? null
                          : () {
                              Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => MemorizeScreen(
                                    controller: widget.controller,
                                  ),
                                ),
                              );
                            },
                    ),
                  ),
                  const SizedBox(height: 9),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(0, 44),
                            side: BorderSide(
                              color: p.heroInk.withValues(alpha: 0.35),
                            ),
                            foregroundColor: p.heroInk,
                            backgroundColor: p.heroInk.withValues(alpha: 0.08),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                            textStyle: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 13.5,
                            ),
                          ),
                          icon: const Icon(Icons.timer_rounded, size: 17),
                          label: const Text(
                            '시간 완주',
                            maxLines: 1,
                            softWrap: false,
                          ),
                          onPressed: verses.isEmpty
                              ? null
                              : () {
                                  Navigator.of(context).push(
                                    MaterialPageRoute(
                                      builder: (_) => TimedScreen(
                                        controller: widget.controller,
                                      ),
                                    ),
                                  );
                                },
                        ),
                      ),
                      const SizedBox(width: 9),
                      Expanded(
                        child: OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(0, 44),
                            side: BorderSide(
                              color: p.gold.withValues(alpha: 0.55),
                            ),
                            foregroundColor: p.heroInk,
                            backgroundColor: p.gold.withValues(alpha: 0.16),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                            textStyle: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 13.5,
                            ),
                          ),
                          icon: Icon(
                            Icons.mic_rounded,
                            size: 17,
                            color: p.gold,
                          ),
                          label: const Text(
                            '소리내어 읽기',
                            maxLines: 1,
                            softWrap: false,
                            overflow: TextOverflow.ellipsis,
                          ),
                          onPressed: verses.isEmpty
                              ? null
                              : () {
                                  Navigator.of(context).push(
                                    MaterialPageRoute(
                                      builder: (_) => ReadAloudScreen(
                                        controller: widget.controller,
                                      ),
                                    ),
                                  );
                                },
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _heroMetaChip(AppPalette p, IconData icon, String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: p.heroInk.withValues(alpha: 0.11),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: p.gold),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: p.heroInk,
                fontFeatures: AppTheme.tabular,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSettingsPanel(AppPalette p, AppSettings s) {
    final controller = widget.controller;
    final book = controller.currentBook;
    final verses = controller.selectedVerses;
    final totalSec = s.timedTotalSeconds;
    final recSec = KaraokeEngine.recommendedDurationSeconds(verses);
    final totalSyl = verses.fold<int>(
      0,
      (sum, v) => sum + KaraokeEngine.countSyllables(v.text),
    );
    final sylPerSec =
        totalSec > 0 ? (totalSyl / totalSec).toStringAsFixed(1) : '0.0';

    return Container(
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: p.border),
        boxShadow: p.cardShadow,
      ),
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.tune_rounded, size: 18, color: p.accent),
              const SizedBox(width: 7),
              Text(
                '학습 설정',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  color: p.ink,
                ),
              ),
              const Spacer(),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8.5, vertical: 3),
                decoration: BoxDecoration(
                  color: p.recessed,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  '${verses.length}${book.itemUnit} · 초당 $sylPerSec음절',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: p.inkMuted,
                    fontFeatures: AppTheme.tabular,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),

          // Group 1: Shared Range & Blank Difficulty
          Row(
            children: [
              Text(
                '암송 범위',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w800,
                  color: p.ink,
                ),
              ),
              const Spacer(),
              Text(
                '${s.startVerse} — ${s.endVerse}${book.itemUnit}',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: p.inkMuted,
                  fontFeatures: AppTheme.tabular,
                ),
              ),
            ],
          ),
          const SizedBox(height: 7),
          Row(
            children: [
              Expanded(
                child: _buildRangePill(
                  p,
                  label: '시작',
                  value: s.startVerse,
                  unit: book.itemUnit,
                  min: book.startVerse,
                  max: book.endVerse,
                  onChanged: (v) {
                    final ev = s.endVerse < v ? v : s.endVerse;
                    controller
                        .updateSettings(s.copyWith(startVerse: v, endVerse: ev));
                  },
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: Text(
                  '—',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: p.inkFaint,
                  ),
                ),
              ),
              Expanded(
                child: _buildRangePill(
                  p,
                  label: '끝',
                  value: s.endVerse,
                  unit: book.itemUnit,
                  min: s.startVerse,
                  max: book.endVerse,
                  onChanged: (v) {
                    controller.updateSettings(s.copyWith(endVerse: v));
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),

          Row(
            children: [
              Text(
                '빈칸 난이도',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w800,
                  color: p.ink,
                ),
              ),
              const Spacer(),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8.5, vertical: 2.5),
                decoration: BoxDecoration(
                  color: p.accentSoft,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  s.blankLevel == 0
                      ? 'Lv.0 · 전체 보기'
                      : 'Lv.${s.blankLevel} · ${s.blankLevel * 20}%',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: p.accent,
                    fontFeatures: AppTheme.tabular,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 7),
          LevelTrack(
            level: s.blankLevel,
            showPercent: true,
            onChanged: (lv) =>
                controller.updateSettings(s.copyWith(blankLevel: lv)),
          ),
          const SizedBox(height: 16),

          // Group 2: Visually separated Timed Mode sub-card
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: p.recessed.withValues(alpha: 0.55),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: p.border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.timer_outlined,
                      size: 15,
                      color: p.gold,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      '시간 완주 설정',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                        color: p.ink,
                      ),
                    ),
                    const Spacer(),
                    InkWell(
                      borderRadius: BorderRadius.circular(999),
                      onTap: verses.isEmpty
                          ? null
                          : () => _setTimedSeconds(recSec),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 3.5,
                        ),
                        decoration: BoxDecoration(
                          color: p.goldSoft,
                          borderRadius: BorderRadius.circular(999),
                          border:
                              Border.all(color: p.gold.withValues(alpha: 0.35)),
                        ),
                        child: Text(
                          '추천 ${_formatClock(recSec)} 적용',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                            color: p.gold,
                            fontFeatures: AppTheme.tabular,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(5),
                  decoration: BoxDecoration(
                    color: p.surface,
                    borderRadius: BorderRadius.circular(13),
                    border: Border.all(color: p.border),
                  ),
                  child: Row(
                    children: [
                      _stepButton(
                        p,
                        '-30초',
                        totalSec <= 30
                            ? null
                            : () => _setTimedSeconds(totalSec - 30),
                      ),
                      Expanded(
                        child: Center(
                          child: Text(
                            _formatClock(totalSec),
                            style: TextStyle(
                              fontSize: 19,
                              fontWeight: FontWeight.w800,
                              color: p.ink,
                              letterSpacing: 0.4,
                              fontFeatures: AppTheme.tabular,
                            ),
                          ),
                        ),
                      ),
                      _stepButton(
                        p,
                        '+30초',
                        totalSec >= 3570
                            ? null
                            : () => _setTimedSeconds(totalSec + 30),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    for (final sec in [300, 360, 420, 480]) ...[
                      Expanded(
                        child: GestureDetector(
                          onTap: () => _setTimedSeconds(sec),
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 160),
                            padding: const EdgeInsets.symmetric(vertical: 6.5),
                            decoration: BoxDecoration(
                              color:
                                  totalSec == sec ? p.accentSoft : p.surface,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                color: totalSec == sec
                                    ? p.accent.withValues(alpha: 0.45)
                                    : p.border,
                              ),
                            ),
                            alignment: Alignment.center,
                            child: Text(
                              '${sec ~/ 60}분',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: totalSec == sec
                                    ? FontWeight.w800
                                    : FontWeight.w600,
                                color: totalSec == sec ? p.accent : p.inkMuted,
                                fontFeatures: AppTheme.tabular,
                              ),
                            ),
                          ),
                        ),
                      ),
                      if (sec != 480) const SizedBox(width: 6),
                    ],
                  ],
                ),
                const SizedBox(height: 10),
                PillSegment<TimedDisplayMode>(
                  height: 38,
                  value: s.timedDisplayMode,
                  options: const [
                    PillSegmentOption(
                      value: TimedDisplayMode.full,
                      label: '가사 전체 보기',
                    ),
                    PillSegmentOption(
                      value: TimedDisplayMode.blanks,
                      label: '빈칸 난이도 적용',
                    ),
                  ],
                  onChanged: (val) => controller
                      .updateSettings(s.copyWith(timedDisplayMode: val)),
                ),
                const SizedBox(height: 7),
                PillSegment<TimedViewMode>(
                  height: 38,
                  value: s.timedViewMode,
                  options: const [
                    PillSegmentOption(
                      value: TimedViewMode.single,
                      label: '한 절씩 보기',
                    ),
                    PillSegmentOption(
                      value: TimedViewMode.cumulative,
                      label: '전체 누적 보기',
                    ),
                  ],
                  onChanged: (val) =>
                      controller.updateSettings(s.copyWith(timedViewMode: val)),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _stepButton(AppPalette p, String label, VoidCallback? onTap) {
    return Material(
      color: onTap == null ? Colors.transparent : p.surfaceRaised,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: onTap == null ? Colors.transparent : p.border,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w800,
              color: onTap == null ? p.inkFaint : p.ink,
              fontFeatures: AppTheme.tabular,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildRangePill(
    AppPalette p, {
    required String label,
    required int value,
    required String unit,
    required int min,
    required int max,
    required ValueChanged<int> onChanged,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
      decoration: BoxDecoration(
        color: p.recessed,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: p.border),
      ),
      child: Row(
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: p.inkMuted,
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: DropdownButtonHideUnderline(
              child: DropdownButton<int>(
                value: value.clamp(min, max),
                isExpanded: true,
                icon: Icon(Icons.unfold_more_rounded, size: 17, color: p.inkMuted),
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w800,
                  color: p.ink,
                  fontFeatures: AppTheme.tabular,
                ),
                dropdownColor: p.surfaceRaised,
                items: [
                  for (int v = min; v <= max; v++)
                    DropdownMenuItem(
                      value: v,
                      child: Text('$v$unit'),
                    ),
                ],
                onChanged: (v) {
                  if (v != null) onChanged(v);
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBookmarksBanner(AppPalette p) {
    final items = widget.controller.bookmarkedEntries;
    return Container(
      decoration: BoxDecoration(
        color: p.goldSoft.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: p.gold.withValues(alpha: 0.32)),
      ),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.star_rounded, size: 20, color: p.gold),
              const SizedBox(width: 7),
              Text(
                '북마크 모음 암송',
                style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w800,
                  color: p.ink,
                ),
              ),
              const Spacer(),
              Text(
                '${items.length}구절',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  color: p.gold,
                  fontFeatures: AppTheme.tabular,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: p.gold,
                    foregroundColor: Colors.white,
                    minimumSize: const Size(0, 42),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => MemorizeScreen(
                          controller: widget.controller,
                          overrideVerses: items,
                          titleOverride: '북마크 집중 암송',
                        ),
                      ),
                    );
                  },
                  child: const Text(
                    '빈칸 암송',
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 42),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    backgroundColor: p.surface.withValues(alpha: 0.7),
                    side: BorderSide(color: p.gold.withValues(alpha: 0.45)),
                  ),
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => TimedScreen(
                          controller: widget.controller,
                          overrideVerses: items,
                          titleOverride: '북마크 완주 암송',
                        ),
                      ),
                    );
                  },
                  child: const Text(
                    '시간 완주',
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 42),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    backgroundColor: p.surface.withValues(alpha: 0.7),
                    side: BorderSide(color: p.gold.withValues(alpha: 0.45)),
                  ),
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => ReadAloudScreen(
                          controller: widget.controller,
                          overrideVerses: items,
                          titleOverride: '북마크 읽기',
                        ),
                      ),
                    );
                  },
                  child: const Text(
                    '읽기',
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildBookmarksPage(AppPalette p) {
    final items = widget.controller.bookmarkedEntries;
    if (items.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  color: p.goldSoft,
                  shape: BoxShape.circle,
                ),
                child: Icon(Icons.star_outline_rounded, size: 32, color: p.gold),
              ),
              const SizedBox(height: 16),
              Text(
                '아직 저장된 북마크가 없습니다',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color: p.ink,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '암송 중 헷갈리는 구절의 별표를 눌러\n모아두고 집중 연습할 수 있습니다.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13.5,
                  color: p.inkMuted,
                  height: 1.5,
                ),
              ),
            ],
          ),
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
      children: [
        _buildBookmarksBanner(p),
        const SizedBox(height: 12),
        for (final v in items)
          Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: p.surface,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: p.border),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        v.label,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w800,
                          color: p.accent,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        v.text,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          color: p.ink,
                          height: 1.5,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: '북마크 해제',
                  onPressed: () =>
                      widget.controller.toggleBookmark(v.bookKey, v.verseNum),
                  icon: Icon(Icons.star_rounded, color: p.gold, size: 22),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _heroChapterBtn(
    AppPalette p, {
    required String label,
    required IconData icon,
    required VoidCallback onTap,
    bool trailing = false,
  }) {
    return Material(
      color: p.heroInk.withValues(alpha: 0.14),
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!trailing) ...[
                Icon(icon, size: 14, color: p.heroInk),
                const SizedBox(width: 3),
              ],
              Text(
                label,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: p.heroInk,
                ),
              ),
              if (trailing) ...[
                const SizedBox(width: 3),
                Icon(icon, size: 14, color: p.heroInk),
              ],
            ],
          ),
        ),
      ),
    );
  }

  List<KrvBook> _filteredKrvBooks(List<KrvBook> all) {
    final q = _searchQuery.trim().toLowerCase();
    return all.where((kb) {
      if (_testamentFilter != 'all' && kb.testament != _testamentFilter) {
        return false;
      }
      if (q.isNotEmpty) {
        return kb.name.toLowerCase().contains(q) ||
            kb.abbr.toLowerCase().contains(q) ||
            kb.id.toLowerCase().contains(q);
      }
      return true;
    }).toList();
  }

  Future<void> _showChapterPicker(KrvBook kb, {required bool isWide}) async {
    final activeParsed = KrvBook.parseChapterKey(widget.controller.settings.bookKey);
    final activeCh =
        activeParsed != null && activeParsed.$1 == kb.id ? activeParsed.$2 : -1;

    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) {
        final p = ctx.palette;
        return DraggableScrollableSheet(
          initialChildSize: 0.62,
          minChildSize: 0.38,
          maxChildSize: 0.9,
          expand: false,
          builder: (_, scrollCtrl) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(22, 0, 22, 12),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: kb.isOldTestament ? p.goldSoft : p.accentSoft,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          kb.abbr,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w800,
                            color: kb.isOldTestament ? p.gold : p.accent,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          '${kb.name} (${kb.chapterCount}${kb.chapterUnit})',
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w800,
                            color: p.ink,
                          ),
                        ),
                      ),
                      Text(
                        '총 ${kb.totalVerses}절',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: p.inkMuted,
                          fontFeatures: AppTheme.tabular,
                        ),
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, color: p.border),
                Expanded(
                  child: GridView.builder(
                    controller: scrollCtrl,
                    padding: const EdgeInsets.all(18),
                    gridDelegate:
                        const SliverGridDelegateWithMaxCrossAxisExtent(
                      maxCrossAxisExtent: 68,
                      mainAxisSpacing: 8,
                      crossAxisSpacing: 8,
                      childAspectRatio: 1.15,
                    ),
                    itemCount: kb.chapterCount,
                    itemBuilder: (_, idx) {
                      final ch = idx + 1;
                      final isCur = ch == activeCh;
                      final chMastered = widget.controller
                          .masteredCountForKrvChapter(kb.id, ch);
                      return Material(
                        color: isCur
                            ? p.accent
                            : (chMastered > 0 ? p.successSoft : p.recessed),
                        borderRadius: BorderRadius.circular(12),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: () async {
                            await widget.controller.selectKrvChapter(kb.id, ch);
                            if (ctx.mounted) Navigator.of(ctx).pop();
                            if (mounted && !isWide) {
                              setState(() => _mobileTab = 0);
                            }
                          },
                          child: Container(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: isCur
                                    ? p.accent
                                    : (chMastered > 0
                                        ? p.success.withValues(alpha: 0.35)
                                        : p.border),
                              ),
                            ),
                            alignment: Alignment.center,
                            child: Text(
                              '$ch',
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w800,
                                color: isCur
                                    ? Theme.of(context).colorScheme.onPrimary
                                    : (chMastered > 0 ? p.success : p.ink),
                                fontFeatures: AppTheme.tabular,
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Widget _buildLibraryPanel(AppPalette p, {required bool isWide}) {
    final controller = widget.controller;
    final hasKrv = controller.krvBooks.isNotEmpty;
    final showKrv = hasKrv && _selectedCategory == 'bible-66';
    final filtered = _filteredBooks(controller.books);
    final filteredKrv = showKrv ? _filteredKrvBooks(controller.krvBooks) : const <KrvBook>[];
    final countLabel = showKrv ? '${filteredKrv.length}권' : '${filtered.length}권';
    final visibleCategories = hasKrv
        ? _categories
        : _categories.where((c) => c.$1 != 'bible-66').toList();
    final activeKrvBookId =
        KrvBook.parseChapterKey(controller.settings.bookKey)?.$1;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Header + count + search
        Row(
          children: [
            Text(
              '말씀 서재',
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.25,
                color: p.ink,
              ),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
              decoration: BoxDecoration(
                color: p.recessed,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                countLabel,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w800,
                  color: p.inkMuted,
                  fontFeatures: AppTheme.tabular,
                ),
              ),
            ),
            if (isWide) ...[
              const Spacer(),
              SizedBox(
                width: 220,
                height: 38,
                child: TextField(
                  onChanged: (v) => setState(() => _searchQuery = v),
                  style: const TextStyle(fontSize: 13),
                  decoration: InputDecoration(
                    hintText: showKrv ? '책 이름·약어 (예: 시, 롬)…' : '본문 검색…',
                    hintStyle: TextStyle(fontSize: 13, color: p.inkFaint),
                    prefixIcon:
                        Icon(Icons.search_rounded, size: 17, color: p.inkMuted),
                    contentPadding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 0),
                  ),
                ),
              ),
            ],
          ],
        ),
        if (!isWide) ...[
          const SizedBox(height: 10),
          SizedBox(
            height: 40,
            child: TextField(
              onChanged: (v) => setState(() => _searchQuery = v),
              style: const TextStyle(fontSize: 13.5),
              decoration: InputDecoration(
                hintText: showKrv ? '성경 책 이름 또는 약어 검색 (예: 시, 롬)…' : '본문 이름으로 검색…',
                hintStyle: TextStyle(fontSize: 13.5, color: p.inkFaint),
                prefixIcon:
                    Icon(Icons.search_rounded, size: 18, color: p.inkMuted),
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 0),
              ),
            ),
          ),
        ],
        const SizedBox(height: 12),

        // Category pills
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (final cat in visibleCategories) ...[
                GestureDetector(
                  onTap: () {
                    setState(() => _selectedCategory = cat.$1);
                  },
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 7.5),
                    decoration: BoxDecoration(
                      color:
                          _selectedCategory == cat.$1 ? p.accent : p.surface,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color:
                            _selectedCategory == cat.$1 ? p.accent : p.border,
                      ),
                    ),
                    child: Text(
                      cat.$2,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: _selectedCategory == cat.$1
                            ? FontWeight.w800
                            : FontWeight.w600,
                        color: _selectedCategory == cat.$1
                            ? Theme.of(context).colorScheme.onPrimary
                            : p.inkMuted,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 7),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),

        if (showKrv) ...[
          PillSegment<String>(
            height: 36,
            value: _testamentFilter,
            onChanged: (val) => setState(() => _testamentFilter = val),
            options: const [
              PillSegmentOption(value: 'all', label: '전체 66권'),
              PillSegmentOption(value: 'ot', label: '구약 39권'),
              PillSegmentOption(value: 'nt', label: '신약 27권'),
            ],
          ),
          const SizedBox(height: 12),
          Expanded(
            child: filteredKrv.isEmpty
                ? Center(
                    child: Text(
                      '검색 결과가 없습니다.',
                      style: TextStyle(color: p.inkMuted, fontSize: 14),
                    ),
                  )
                : Column(
                    children: [
                      Expanded(
                        child: GridView.builder(
                          padding: const EdgeInsets.only(bottom: 10),
                          gridDelegate:
                              SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: isWide ? 3 : 2,
                            mainAxisSpacing: 8,
                            crossAxisSpacing: 8,
                            mainAxisExtent: 74,
                          ),
                          itemCount: filteredKrv.length,
                          itemBuilder: (context, i) {
                            final kb = filteredKrv[i];
                            final selected = kb.id == activeKrvBookId;
                            final mastered =
                                controller.masteredCountForKrvBook(kb.id);
                            final accentColor =
                                kb.isOldTestament ? p.gold : p.accent;
                            final softColor =
                                kb.isOldTestament ? p.goldSoft : p.accentSoft;
                            return Material(
                              color: selected ? p.surfaceRaised : p.surface,
                              borderRadius: BorderRadius.circular(15),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(15),
                                onTap: () =>
                                    _showChapterPicker(kb, isWide: isWide),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 11,
                                    vertical: 10,
                                  ),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(15),
                                    border: Border.all(
                                      color: selected ? p.accent : p.border,
                                      width: selected ? 1.6 : 1,
                                    ),
                                  ),
                                  child: Row(
                                    children: [
                                      Container(
                                        width: 38,
                                        height: 38,
                                        decoration: BoxDecoration(
                                          color: softColor,
                                          borderRadius:
                                              BorderRadius.circular(11),
                                        ),
                                        alignment: Alignment.center,
                                        child: Text(
                                          kb.abbr,
                                          style: TextStyle(
                                            fontSize: kb.abbr.length > 1
                                                ? 11.5
                                                : 14,
                                            fontWeight: FontWeight.w800,
                                            color: accentColor,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 9),
                                      Expanded(
                                        child: Column(
                                          mainAxisAlignment:
                                              MainAxisAlignment.center,
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              kb.name,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 13.5,
                                                fontWeight: FontWeight.w800,
                                                color: p.ink,
                                              ),
                                            ),
                                            const SizedBox(height: 2),
                                            Text(
                                              mastered > 0
                                                  ? '${kb.chapterCount}${kb.chapterUnit} · 달성 $mastered절'
                                                  : '${kb.chapterCount}${kb.chapterUnit} · ${kb.totalVerses}절',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 11,
                                                fontWeight: FontWeight.w600,
                                                color: mastered > 0
                                                    ? p.success
                                                    : p.inkMuted,
                                                fontFeatures: AppTheme.tabular,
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
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10, top: 4),
                        child: Text(
                          controller.krvAttribution,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 10.5,
                            color: p.inkFaint,
                          ),
                        ),
                      ),
                    ],
                  ),
          ),
        ] else ...[
          if (hasKrv && _selectedCategory == 'all' && _searchQuery.trim().isEmpty)
            Container(
              margin: const EdgeInsets.only(bottom: 10),
              child: Material(
                color: p.goldSoft,
                borderRadius: BorderRadius.circular(16),
                child: InkWell(
                  borderRadius: BorderRadius.circular(16),
                  onTap: () => setState(() => _selectedCategory = 'bible-66'),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 15,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: p.gold.withValues(alpha: 0.35),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.menu_book_rounded, size: 20, color: p.gold),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '성경 66권 전체 보기 (개역한글 1961)',
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w800,
                                  color: p.ink,
                                ),
                              ),
                              Text(
                                '구약 39권 · 신약 27권 · 1,189장 · 31,102절',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: p.inkMuted,
                                  fontFeatures: AppTheme.tabular,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Icon(Icons.arrow_forward_ios_rounded,
                            size: 14, color: p.gold),
                      ],
                    ),
                  ),
                ),
              ),
            ),

          // Book cards grid/list
          Expanded(
            child: filtered.isEmpty
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '검색 결과가 없습니다.',
                          style: TextStyle(color: p.inkMuted, fontSize: 14),
                        ),
                        if (hasKrv && _searchQuery.trim().isNotEmpty) ...[
                          const SizedBox(height: 8),
                          TextButton.icon(
                            onPressed: () =>
                                setState(() => _selectedCategory = 'bible-66'),
                            icon: const Icon(Icons.menu_book_rounded, size: 17),
                            label: const Text('성경 66권에서 찾기'),
                          ),
                        ],
                      ],
                    ),
                  )
                : GridView.builder(
                    padding: const EdgeInsets.only(bottom: 24),
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: isWide ? 2 : 1,
                      mainAxisSpacing: 10,
                      crossAxisSpacing: 10,
                      mainAxisExtent: isWide ? 116 : 96,
                    ),
                    itemCount: filtered.length,
                    itemBuilder: (context, i) {
                      final b = filtered[i];
                      final selected = b.key == controller.currentBook.key;
                      final mastered = _bookMasteredCount(b);
                      final ratio =
                          b.verses.isEmpty ? 0.0 : mastered / b.verses.length;
                      return _BookCard(
                        palette: p,
                        book: b,
                        categoryLabel: _categoryLabel(b.category),
                        selected: selected,
                        masteredCount: mastered,
                        ratio: ratio,
                        onTap: () {
                          controller.selectBook(b.key);
                          if (!isWide) {
                            setState(() => _mobileTab = 0);
                          }
                        },
                      );
                    },
                  ),
          ),
        ],
      ],
    );
  }
}

class _BookCard extends StatelessWidget {
  final AppPalette palette;
  final BibleBook book;
  final String categoryLabel;
  final bool selected;
  final int masteredCount;
  final double ratio;
  final VoidCallback onTap;

  const _BookCard({
    required this.palette,
    required this.book,
    required this.categoryLabel,
    required this.selected,
    required this.masteredCount,
    required this.ratio,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final p = palette;
    return Material(
      color: selected ? p.surfaceRaised : p.surface,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(15),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: selected ? p.accent : p.border,
              width: selected ? 1.8 : 1,
            ),
            boxShadow: selected ? p.cardShadow : null,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
                    decoration: BoxDecoration(
                      color: selected ? p.accentSoft : p.recessed,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      categoryLabel,
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        color: selected ? p.accent : p.inkMuted,
                      ),
                    ),
                  ),
                  const Spacer(),
                  Text(
                    '${book.verses.length}${book.itemUnit}',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: selected ? p.accent : p.inkMuted,
                      fontFeatures: AppTheme.tabular,
                    ),
                  ),
                  if (selected) ...[
                    const SizedBox(width: 5),
                    Icon(Icons.check_circle_rounded, size: 17, color: p.accent),
                  ],
                ],
              ),
              Text(
                book.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.2,
                  color: p.ink,
                ),
              ),
              Row(
                children: [
                  Expanded(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(999),
                      child: LinearProgressIndicator(
                        value: ratio,
                        minHeight: 4.5,
                        backgroundColor: p.recessed,
                        valueColor: AlwaysStoppedAnimation<Color>(
                          ratio >= 0.8
                              ? p.success
                              : (selected ? p.accent : p.gold),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    masteredCount > 0
                        ? '$masteredCount/${book.verses.length}'
                        : '미학습',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: masteredCount > 0 ? p.ink : p.inkFaint,
                      fontFeatures: AppTheme.tabular,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
