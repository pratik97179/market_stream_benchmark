import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

/// Pre-shaped glyphs, drawn in one batch per panel.
///
/// Laying out text (shaping) is the expensive part of drawing a busy
/// table. Each character is shaped once into an image here, and a panel
/// then draws all its glyphs with a single [Canvas.drawRawAtlas] call, with
/// no text layout per frame.
///
/// Glyphs are placed by their own advance, without kerning. That matches
/// laid-out text for tabular figures and for a monospaced font, so use an
/// atlas for numbers and fixed-width text. Draw words in a proportional
/// font with [TextCache].
class GlyphAtlas {
  GlyphAtlas._(
    this._image,
    this._src,
    this._advance,
    this.height,
    this._top,
    this._dpr,
  );

  /// Printable ASCII plus the symbols the app's numbers use.
  static final String charset =
      '${String.fromCharCodes([for (var c = 0x20; c < 0x7f; c++) c])}'
      '₹−–—…·';

  static final Map<(TextStyle, double), GlyphAtlas> _cache = {};

  /// Shared atlas for [style] (its colour is ignored) at [devicePixelRatio].
  static GlyphAtlas of(TextStyle style, double devicePixelRatio) {
    final white = style.copyWith(color: const Color(0xFFFFFFFF));
    return _cache[(white, devicePixelRatio)] ??= _build(
      white,
      devicePixelRatio,
    );
  }

  final ui.Image _image;

  /// Source rect per char code, in image pixels: left, top, right, bottom.
  /// Characters with no ink (spaces) have an advance but no rect.
  final Map<int, Float32List> _src;

  /// Advance width per char code, in logical pixels.
  final Map<int, double> _advance;

  /// Line height in logical pixels, as a [Text] with the same style.
  final double height;

  /// Offset from a line's top to the top of a glyph cell.
  final double _top;
  final double _dpr;

  final _GlyphBatch _batch = _GlyphBatch();

  /// Ink may overhang the advance box by this much on either side.
  static const double _overhang = 1;
  static const double _gap = 2 * _overhang + 2;
  static const int _columns = 16;

  static GlyphAtlas _build(TextStyle style, double dpr) {
    TextPainter shape(String text) => TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
    )..layout();
    double baseline(TextPainter p) =>
        p.computeDistanceToActualBaseline(TextBaseline.alphabetic);

    final reference = shape('0');
    final lineHeight = reference.height;
    final lineBaseline = baseline(reference);
    reference.dispose();

    // A space has no ink to measure; its advance is what it adds between two
    // other glyphs.
    final pair = shape('0 0'), joined = shape('00');
    final spaceAdvance = pair.width - joined.width;
    pair.dispose();
    joined.dispose();

    final codes = charset.codeUnits;
    final painters = [for (final c in codes) shape(String.fromCharCode(c))];

