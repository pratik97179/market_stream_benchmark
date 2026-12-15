import 'package:flutter_test/flutter_test.dart';
import 'package:market_stream_benchmark/app/benchmark_app.dart';
import 'package:market_stream_benchmark/app/server_settings.dart';
import 'package:market_stream_benchmark/features/sahi/data/sahi_engine_ffi.dart';
import 'package:market_stream_benchmark/features/trading/data/benchmark_feed.dart';

void main() {
  testWidgets('Home screen lists every benchmark variant', (tester) async {
    await tester.pumpWidget(const BenchmarkApp());

    expect(find.text('Market Feed Benchmark'), findsOneWidget);
    for (final variant in BenchmarkVariant.values) {
      await tester.scrollUntilVisible(find.text(variant.title), 100);
      expect(find.text(variant.title), findsOneWidget);
    }
    await tester.scrollUntilVisible(find.text('Server: 127.0.0.1:8080'), -100);
    expect(find.text('Server: 127.0.0.1:8080'), findsOneWidget);
  });

  test('Rust engine is bundled and callable through FFI', () {
    expect(sahiEngineAbiVersion(), 1);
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
