import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../../app/zen.dart';
import '../data/sahi_engine.dart';
import '../data/sahi_race.dart';

/// Dart and Rust read the same feed, one after the other; the faster one
/// is the one with less worker time per tick.
class RaceScreen extends StatefulWidget {
  const RaceScreen({super.key, required this.race, required this.onRace});

  final SahiRace race;

  /// Starts a race of the given seconds per engine.
  final Future<void> Function(int seconds) onRace;

  @override
  State<RaceScreen> createState() => _RaceScreenState();
}

class _RaceScreenState extends State<RaceScreen>
    with SingleTickerProviderStateMixin {
  // Progress moves continuously; the race only notifies on phase changes.
  late final Ticker _ticker = createTicker((_) => setState(() {}));
  int _seconds = 10;

  SahiRace get _race => widget.race;

  @override
  void initState() {
    super.initState();
    _race.addListener(_onRace);
    _onRace();
  }

  @override
  void didUpdateWidget(RaceScreen old) {
    super.didUpdateWidget(old);
    if (old.race != widget.race) {
      old.race.removeListener(_onRace);
      widget.race.addListener(_onRace);
    }
  }

  @override
  void dispose() {
    _race.removeListener(_onRace);
    _ticker.dispose();
    super.dispose();
  }

  void _onRace() {
    if (_race.running && !_ticker.isActive) {
      _ticker.start();
    } else if (!_race.running && _ticker.isActive) {
      _ticker.stop();
    }
    if (_race.phase == SahiRacePhase.done) HapticFeedback.mediumImpact();
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final race = _race;
    final verdict = race.phase == SahiRacePhase.done ? race.verdict : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SwapTitle(
          key: const ValueKey('race-title'),
          id: switch (race.phase) {
            SahiRacePhase.done when verdict != null => 'done',
            SahiRacePhase.failed => 'failed',
            _ => 'ask',
          },
          child: _title(race, verdict),
        ),
        for (final engine in SahiEngineKind.values) ...[
          // Gaps give way on short screens.
          const Flexible(child: SizedBox(height: 44)),
          _Runner(
            engine: engine,
            value: _valueFor(engine),
            fill: _fillFor(engine, verdict),
            settled: verdict != null,
          ),
        ],
        const Spacer(),
        IgnorePointer(
          ignoring: race.running,
          child: AnimatedOpacity(
            opacity: race.running ? .35 : 1,
            duration: const Duration(milliseconds: 500),
            child: _SecondsTape(
              initial: _seconds,
              onChanged: (s) => _seconds = s,
            ),
          ),
        ),
        const Flexible(child: SizedBox(height: 26)),
        _HoldButton(
          label: race.running
              ? 'Racing'
              : race.phase == SahiRacePhase.idle
              ? 'Hold to race'
              : 'Hold to race again',
          enabled: !race.running,
          onHeld: () => widget.onRace(_seconds),
        ),
      ],
    );
  }

  Widget _title(SahiRace race, ({SahiEngineKind winner, double factor})? v) {
    final style = Zen.serif(34);
    if (v != null) {
      if (v.factor < 1.05) {
        return Text('Neck and neck.', style: style);
      }
      return Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: v.winner.label,
              style: Zen.serif(34, color: Zen.of(v.winner), italic: true),
            ),
            TextSpan(text: ', ${v.factor.toStringAsFixed(1)}×\nfaster.'),
          ],
        ),
        style: style,
      );
    }
    if (race.phase == SahiRacePhase.failed) {
      return Text('No feed.\nCheck the server.', style: style);
    }
    return Text('Who reads\nthe feed faster?', style: style);
  }

  String _valueFor(SahiEngineKind engine) {
    final race = _race;
    if (race.running && race.current == engine) {
      final live = race.liveMicrosPerTick;
      return live == null ? '·' : '${live.toStringAsFixed(1)} µs';
    }
    final run = race.latest(engine);
    return run == null ? '—' : '${run.microsPerTick.toStringAsFixed(1)} µs';
  }

  /// While racing: how far through its window each engine is. Once both
  /// have run: speed relative to the winner, the winner at full length.
  _Fill _fillFor(
    SahiEngineKind engine,
    ({SahiEngineKind winner, double factor})? verdict,
  ) {
    final race = _race;
    if (verdict != null) {
      return _Fill(engine == verdict.winner ? 1 : 1 / verdict.factor, 1);
    }
    if (race.running && race.current == engine) {
      final p = race.progress;
      return _Fill(1 - math.pow(1 - p, 3).toDouble(), .45);
    }
    if (race.latest(engine) != null) return const _Fill(1, .45);
    return const _Fill(0, .45);
  }
}

