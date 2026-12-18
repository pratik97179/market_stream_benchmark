import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../features/sahi/data/runtime_probe.dart';
import '../features/sahi/data/sahi_live_feed.dart';
import '../features/sahi/data/sahi_market_controller.dart';
import '../features/sahi/data/sahi_race.dart';
import '../features/sahi/presentation/engines_screen.dart';
import '../features/sahi/presentation/feed_screen.dart';
import '../features/sahi/presentation/market_screen.dart';
import '../features/sahi/presentation/race_screen.dart';
import 'bench_theme.dart';
import 'bench_widgets.dart';
import 'server_settings.dart';

enum AppTab {
  engines('Engines', Icons.speed_rounded),
  market('Market', Icons.candlestick_chart_outlined),
  feed('Feed', Icons.list_alt_rounded),
  benchmark('Benchmark', Icons.science_outlined);

  const AppTab(this.label, this.icon);

  final String label;
  final IconData icon;
}

/// The whole app: a connection bar, screens that cross with a short blur,
/// and an icon tab bar at the bottom.
class AppShell extends StatefulWidget {
  const AppShell({super.key});

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  // Unattended runs for tool/bench.dart.
  static const bool _benchSuite = bool.fromEnvironment('BENCH_SUITE');
  static const int _benchSeconds = int.fromEnvironment(
    'BENCH_DURATION',
    defaultValue: 20,
  );
  static const int _benchRounds = int.fromEnvironment(
    'BENCH_ROUNDS',
    defaultValue: 4,
  );
  static const String _benchLoad = String.fromEnvironment(
    'BENCH_LOAD',
    defaultValue: 'heavy',
  );

  /// Tab on screen during the suite, so its frames are what fps measures.
  static const String _benchScreen = String.fromEnvironment(
    'BENCH_SCREEN',
    defaultValue: 'benchmark',
  );

  final SahiMarketController _controller = SahiMarketController();
  late final SahiLiveFeed _feed = SahiLiveFeed(_controller);
  late final SahiRace _race = SahiRace(_controller);
  late final RuntimeProbe _probe = RuntimeProbe(
    // A race's warm-up (connect, snapshot burst) is credited to no engine.
    engineOf: () => _race.running
        ? (_race.phase == SahiRacePhase.measuring ? _race.current : null)
        : _feed.status == SahiFeedStatus.live
        ? _feed.engine
        : null,
  );
  AppTab _tab = _benchSuite
      ? AppTab.values.byName(_benchScreen)
      : AppTab.engines;
  AppSettings? _settings;

  // While hidden no frames run, so the UI stops pulling deltas and the
  // worker would keep piling up ticks for nobody: close whatever owns the
  // feed. A race or benchmark is cancelled as interrupted and not resumed;
  // the live feed reconnects when the app is shown again.
  late final AppLifecycleListener _lifecycle;
  bool _hidden = false;

  @override
  void initState() {
    super.initState();
    _probe.start();
    _race.addListener(_probe.checkEngine);
    _feed.addListener(_probe.checkEngine);
    _lifecycle = AppLifecycleListener(onHide: _onHide, onShow: _onShow);
  }

  void _onHide() {
    _hidden = true;
    if (_race.running) {
      // The race releases its worker; the live feed stays suspended until
      // the app is shown and the race has finished shutting down.
      _race.cancel(interrupted: true);
    } else if (!_benchSuite) {
      _feed.suspend();
    }
  }

  void _onShow() {
    if (!_hidden) return;
    _hidden = false;
    // A race still shutting down resumes the feed itself when it is done.
    if (!_benchSuite && !_race.running) _feed.resume();
  }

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
    _lifecycle.dispose();
    _race.cancel();
    _probe.dispose();
    _feed.dispose();
    _race.dispose();
    _controller.dispose();
    super.dispose();
  }

  Future<void> _startRace(int seconds, int rounds, SahiLoad load) async {
    // One race at a time, and none while the last one is shutting down.
    if (_race.running) return;
    final server = AppSettingsScope.read(context).serverAddress;
    await _race.run(
      server: server,
      seconds: seconds,
      rounds: rounds,
      load: load,
      prepare: _feed.suspend,
    );
    if (mounted && !_hidden) await _feed.resume();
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
      print('Results upload unavailable: $error');
    }
    void report(String kind, [Object? body]) {
      final line = body == null ? kind : '$kind ${jsonEncode(body)}';
      print(line);
      upload?.add(line);
    }

    report('BENCH_SUITE_START', {
      'load': load.name,
      'screen': _benchScreen,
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
      // The Feed screen shows sampled frames; give it the race's.
      onFrame: _tab == AppTab.feed ? _feed.frames.add : null,
    );
    if (_race.error != null) report('BENCH_ERROR', {'error': _race.error});
    report('BENCH_SUITE_DONE');
    await upload?.close();
  }

  void _select(AppTab tab) {
    if (tab == _tab) return;
    HapticFeedback.selectionClick();
    setState(() => _tab = tab);
  }

  @override
  Widget build(BuildContext context) {
    final insets = MediaQuery.paddingOf(context);
    final padding = EdgeInsets.fromLTRB(
      Bench.gutter,
      insets.top + _StatusStrip.height,
      Bench.gutter,
      insets.bottom + _Tabs.height,
    );
    Widget screen(AppTab tab, Widget child) => _Screen(
      active: _tab == tab,
      child: Padding(padding: padding, child: child),
    );

    return Scaffold(
      backgroundColor: Bench.bg,
      resizeToAvoidBottomInset: false,
      body: Stack(
        fit: StackFit.expand,
        children: [
          screen(
            AppTab.engines,
            LiveBuilder(
              listenable: _race,
              builder: (context) => EnginesScreen(
                feed: _feed,
                probe: _probe,
                racing: _race.running,
              ),
            ),
          ),
          screen(AppTab.market, MarketScreen(feed: _feed, probe: _probe)),
          screen(
            AppTab.feed,
            LiveBuilder(
              listenable: _race,
              builder: (context) =>
                  FeedScreen(feed: _feed, racing: _race.running),
            ),
          ),
          screen(
            AppTab.benchmark,
            RaceScreen(race: _race, onStart: _startRace, onStop: _race.cancel),
          ),
          Positioned(
            top: insets.top,
            left: 0,
            right: 0,
            child: _StatusStrip(feed: _feed, race: _race),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: _Tabs(
              current: _tab,
              onSelect: _select,
              bottom: insets.bottom,
            ),
          ),
        ],
      ),
    );
  }
}

