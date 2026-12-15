import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../features/sahi/data/sahi_live_feed.dart';
import '../features/sahi/data/sahi_market_controller.dart';
import '../features/sahi/data/sahi_race.dart';
import '../features/sahi/presentation/market_screen.dart';
import '../features/sahi/presentation/race_screen.dart';
import '../features/sahi/presentation/stream_screen.dart';
import 'server_settings.dart';
import 'zen.dart';

enum ZenTab { stream, market, race }

/// The whole app: three screens on one canvas, crossing with a soft blur,
/// and three detached icons at the bottom.
class ZenShell extends StatefulWidget {
  const ZenShell({super.key});

  @override
  State<ZenShell> createState() => _ZenShellState();
}

class _ZenShellState extends State<ZenShell> {
  // Unattended runs for tool/bench.dart.
  static const bool _benchSuite = bool.fromEnvironment('BENCH_SUITE');
  static const int _benchSeconds = int.fromEnvironment(
    'BENCH_DURATION',
    defaultValue: 20,
  );
  static const int _benchRounds = int.fromEnvironment(
    'BENCH_ROUNDS',
    defaultValue: 5,
  );
  static const String _benchLoad = String.fromEnvironment(
    'BENCH_LOAD',
    defaultValue: 'heavy',
  );

  final SahiMarketController _controller = SahiMarketController();
  late final SahiLiveFeed _feed = SahiLiveFeed(_controller);
  late final SahiRace _race = SahiRace(_controller);
  ZenTab _tab = _benchSuite ? ZenTab.race : ZenTab.stream;
  AppSettings? _settings;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final settings = AppSettingsScope.of(context);
    if (!identical(settings, _settings)) {
      _settings = settings;
      if (_benchSuite) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _runBench());
      }
    }
    if (!_benchSuite && !_race.running) _feed.start(settings.serverAddress);
  }

  @override
  void dispose() {
    _race.cancel();
    _feed.dispose();
    _race.dispose();
    _controller.dispose();
    super.dispose();
  }

  Future<void> _startRace(int seconds) async {
    final server = AppSettingsScope.read(context).serverAddress;
    await _feed.suspend();
    await _race.run(server: server, seconds: seconds);
    if (mounted) await _feed.resume();
  }

  Future<void> _runBench() async {
    final load = SahiLoad.values.byName(_benchLoad);
    final server = AppSettingsScope.read(context).serverAddress;
    final view = PlatformDispatcher.instance.views.firstOrNull;
    // tool/bench.dart reads result lines from /results; the log is a copy.
    WebSocket? upload;
    try {
      upload = await WebSocket.connect('${server.websocketUri('/results')}');
    } catch (error) {
      debugPrint('Results upload unavailable: $error');
    }
    void report(String kind, [Object? body]) {
      final line = body == null ? kind : '$kind ${jsonEncode(body)}';
      debugPrint(line);
      upload?.add(line);
    }

    report('BENCH_SUITE_START', {
      'load': load.name,
      'durationSeconds': _benchSeconds,
      'rounds': _benchRounds,
      'refreshRate': view?.display.refreshRate,
      'os': Platform.operatingSystem,
      'osVersion': Platform.operatingSystemVersion,
      'cpus': Platform.numberOfProcessors,
      'mode': kProfileMode
          ? 'profile'
          : kReleaseMode
          ? 'release'
          : 'debug',
    });
    await _race.run(
      server: server,
      seconds: _benchSeconds,
      rounds: _benchRounds,
      load: load,
      onRun: (run) => report('BENCH_RUN', run.toJson()),
    );
    if (_race.error != null) report('BENCH_ERROR', {'error': _race.error});
    report('BENCH_SUITE_DONE');
    await upload?.close();
  }

  void _select(ZenTab tab) {
    if (tab == _tab) return;
    HapticFeedback.selectionClick();
    setState(() => _tab = tab);
  }

  @override
  Widget build(BuildContext context) {
    final insets = MediaQuery.paddingOf(context);
    final padding = EdgeInsets.fromLTRB(
      Zen.gutter,
      insets.top + 28,
      Zen.gutter,
      insets.bottom + 112,
    );
    Widget screen(ZenTab tab, Widget child) => _ZenScreen(
      active: _tab == tab,
      child: Padding(padding: padding, child: child),
    );

    return Scaffold(
      resizeToAvoidBottomInset: false,
      body: DecoratedBox(
        decoration: Zen.backdrop,
        child: Stack(
          fit: StackFit.expand,
          children: [
            screen(
              ZenTab.stream,
              StreamScreen(feed: _feed, race: _race),
            ),
            screen(
              ZenTab.market,
              MarketScreen(feed: _feed, race: _race),
            ),
            screen(
              ZenTab.race,
              RaceScreen(race: _race, onRace: _startRace),
            ),
            Positioned(
              top: insets.top + 10,
              right: Zen.gutter - 12,
              child: _ConnectionDot(feed: _feed, race: _race),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: insets.bottom + 28,
              child: _Tabs(current: _tab, onSelect: _select),
            ),
          ],
        ),
      ),
    );
  }
}

/// A screen that fades, sinks and blurs away when inactive.
class _ZenScreen extends StatelessWidget {
  const _ZenScreen({required this.active, required this.child});

