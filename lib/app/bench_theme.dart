import 'package:flutter/animation.dart';
import 'package:flutter/painting.dart';

import '../features/sahi/data/sahi_engine.dart';

/// Visual tokens: a navy trading terminal. Dart is blue, Rust is orange,
/// price moves are green and red. Text is the platform font with tabular
/// figures so numbers line up; hex and raw payloads use Martian Mono.
abstract final class Bench {
  static const Color bg = Color(0xFF0A0E15);
  static const Color surface = Color(0xFF10151E);
  static const Color raised = Color(0xFF161C27);
  static const Color grid = Color(0xFF151B25);
  static const Color rule = Color(0xFF1F2734);
  static const Color text = Color(0xFFE8ECF2);
  static const Color dim = Color(0xFF94A0B4);
  static const Color faint = Color(0xFF5F6A7E);

  static const Color dart = Color(0xFF3D8BFF);
  static const Color rust = Color(0xFFFF7A2F);
  static const Color up = Color(0xFF1FC77E);
  static const Color down = Color(0xFFF2495C);
  static const Color highlight = Color(0xFFF5C451);

  static Color of(SahiEngineKind engine) =>
      engine == SahiEngineKind.dart ? dart : rust;

  static const double gutter = 14;
  static const Cubic ease = Cubic(.2, .8, .2, 1);

  static const List<FontFeature> _tabular = [FontFeature.tabularFigures()];

  static FontWeight _weight(double w) =>
      FontWeight.values[((w / 100).round() - 1).clamp(0, 8)];

  /// Small labels: captions, column heads, tab names.
  static TextStyle label(
    double size, {
    Color color = dim,
    double weight = 500,
    double tracking = 0,
  }) => TextStyle(
    fontSize: size,
    color: color,
    letterSpacing: tracking,
    height: 1.25,
    fontWeight: _weight(weight),
    fontFeatures: _tabular,
  );

  /// Titles and large readings.
  static TextStyle heading(
    double size, {
    Color color = text,
    double weight = 700,
    double height = 1.15,
  }) => TextStyle(
    fontSize: size,
    color: color,
    height: height,
    letterSpacing: size >= 20 ? -.5 : 0,
    fontWeight: _weight(weight),
    fontFeatures: _tabular,
  );

  /// Raw bytes and code: fixed width.
  static TextStyle mono(
    double size, {
    Color color = text,
    double weight = 400,
  }) => TextStyle(
    fontFamily: 'MartianMono',
    fontSize: size,
    color: color,
    height: 1.4,
    fontVariations: [
      FontVariation('wght', weight),
      FontVariation('wdth', 87.5),
    ],
  );
}

/// Shared number formatting for readings.
abstract final class Fmt {
  static String micros(double? us) {
    if (us == null || us.isNaN) return '–';
    return us < 10 ? us.toStringAsFixed(2) : us.toStringAsFixed(1);
  }

  static String count(num n) {
    final s = n.round().abs().toString();
    final out = StringBuffer(n < 0 ? '−' : '');
    for (var i = 0; i < s.length; i++) {
      if (i > 0 && (s.length - i) % 3 == 0) out.write(',');
      out.write(s[i]);
    }
    return out.toString();
  }

  static String clock(Duration d) {
    final s = d.inSeconds.clamp(0, 359999);
    return '${(s ~/ 60).toString().padLeft(2, '0')}:'
        '${(s % 60).toString().padLeft(2, '0')}';
  }

  static String bytes(double perSecond) {
    if (perSecond >= 1e6) return '${(perSecond / 1e6).toStringAsFixed(2)} MB';
    return '${(perSecond / 1e3).toStringAsFixed(1)} kB';
  }
}