/// A screen that fades, sinks and blurs away when inactive.
class _Screen extends StatelessWidget {
  const _Screen({required this.active, required this.child});

  final bool active;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final reduce = MediaQuery.disableAnimationsOf(context);
    return TweenAnimationBuilder<double>(
      tween: Tween(end: active ? 1 : 0),
      duration: reduce ? Duration.zero : const Duration(milliseconds: 420),
      curve: Bench.ease,
      child: TickerMode(enabled: active, child: child),
      builder: (context, v, child) {
        // One fixed chain of wrappers, each switched on or off rather than
        // added or removed, so the screen's state survives every switch.
        final hidden = 1 - v;
        return Offstage(
          offstage: v == 0,
          child: IgnorePointer(
            ignoring: !active,
            child: ImageFiltered(
              enabled: hidden > .01,
              imageFilter: ImageFilter.blur(
                sigmaX: 6 * hidden,
                sigmaY: 6 * hidden,
              ),
              child: Opacity(
                // Opacity settles a little before the movement does.
                opacity: Curves.easeOut.transform(v),
                child: Transform.translate(
                  offset: Offset(0, 16 * hidden),
                  child: Transform.scale(scale: 1 - .03 * hidden, child: child),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Feed state and server address; tap to change the server.
class _StatusStrip extends StatelessWidget {
  const _StatusStrip({required this.feed, required this.race});

  static const double height = 36;

  final SahiLiveFeed feed;
  final SahiRace race;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([feed, race]),
      builder: (context, _) {
        final (color, state) = race.running
            ? (Bench.rust, 'Benchmark running')
            : switch (feed.status) {
                SahiFeedStatus.live => (Bench.up, 'Live'),
                SahiFeedStatus.failed => (Bench.down, 'No feed'),
                SahiFeedStatus.connecting => (Bench.dim, 'Connecting'),
                SahiFeedStatus.idle => (Bench.dim, 'Idle'),
              };
        final server = AppSettingsScope.of(context).serverAddress;
        return Semantics(
          button: true,
          label: 'Feed server $server, $state',
          excludeSemantics: true,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => showServerSheet(context, onRetry: feed.retry),
            child: Container(
              height: height,
              padding: const EdgeInsets.symmetric(horizontal: Bench.gutter),
              decoration: const BoxDecoration(
                color: Bench.surface,
                border: Border(bottom: BorderSide(color: Bench.rule)),
              ),
              child: Row(
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: color,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 7),
                  Text(state, style: Bench.label(12.5, color: color)),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      '$server',
                      style: Bench.label(12.5, color: Bench.faint),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Text('Server', style: Bench.label(12.5, color: Bench.dim)),
                  const Icon(
                    Icons.chevron_right_rounded,
                    size: 18,
                    color: Bench.faint,
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Icon tabs across the bottom; the current one is lit.
class _Tabs extends StatelessWidget {
  const _Tabs({
    required this.current,
    required this.onSelect,
    required this.bottom,
  });

  static const double height = 54;

  final AppTab current;
  final ValueChanged<AppTab> onSelect;
  final double bottom;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.only(bottom: bottom),
      decoration: const BoxDecoration(
        color: Bench.surface,
        border: Border(top: BorderSide(color: Bench.rule)),
      ),
      child: Row(
        children: [
          for (final tab in AppTab.values)
            Expanded(
              child: Semantics(
                button: true,
                selected: tab == current,
                label: tab.label,
                excludeSemantics: true,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => onSelect(tab),
                  child: SizedBox(
                    height: height,
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          tab.icon,
                          size: 23,
                          color: tab == current ? Bench.text : Bench.faint,
                        ),
                        const SizedBox(height: 3),
                        Text(
                          tab.label,
                          style: Bench.label(
                            11,
                            color: tab == current ? Bench.text : Bench.faint,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
