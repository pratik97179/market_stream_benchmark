import 'package:flutter/animation.dart';
import 'package:flutter/painting.dart';

import '../features/sahi/data/sahi_engine.dart';

/// Design tokens: a calm night palette, thin lines, three typefaces.
abstract final class Zen {
  static const Color bg = Color(0xFF0D1020);
  static const Color bgGlow = Color(0xFF1A2050);
  static const Color ink = Color(0xFFE9ECFF);
  static const Color dim = Color(0xFF6B7194);
  static const Color faint = Color(0xFF1C2142);
  static const Color line = Color(0x2AFFFFFF);
  static const Color dart = Color(0xFF8FB3FF);
  static const Color rust = Color(0xFFFF9A5C);
  static const Color up = Color(0xFF7FE0BD);
  static const Color down = Color(0xFFFF8AA3);

  static Color of(SahiEngineKind engine) =>
      engine == SahiEngineKind.rust ? rust : dart;

  /// Overshoots a little, then settles.
  static const Curve spring = Cubic(.22, 1.2, .36, 1);
  static const Curve ease = Cubic(.2, .8, .2, 1);

  static const Duration screenFade = Duration(milliseconds: 600);
  static const Duration screenMove = Duration(milliseconds: 700);

  static const double gutter = 28;

  /// Night sky: a soft glow from the top.
  static const BoxDecoration backdrop = BoxDecoration(
    gradient: RadialGradient(
      center: Alignment(0, -1.1),
      radius: 1.3,
      colors: [bgGlow, bg],
      stops: [0, .7],
    ),
  );

  // Cormorant Garamond: headlines and engine names.
  static TextStyle serif(
    double size, {
    Color color = ink,
    bool italic = false,
    double weight = 300,
    double height = 1.12,
  }) => TextStyle(
    fontFamily: 'Cormorant',
    fontSize: size,
    height: height,
    color: color,
    fontStyle: italic ? FontStyle.italic : FontStyle.normal,
    fontVariations: [FontVariation('wght', weight)],
    letterSpacing: -.2,
  );

  // Outfit: labels and the little text there is.
  static TextStyle sans(
    double size, {
    Color color = dim,
    double weight = 300,
    double tracking = 0,
  }) => TextStyle(
    fontFamily: 'Outfit',
    fontSize: size,
    height: 1.3,
    color: color,
    fontVariations: [FontVariation('wght', weight)],
    letterSpacing: tracking,
  );

  // DM Mono: every number.
  static TextStyle mono(
    double size, {
    Color color = ink,
    FontWeight weight = FontWeight.w300,
  }) => TextStyle(
    fontFamily: 'DMMono',
    fontSize: size,
    height: 1,
    color: color,
    fontWeight: weight,
    fontFeatures: const [FontFeature.tabularFigures()],
  );
}