class _Fill {
  const _Fill(this.length, this.opacity);

  final double length;
  final double opacity;
}

class _Runner extends StatelessWidget {
  const _Runner({
    required this.engine,
    required this.value,
    required this.fill,
    required this.settled,
  });

  final SahiEngineKind engine;
  final String value;
  final _Fill fill;

  /// The final reveal animates slowly; live progress follows at once.
  final bool settled;

  @override
  Widget build(BuildContext context) {
    final color = Zen.of(engine);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Expanded(
              child: Text(
                engine.label,
                style: Zen.serif(30, color: color, italic: true),
              ),
            ),
            Text(value, style: Zen.mono(12, color: Zen.dim)),
          ],
        ),
        const SizedBox(height: 10),
        SizedBox(
          height: 1,
          child: ColoredBox(
            color: Zen.faint,
            child: TweenAnimationBuilder<double>(
              tween: Tween(end: fill.length),
              duration: settled
                  ? const Duration(milliseconds: 1600)
                  : const Duration(milliseconds: 120),
              curve: settled ? Curves.easeOutCubic : Curves.linear,
              builder: (context, f, _) => FractionallySizedBox(
                alignment: Alignment.centerLeft,
                widthFactor: f.clamp(0, 1),
                child: AnimatedOpacity(
                  opacity: fill.opacity,
                  duration: const Duration(milliseconds: 600),
                  child: ColoredBox(color: color),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Fades out with a blur, swaps, fades back in. [id] says when to swap.
class _SwapTitle extends StatefulWidget {
  const _SwapTitle({super.key, required this.id, required this.child});

  final String id;
  final Widget child;

  @override
  State<_SwapTitle> createState() => _SwapTitleState();
}

class _SwapTitleState extends State<_SwapTitle>
    with SingleTickerProviderStateMixin {
  late final AnimationController _out = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 450),
  );
  late Widget _shown = widget.child;
  late String _shownId = widget.id;

  @override
  void didUpdateWidget(_SwapTitle old) {
    super.didUpdateWidget(old);
    if (widget.id == _shownId) {
      _shown = widget.child;
      return;
    }
    _out.forward().then((_) {
      if (!mounted) return;
      setState(() {
        _shown = widget.child;
        _shownId = widget.id;
      });
      _out.reverse();
    });
  }

  @override
  void dispose() {
    _out.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _out,
      builder: (context, child) {
        final v = Zen.ease.transform(_out.value);
        return Opacity(
          opacity: 1 - v,
          child: Transform.translate(
            offset: Offset(0, 8 * v),
            child: v > .01
                ? ImageFiltered(
                    imageFilter: ImageFilter.blur(sigmaX: 6 * v, sigmaY: 6 * v),
                    child: child,
                  )
                : child,
          ),
        );
      },
      // Fixed height: the swap never moves what is below.
      child: SizedBox(
        height: 80,
        child: Align(alignment: Alignment.topLeft, child: _shown),
      ),
    );
  }
}

/// A ruler of seconds, 5 to 60, scrolled under a fixed needle.
class _SecondsTape extends StatefulWidget {
  const _SecondsTape({required this.initial, required this.onChanged});

  final int initial;
  final ValueChanged<int> onChanged;

  @override
  State<_SecondsTape> createState() => _SecondsTapeState();
}

class _SecondsTapeState extends State<_SecondsTape> {
  static const int _min = 5, _max = 60;
  static const double _step = 12;

  late final FixedExtentScrollController _scroll =
      FixedExtentScrollController(initialItem: widget.initial - _min);
  late int _value = widget.initial;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Expanded(child: Text('seconds each', style: Zen.sans(12))),
            Text('$_value', style: Zen.serif(28, weight: 300)),
          ],
        ),
        const SizedBox(height: 10),
        SizedBox(
          height: 42,
          child: Stack(
            children: [
              ShaderMask(
                blendMode: BlendMode.dstIn,
                shaderCallback: (rect) => const LinearGradient(
                  colors: [
                    Color(0x00000000),
                    Color(0xFF000000),
                    Color(0xFF000000),
                    Color(0x00000000),
                  ],
                  stops: [0, .28, .72, 1],
                ).createShader(rect),
                child: RotatedBox(
                  quarterTurns: 3,
                  child: ListWheelScrollView.useDelegate(
                    controller: _scroll,
                    itemExtent: _step,
                    diameterRatio: 1000,
                    perspective: .0001,
                    physics: const FixedExtentScrollPhysics(),
                    onSelectedItemChanged: (i) {
                      HapticFeedback.selectionClick();
                      setState(() => _value = _min + i);
                      widget.onChanged(_value);
                    },
                    childDelegate: ListWheelChildBuilderDelegate(
                      childCount: _max - _min + 1,
                      builder: (context, i) {
                        final major = (_min + i) % 5 == 0;
                        // Drawn in the wheel's frame: x is the tick's height.
                        return Align(
                          alignment: Alignment.centerLeft,
                          child: Container(
                            width: major ? 20 : 10,
                            height: 1,
                            color: major
                                ? Zen.ink.withValues(alpha: .8)
                                : Zen.dim.withValues(alpha: .6),
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ),
              const Align(
                alignment: Alignment.bottomCenter,
                child: SizedBox(
                  width: 1,
                  height: 32,
                  child: IgnorePointer(child: ColoredBox(color: Zen.rust)),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Press and hold for 0.7 s; letting go early springs the fill back.
class _HoldButton extends StatefulWidget {
  const _HoldButton({
    required this.label,
    required this.enabled,
    required this.onHeld,
  });

  final String label;
  final bool enabled;
  final VoidCallback onHeld;

  @override
  State<_HoldButton> createState() => _HoldButtonState();
}

class _HoldButtonState extends State<_HoldButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _fill = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 700),
  )..addStatusListener(_onStatus);
  bool _down = false;

  void _onStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed) return;
    HapticFeedback.heavyImpact();
    widget.onHeld();
    _release();
  }

  void _press() {
    if (!widget.enabled) return;
    setState(() => _down = true);
    _fill.forward();
  }

  void _release() {
    if (!_down) return;
    setState(() => _down = false);
    _fill.animateBack(
      0,
      duration: const Duration(milliseconds: 600),
      curve: Zen.spring,
    );
  }

  @override
  void dispose() {
    _fill.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      enabled: widget.enabled,
      label: widget.label,
      excludeSemantics: true,
      onTap: widget.enabled ? widget.onHeld : null,
      child: Listener(
        onPointerDown: (_) => _press(),
        onPointerUp: (_) => _release(),
        onPointerCancel: (_) => _release(),
        child: AnimatedScale(
          scale: _down ? .97 : 1,
          duration: const Duration(milliseconds: 400),
          curve: Zen.spring,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 400),
            height: 54,
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: _down ? const Color(0x55FFFFFF) : Zen.line,
              ),
            ),
            child: Stack(
              fit: StackFit.expand,
              children: [
                AnimatedBuilder(
                  animation: _fill,
                  builder: (context, _) => FractionallySizedBox(
                    alignment: Alignment.centerLeft,
                    widthFactor: _fill.value.clamp(0, 1),
                    child: ColoredBox(color: Zen.ink.withValues(alpha: .12)),
                  ),
                ),
                Center(
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 400),
                    child: Text(
                      widget.label,
                      key: ValueKey(widget.label),
                      style: Zen.sans(
                        14,
                        color: widget.enabled ? Zen.ink : Zen.dim,
                        tracking: .3,
                      ),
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
