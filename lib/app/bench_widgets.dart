import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'bench_theme.dart';
import 'glyph_atlas.dart';

/// Rebuilds from [builder] whenever [listenable] notifies, but only while
/// on screen: a tab that is not shown ([TickerMode] off) is not subscribed
/// and does no work. It rebuilds once when shown again, so it catches up.
class LiveBuilder extends StatefulWidget {
  const LiveBuilder({
    super.key,
    required this.listenable,
    required this.builder,
  });

  final Listenable listenable;
  final WidgetBuilder builder;

  @override
  State<LiveBuilder> createState() => _LiveBuilderState();
}

class _LiveBuilderState extends State<LiveBuilder> {
  bool _listening = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // A build follows, which shows anything missed while hidden.
    final visible = TickerMode.valuesOf(context).enabled;
    if (visible == _listening) return;
    _listening = visible;
    if (visible) {
      widget.listenable.addListener(_changed);
    } else {
      widget.listenable.removeListener(_changed);
    }
  }

  @override
  void didUpdateWidget(LiveBuilder old) {
    super.didUpdateWidget(old);
    if (_listening && old.listenable != widget.listenable) {
      old.listenable.removeListener(_changed);
      widget.listenable.addListener(_changed);
    }
  }

  @override
  void dispose() {
    if (_listening) widget.listenable.removeListener(_changed);
    super.dispose();
  }

  void _changed() => setState(() {});

  @override
  Widget build(BuildContext context) => widget.builder(context);
}

/// Section title with an optional note or control on the right.
class SectionHeader extends StatelessWidget {
  const SectionHeader(this.title, {super.key, this.trailing});

  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        children: [
          Text(title, style: Bench.heading(14, weight: 600)),
          const SizedBox(width: 12),
          Expanded(
            child: Align(alignment: Alignment.centerRight, child: trailing),
          ),
        ],
      ),
    );
  }
}

/// One labelled reading: name left, value right, hairline below.
class ReadingRow extends StatelessWidget {
  const ReadingRow(
    this.label,
    this.value, {
    super.key,
    this.unit,
    this.color = Bench.text,
  });

  final String label;
  final String value;
  final String? unit;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 36,
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: Bench.rule)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: Bench.label(13),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Text(value, style: Bench.label(13.5, color: color, weight: 600)),
          if (unit != null) ...[
            const SizedBox(width: 5),
            SizedBox(
              width: 30,
              child: Text(unit!, style: Bench.label(12, color: Bench.faint)),
            ),
          ],
        ],
      ),
    );
  }
}

/// A pill of choices; the chosen one is filled with its colour.
class Segmented<T> extends StatelessWidget {
  const Segmented({
    super.key,
    required this.values,
    required this.selected,
    required this.label,
    required this.onSelect,
    this.enabled = true,
    this.colorOf,
  });

  final List<T> values;
  final T selected;
  final String Function(T value) label;
  final ValueChanged<T> onSelect;
  final bool enabled;
  final Color Function(T value)? colorOf;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: Bench.raised,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          for (final value in values) Expanded(child: _segment(value)),
        ],
      ),
    );
  }

  Widget _segment(T value) {
    final on = value == selected;
    final accent = colorOf?.call(value) ?? Bench.rule;
    return Semantics(
      button: true,
      selected: on,
      label: label(value),
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: enabled && !on
            ? () {
                HapticFeedback.selectionClick();
                onSelect(value);
              }
            : null,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Bench.ease,
          height: 28,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: on ? accent.withValues(alpha: enabled ? 1 : .35) : null,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            label(value),
            style: Bench.label(
              12.5,
              weight: 600,
              color: on
                  ? Bench.text
                  : enabled
                  ? Bench.faint
                  : Bench.faint.withValues(alpha: .5),
            ),
          ),
        ),
      ),
    );
  }
}

/// Full-width action, outlined; [primary] fills it.
class BenchButton extends StatefulWidget {
  const BenchButton({
    super.key,
    required this.label,
    required this.onTap,
    this.primary = false,
    this.color = Bench.text,
  });

  final String label;
  final VoidCallback? onTap;
  final bool primary;
  final Color color;

  @override
  State<BenchButton> createState() => _BenchButtonState();
}

class _BenchButtonState extends State<BenchButton> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    final c = enabled ? widget.color : Bench.faint;
    return Semantics(
      button: true,
      enabled: enabled,
      label: widget.label,
      excludeSemantics: true,
      child: GestureDetector(
        onTapDown: enabled ? (_) => setState(() => _down = true) : null,
        onTapCancel: () => setState(() => _down = false),
        onTapUp: (_) => setState(() => _down = false),
        onTap: enabled
            ? () {
                HapticFeedback.mediumImpact();
                widget.onTap!();
              }
            : null,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          height: 48,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: widget.primary
                ? c.withValues(alpha: _down ? .75 : 1)
                : c.withValues(alpha: _down ? .12 : 0),
            border: Border.all(color: c),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Text(
            widget.label,
            style: Bench.label(
              15,
              color: widget.primary ? Bench.bg : c,
              weight: 600,
            ),
          ),
        ),
      ),
    );
  }
}

/// Axis ticks at round numbers covering [min]..[max].
List<double> niceTicks(double min, double max, {int count = 4}) {
  if (!(max > min)) return [min];
  final raw = (max - min) / count;
  final magnitude = math.pow(10, (math.log(raw) / math.ln10).floor());
  final step = [1, 2, 2.5, 5, 10]
      .map((m) => m * magnitude)
      .firstWhere((s) => s >= raw, orElse: () => 10 * magnitude);
  final first = (min / step).ceil() * step;
  return [for (var v = first; v <= max + step * 1e-9; v += step) v.toDouble()];
}

/// Paints the instrument grid: [columns] × [rows] divisions in [rect].
void paintGrid(Canvas canvas, Rect rect, {int columns = 10, int rows = 4}) {
  final paint = Paint()
    ..color = Bench.grid
    ..strokeWidth = 1;
  for (var i = 0; i <= columns; i++) {
    final x = (rect.left + rect.width * i / columns).roundToDouble() + .5;
    canvas.drawLine(Offset(x, rect.top), Offset(x, rect.bottom), paint);
  }
  for (var i = 0; i <= rows; i++) {
    final y = (rect.top + rect.height * i / rows).roundToDouble() + .5;
    canvas.drawLine(Offset(rect.left, y), Offset(rect.right, y), paint);
  }
}

/// Draws [text] at [at], anchored by [align] (-1..1 on each axis). Laid
/// out once per text and style, through [TextCache].
void paintText(
  Canvas canvas,
  String text,
  Offset at,
  TextStyle style, {
  Alignment align = Alignment.topLeft,
}) {
  final tp = TextCache.of(text, style);
  tp.paint(
    canvas,
    at - Offset((align.x + 1) / 2 * tp.width, (align.y + 1) / 2 * tp.height),
  );
}
