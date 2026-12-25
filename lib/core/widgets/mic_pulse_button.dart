import 'package:material_ui/material_ui.dart';
import '../theme/app_theme.dart';

/// Expressive voice action button with soft pulsing ripple while listening.
class MicPulseButton extends StatefulWidget {
  final bool listening;
  final bool processing;
  final String label;
  final VoidCallback? onPressed;

  const MicPulseButton({
    super.key,
    required this.listening,
    required this.processing,
    required this.label,
    required this.onPressed,
  });

  @override
  State<MicPulseButton> createState() => _MicPulseButtonState();
}

class _MicPulseButtonState extends State<MicPulseButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse;

  @override
  void initState() {
    super.initState();
    _pulse = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    );
    if (widget.listening) _pulse.repeat(reverse: true);
  }

  @override
  void didUpdateWidget(covariant MicPulseButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.listening && !_pulse.isAnimating) {
      _pulse.repeat(reverse: true);
    } else if (!widget.listening && _pulse.isAnimating) {
      _pulse.stop();
      _pulse.value = 0;
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final bg = widget.listening ? p.danger : p.accent;
    final fg = widget.listening
        ? Colors.white
        : Theme.of(context).colorScheme.onPrimary;

    return AnimatedBuilder(
      animation: _pulse,
      builder: (context, child) {
        final ringSpread = widget.listening ? 6.0 + (_pulse.value * 8.0) : 0.0;
        final ringAlpha = widget.listening ? 0.28 - (_pulse.value * 0.14) : 0.0;
        return Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            boxShadow: [
              if (widget.listening)
                BoxShadow(
                  color: p.danger.withValues(alpha: ringAlpha.clamp(0.0, 1.0)),
                  blurRadius: 0,
                  spreadRadius: ringSpread,
                ),
              BoxShadow(
                color: bg.withValues(alpha: widget.processing ? 0.12 : 0.28),
                blurRadius: 16,
                offset: const Offset(0, 6),
                spreadRadius: -4,
              ),
            ],
          ),
          child: child,
        );
      },
      child: Material(
        color: widget.processing ? p.recessed : bg,
        borderRadius: BorderRadius.circular(18),
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: widget.processing ? null : widget.onPressed,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (widget.processing)
                  SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.2,
                      color: p.accent,
                    ),
                  )
                else
                  Icon(
                    widget.listening ? Icons.stop_rounded : Icons.mic_rounded,
                    size: 20,
                    color: fg,
                  ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    widget.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.15,
                      color: widget.processing ? p.inkMuted : fg,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
