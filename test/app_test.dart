import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:market_stream_benchmark/app/benchmark_app.dart';
import 'package:market_stream_benchmark/app/server_settings.dart';
import 'package:market_stream_benchmark/features/sahi/presentation/market_screen.dart';

void main() {
  testWidgets('opens on the stream and moves between the three screens', (
    tester,
  ) async {
    tester.view
      ..physicalSize = const Size(1170, 2532) // a 390 × 844 phone
      ..devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const BenchmarkApp());
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Dart'), findsWidgets);

    await tester.tap(find.bySemanticsLabel('Race'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Hold to race'), findsOneWidget);

    await tester.tap(find.bySemanticsLabel('Market'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(MarketScreen), findsOneWidget);

    // Leave no feed timers behind.
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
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
