import 'package:material_ui/material_ui.dart';
import '../theme/app_theme.dart';

class PillSegmentOption<T> {
  final T value;
  final String label;
  final IconData? icon;

  const PillSegmentOption({
    required this.value,
    required this.label,
    this.icon,
  });
}

/// Refined sliding pill segmented control with zero wrapping or clipping.
class PillSegment<T> extends StatelessWidget {
  final List<PillSegmentOption<T>> options;
  final T value;
  final ValueChanged<T> onChanged;
  final double height;

  const PillSegment({
    super.key,
    required this.options,
    required this.value,
    required this.onChanged,
    this.height = 42,
  });

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final selectedIdx = options.indexWhere((o) => o.value == value).clamp(
          0,
          options.length - 1,
        );

    return Container(
      height: height,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: p.recessed,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: p.border, width: 1),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final itemWidth = constraints.maxWidth / options.length;
          return Stack(
            children: [
              AnimatedPositioned(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                left: selectedIdx * itemWidth,
                top: 0,
                bottom: 0,
                width: itemWidth,
                child: Container(
                  decoration: BoxDecoration(
                    color: p.surfaceRaised,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: p.border.withValues(alpha: 0.8)),
                    boxShadow: [
                      BoxShadow(
                        color: p.shadow,
                        blurRadius: 8,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                ),
              ),
              Row(
                children: [
                  for (final opt in options)
                    Expanded(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => onChanged(opt.value),
                        child: Center(
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (opt.icon != null) ...[
                                Icon(
                                  opt.icon,
                                  size: 14,
                                  color: opt.value == value ? p.accent : p.inkMuted,
                                ),
                                const SizedBox(width: 5),
                              ],
                              Flexible(
                                child: Text(
                                  opt.label,
                                  maxLines: 1,
                                  softWrap: false,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: opt.value == value
                                        ? FontWeight.w800
                                        : FontWeight.w600,
                                    color: opt.value == value ? p.ink : p.inkMuted,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}