    // Cells share one baseline, so glyphs from fallback fonts line up.
    var ascent = 0.0, descent = 0.0;
    for (final p in painters) {
      final b = baseline(p);
      if (b > ascent) ascent = b;
      if (p.height - b > descent) descent = p.height - b;
    }
    final cellHeight = ascent + descent;

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)..scale(dpr);
    final src = <int, Float32List>{};
    final advance = <int, double>{};
    var x = _gap, y = _gap, width = 0.0;
    for (var i = 0; i < painters.length; i++) {
      if (i > 0 && i % _columns == 0) {
        x = _gap;
        y += cellHeight + _gap;
      }
      final p = painters[i];
      final code = codes[i];
      if (code == 0x20) {
        advance[code] = spaceAdvance;
      } else {
        p.paint(canvas, Offset(x, y + ascent - baseline(p)));
        advance[code] = p.width;
        src[code] = Float32List.fromList([
          (x - _overhang) * dpr,
          y * dpr,
          (x + p.width + _overhang) * dpr,
          (y + cellHeight) * dpr,
        ]);
      }
      x += p.width + _gap;
      if (x > width) width = x;
      p.dispose();
    }
    final image = recorder.endRecording().toImageSync(
      (width * dpr).ceil(),
      ((y + cellHeight + _gap) * dpr).ceil(),
    );
    return GlyphAtlas._(
      image,
      src,
      advance,
      lineHeight,
      lineBaseline - ascent,
      dpr,
    );
  }

  /// Whether every character of [text] is in the atlas.
  bool covers(String text) {
    for (var i = 0; i < text.length; i++) {
      if (!_advance.containsKey(text.codeUnitAt(i))) return false;
    }
    return true;
  }

  /// Width of [text] in logical pixels.
  double measure(String text) {
    var width = 0.0;
    for (var i = 0; i < text.length; i++) {
      width += _advance[text.codeUnitAt(i)] ?? 0;
    }
    return width;
  }

  /// Queues [text] with its line box's top-left at ([x], [y]).
  void add(String text, double x, double y, Color color) {
    final dpr = _dpr, scale = 1 / dpr;
    // Snap to device pixels so glyphs stay crisp.
    var px = (x * dpr).roundToDouble() / dpr;
    final py = ((y + _top) * dpr).roundToDouble() / dpr;
    final argb = color.toARGB32();
    for (var i = 0; i < text.length; i++) {
      final code = text.codeUnitAt(i);
      final src = _src[code];
      if (src != null) _batch.add(scale, px - _overhang, py, src, argb);
      px += _advance[code] ?? 0;
    }
  }

  /// Queues [text] right-aligned to [right].
  void addRight(String text, double right, double y, Color color) =>
      add(text, right - measure(text), y, color);

  /// Draws everything queued, then empties the queue.
  void draw(Canvas canvas) => _batch.draw(canvas, _image);
}

/// Reusable buffers for one [Canvas.drawRawAtlas] call.
class _GlyphBatch {
  Float32List _transforms = Float32List(4 * 256);
  Float32List _rects = Float32List(4 * 256);
  Int32List _colors = Int32List(256);
  int _count = 0;

  static final Paint _paint = Paint()..filterQuality = FilterQuality.low;

  void add(double scale, double x, double y, Float32List src, int argb) {
    if (_count == _colors.length) _grow();
    final o = _count * 4;
    _transforms[o] = scale; // scos
    _transforms[o + 1] = 0; // ssin
    _transforms[o + 2] = x;
    _transforms[o + 3] = y;
    _rects[o] = src[0];
    _rects[o + 1] = src[1];
    _rects[o + 2] = src[2];
    _rects[o + 3] = src[3];
    _colors[_count] = argb;
    _count++;
  }

  void _grow() {
    final capacity = _colors.length * 2;
    _transforms = Float32List(capacity * 4)
      ..setRange(0, _count * 4, _transforms);
    _rects = Float32List(capacity * 4)..setRange(0, _count * 4, _rects);
    _colors = Int32List(capacity)..setRange(0, _count, _colors);
  }

  void draw(Canvas canvas, ui.Image image) {
    if (_count == 0) return;
    canvas.drawRawAtlas(
      image,
      Float32List.sublistView(_transforms, 0, _count * 4),
      Float32List.sublistView(_rects, 0, _count * 4),
      Int32List.sublistView(_colors, 0, _count),
      BlendMode.modulate,
      null,
      _paint,
    );
    _count = 0;
  }
}

/// Laid-out text kept between frames, for words a painted table repeats:
/// symbols, type names, field paths. Painted exactly as a [Text] with the
/// same style, width and alignment.
abstract final class TextCache {
  static const int _limit = 512;
  static final Map<(String, TextStyle, double, TextAlign, bool), TextPainter>
  _painters = {};

  /// [text] laid out in [style], wrapped at [maxWidth]. With [ellipsis] it
  /// stays on one line and ends in '…' when too long, like
  /// [TextOverflow.ellipsis].
  static TextPainter of(
    String text,
    TextStyle style, {
    double maxWidth = double.infinity,
    TextAlign align = TextAlign.left,
    bool ellipsis = false,
  }) {
    final key = (text, style, maxWidth, align, ellipsis);
    final cached = _painters[key];
    if (cached != null) return cached;
    // Unbounded keys (decoded values) could grow this forever; start over.
    // Painters are not disposed: one may still be in use this frame.
    if (_painters.length >= _limit) _painters.clear();
    return _painters[key] = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
      textAlign: align,
      ellipsis: ellipsis ? '\u2026' : null,
    )..layout(maxWidth: maxWidth);
  }
}