  final bool active;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final reduce = MediaQuery.disableAnimationsOf(context);
    return TweenAnimationBuilder<double>(
      tween: Tween(end: active ? 1 : 0),
      duration: reduce ? Duration.zero : Zen.screenMove,
      curve: Zen.ease,
      child: TickerMode(enabled: active, child: child),
      builder: (context, v, child) {
        if (v == 0) return Offstage(child: child);
        final hidden = 1 - v;
        Widget out = Opacity(
          // Opacity settles a little before the movement does.
          opacity: Curves.easeOut.transform(v),
          child: Transform.translate(
            offset: Offset(0, 20 * hidden),
            child: Transform.scale(scale: 1 - .04 * hidden, child: child),
          ),
        );
        if (hidden > .01) {
          out = ImageFiltered(
            imageFilter: ImageFilter.blur(
              sigmaX: 8 * hidden,
              sigmaY: 8 * hidden,
            ),
            child: out,
          );
        }
        return IgnorePointer(ignoring: !active, child: out);
      },
    );
  }
}

class _Tabs extends StatelessWidget {
  const _Tabs({required this.current, required this.onSelect});

  final ZenTab current;
  final ValueChanged<ZenTab> onSelect;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      spacing: 36,
      children: [
        for (final tab in ZenTab.values)
          _TabIcon(
            tab: tab,
            active: tab == current,
            onTap: () => onSelect(tab),
          ),
      ],
    );
  }
}

class _TabIcon extends StatefulWidget {
  const _TabIcon({required this.tab, required this.active, required this.onTap});

  final ZenTab tab;
  final bool active;
  final VoidCallback onTap;

  @override
  State<_TabIcon> createState() => _TabIconState();
}

class _TabIconState extends State<_TabIcon> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: widget.active,
      label: switch (widget.tab) {
        ZenTab.stream => 'Stream',
        ZenTab.market => 'Market',
        ZenTab.race => 'Race',
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => _down = true),
        onTapCancel: () => setState(() => _down = false),
        onTapUp: (_) => setState(() => _down = false),
        onTap: widget.onTap,
        child: AnimatedScale(
          scale: _down ? .86 : 1,
          duration: const Duration(milliseconds: 500),
          curve: Zen.spring,
          child: SizedBox(
            width: 44,
            height: 52,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                TweenAnimationBuilder<Color?>(
                  tween: ColorTween(end: widget.active ? Zen.ink : Zen.dim),
                  duration: const Duration(milliseconds: 500),
                  curve: Zen.ease,
                  builder: (context, color, _) => CustomPaint(
                    size: const Size.square(22),
                    painter: _TabIconPainter(widget.tab, color!),
                  ),
                ),
                const SizedBox(height: 8),
                AnimatedScale(
                  scale: widget.active ? 1 : 0,
                  duration: const Duration(milliseconds: 550),
                  curve: Zen.spring,
                  child: const _Dot(size: 3, color: Zen.ink),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Thin-line icons on a 24-unit grid.
class _TabIconPainter extends CustomPainter {
  _TabIconPainter(this.tab, this.color);

  final ZenTab tab;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 24);
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.1
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    switch (tab) {
      case ZenTab.stream:
        canvas.drawCircle(const Offset(12, 12), 5, paint);
        for (final (a, b) in const [
          (Offset(12, 2.5), Offset(12, 4.5)),
          (Offset(12, 19.5), Offset(12, 21.5)),
          (Offset(2.5, 12), Offset(4.5, 12)),
          (Offset(19.5, 12), Offset(21.5, 12)),
        ]) {
          canvas.drawLine(a, b, paint);
        }
      case ZenTab.market:
        canvas.drawPath(
          Path()
            ..moveTo(3, 16.5)
            ..lineTo(8, 11)
            ..lineTo(12, 14)
            ..lineTo(21, 4.5),
          paint,
        );
      case ZenTab.race:
        canvas
          ..drawLine(const Offset(3, 8.5), const Offset(15, 8.5), paint)
          ..drawLine(const Offset(3, 15.5), const Offset(21, 15.5), paint);
    }
  }

  @override
  bool shouldRepaint(_TabIconPainter old) =>
      old.color != color || old.tab != tab;
}

class _Dot extends StatelessWidget {
  const _Dot({required this.size, required this.color});

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: DecoratedBox(
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    ),
  );
}

/// Feed state as one quiet dot; tap it to change the server.
class _ConnectionDot extends StatelessWidget {
  const _ConnectionDot({required this.feed, required this.race});

  final SahiLiveFeed feed;
  final SahiRace race;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([feed, race]),
      builder: (context, _) {
        final (color, label) = race.running
            ? (Zen.of(race.current ?? feed.engine), 'Racing')
            : switch (feed.status) {
                SahiFeedStatus.live => (Zen.up, 'Connected'),
                SahiFeedStatus.failed => (Zen.down, 'Offline'),
                _ => (Zen.dim, 'Connecting'),
              };
        return Semantics(
          button: true,
          label: '$label. Server settings',
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => showServerSheet(context, onRetry: feed.retry),
            child: SizedBox.square(
              dimension: 36,
              child: Center(
                child: TweenAnimationBuilder<Color?>(
                  tween: ColorTween(end: color),
                  duration: const Duration(milliseconds: 600),
                  builder: (context, c, _) => _Dot(size: 5, color: c!),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
