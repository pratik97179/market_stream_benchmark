import 'dart:typed_data';

import 'package:fixnum/fixnum.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:market_stream_benchmark/app/benchmark_app.dart';
import 'package:market_stream_benchmark/app/server_settings.dart';
import 'package:market_stream_benchmark/features/sahi/data/runtime_probe.dart';
import 'package:market_stream_benchmark/features/sahi/data/sahi_engine.dart';
import 'package:market_stream_benchmark/features/sahi/data/sahi_feed_worker.dart';
import 'package:market_stream_benchmark/features/sahi/data/sahi_live_feed.dart';
import 'package:market_stream_benchmark/features/sahi/data/sahi_race.dart';
import 'package:market_stream_benchmark/features/sahi/data/sahi_market_controller.dart';
import 'package:market_stream_benchmark/features/sahi/domain/sahi_store.dart';
import 'package:market_stream_benchmark/features/sahi/presentation/feed_screen.dart';
import 'package:market_stream_benchmark/features/sahi/presentation/market_screen.dart';
import 'package:market_stream_benchmark/features/sahi/presentation/race_screen.dart';
import 'package:market_stream_benchmark/generated/sahi_marketdata.pb.dart';

void main() {
  testWidgets('opens on Engines and moves between the screens', (tester) async {
    tester.view
      ..physicalSize =
          const Size(1170, 2532) // a 390 × 844 phone
      ..devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const BenchmarkApp());
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Worker time per tick'), findsOneWidget);

    await tester.tap(find.bySemanticsLabel('Benchmark'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Run benchmark'), findsOneWidget);

    await tester.tap(find.bySemanticsLabel('Market'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(MarketScreen), findsOneWidget);
    expect(find.text('Waiting for ticks'), findsWidgets);

    await tester.tap(find.bySemanticsLabel('Feed'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(FeedScreen), findsOneWidget);
    expect(find.text('Frames appear once the feed is live.'), findsOneWidget);

    // Leave no feed timers behind.
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('lays out a full Market screen on a phone', (tester) async {
    tester.view
      ..physicalSize = const Size(1170, 2532)
      ..devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final controller = SahiMarketController();
    final feed = SahiLiveFeed(controller);
    final probe = RuntimeProbe(engineOf: () => null);
    addTearDown(() {
      feed.dispose();
      probe.dispose();
    });

    // Fill the store as a running feed would.
    final store = controller.store;
    const t0 = 1765000000000; // ms
    for (final s in store.byId.values) {
      s
        ..ltp = s.info.prevClose + 12345
        ..lastTradeTime = t0
        ..volume = 1234567;
    }
    final chart = store.byId[store.chartInstrumentId]!
      ..openInterest = 12204150
      ..prevOpenInterest = 11983000
      ..dprUpper = 2678500
      ..dprLower = 2191500
      ..totalBuyQty = 412500
      ..totalSellQty = 387250;
    for (final side in [chart.bids, chart.asks]) {
      side.count = SahiBookSide.maxLevels;
      for (var i = 0; i < side.count; i++) {
        side
          ..prices[i] = chart.ltp! + (side == chart.asks ? i : -i - 1) * 5
          ..quantities[i] = 99975
          ..orders[i] = 120;
      }
    }
    for (var i = 0; i < SahiInstrumentState.maxCandles; i++) {
      chart.candles.add(
        Candle(
          intervalStartMicros: (t0 ~/ 1000 - 120 + i) * 1000000,
          open: chart.ltp! - 40,
          high: chart.ltp! + 90,
          low: chart.ltp! - 90,
          close: chart.ltp! + i % 7 * 10,
          volume: 1000 * i,
        ),
      );
    }

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: MarketScreen(feed: feed, probe: probe),
      ),
    );
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text(chart.info.symbol), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Last trades'),
      400,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump(const Duration(milliseconds: 250));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Feed screen samples only while visible, and shows a frame', (
    tester,
  ) async {
    tester.view
      ..physicalSize = const Size(1170, 2532)
      ..devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final feed = SahiLiveFeed(SahiMarketController());
    addTearDown(feed.dispose);

    Widget screen({required bool visible}) => MaterialApp(
      home: TickerMode(
        enabled: visible,
        child: FeedScreen(feed: feed, racing: false),
      ),
    );
    await tester.pumpWidget(screen(visible: true));
    await tester.pump();
    expect(feed.inspecting, isTrue);

    DepthLevel level(int price) => DepthLevel(
      price: Int64(price),
      qty: Int64(75000),
      numOrders: Int64(42),
    );
    final depth = ServerMessage(
      depthTick: DepthTick(
        instrumentId: Int64(35001),
        lastTradePrice: Int64(2441235),
        lastTradeTime: Int64(1765000000000),
        volumeToday: Int64(841275),
        bestBuys: [for (var i = 0; i < 20; i++) level(2441230 - i * 5)],
        bestSells: [for (var i = 0; i < 20; i++) level(2441235 + i * 5)],
        totalBuyQty: Int64(412500),
        totalSellQty: Int64(387250),
      ),
    ).writeToBuffer();
    feed.frames
      ..add(SahiFrameSample(receiveMicros: 1, bytes: depth))
      ..add(
        SahiFrameSample(receiveMicros: 2, bytes: Uint8List.fromList([255])),
      );
    await tester.pump();
    expect(find.text('DEPTH'), findsOneWidget);
    expect(find.text('INVALID'), findsOneWidget);

    // Select the depth frame and read it decoded, then as hex.
    await tester.tap(find.text('DEPTH'));
    await tester.pump();
    await tester.scrollUntilVisible(
      find.text('lastTradePrice'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('2441235  (₹24,412.35)'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Hex'));
    await tester.pump();
    expect(find.textContaining('0000  '), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(screen(visible: false));
    await tester.pump();
    expect(feed.inspecting, isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('lays out a finished Benchmark report on a phone', (
    tester,
  ) async {
    tester.view
      ..physicalSize = const Size(1170, 2532)
      ..devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final race = SahiRace(SahiMarketController());
    addTearDown(race.dispose);
    // Three rounds per engine; Rust spends a quarter of Dart's worker time.
    for (var round = 1; round <= 3; round++) {
      for (final engine in SahiEngineKind.values) {
        final rust = engine == SahiEngineKind.rust;
        race.runs.add(
          SahiRaceRun(
            engine: engine,
            round: round,
            seconds: 10,
            ticks: 40000,
            payloadBytes: 40000 * 182,
            decodeErrors: 0,
            workerBusyMicros: rust ? 50000 : 200000,
            applyMicros: 23600,
            deltas: 1000,
            decodeSamples: [
              for (var i = 1; i <= 200; i++) rust ? i % 3 : i % 9,
            ],
            stalenessSamples: [for (var i = 1; i <= 200; i++) 6000 + i],
            trace: [for (var i = 0; i < 40; i++) rust ? 1.2 : 4.6],
          ),
        );
      }
    }

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: RaceScreen(race: race, onStart: (_, _, _) {}, onStop: () {}),
      ),
    );
    expect(find.text('4.00×'), findsOneWidget);
    expect(find.text('−75%'), findsWidgets);
    await tester.scrollUntilVisible(
      find.text('Checks'),
      400,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Pass'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  test('formats paise as rupees with Indian grouping', () {
    expect(formatRupees(5), '0.05');
    expect(formatRupees(2435000), '24,350.00');
    expect(formatRupees(12345678901), '12,34,56,789.01');
    expect(formatRupees(99999), '999.99');
  });

  group('isValidIPv4', () {
    test('accepts dotted-quad addresses', () {
      expect(isValidIPv4('192.168.1.20'), isTrue);
      expect(isValidIPv4('0.0.0.0'), isTrue);
      expect(isValidIPv4('255.255.255.255'), isTrue);
    });

    test('rejects malformed addresses', () {
      for (final value in [
        '',
        '1.2.3',
        '1.2.3.4.5',
        '256.1.1.1',
        '01.2.3.4',
        '1.2.3.-4',
        '1.2.3.+4',
        'a.b.c.d',
        '::1',
      ]) {
        expect(isValidIPv4(value), isFalse, reason: value);
      }
    });
  });
}
