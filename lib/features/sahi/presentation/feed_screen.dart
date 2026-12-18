import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';

import '../../../app/bench_theme.dart';
import '../../../app/bench_widgets.dart';
import '../data/sahi_engine.dart';
import '../data/sahi_feed_worker.dart' show sahiInspectMaxFramesPerSecond;
import '../data/sahi_frame_log.dart';
import '../data/sahi_live_feed.dart';
import '../data/sahi_market_controller.dart' show SahiLoad;
import '../domain/sahi_universe.dart';
import '../../../app/glyph_atlas.dart';
import 'market_screen.dart' show formatRupees;

/// The live connection and the frames on it: rates and counts for the
/// whole stream, plus a sample of raw frames with their decoded fields.
///
/// Sampling runs only while this screen is visible and not paused; the
/// worker then copies at most [sahiInspectMaxFramesPerSecond] frames a
/// second to the UI isolate, which decodes each once more for display.
class FeedScreen extends StatefulWidget {
  const FeedScreen({super.key, required this.feed, required this.racing});

  final SahiLiveFeed feed;
  final bool racing;

  @override
  State<FeedScreen> createState() => _FeedScreenState();
}

enum _View { decoded, hex }

class _FeedScreenState extends State<FeedScreen> {
  static const int _streamRows = 12;
  static const int _fieldRows = 60;
  static const List<String> _types = ['depth', 'quote', 'ltp'];

  final TextEditingController _search = TextEditingController();
  late final SahiUniverse _universe = widget.feed.controller.store.universe;

  // The header follows the feed's state and its windows; the stream its
  // state (empty-list text), sampled frames and the filter.
  late final Listenable _headerSignals = Listenable.merge([
    widget.feed,
    widget.feed.windows,
  ]);
  late final Listenable _streamSignals = Listenable.merge([
    widget.feed,
    widget.feed.frames,
    _search,
  ]);

  bool _visible = false;
  bool _paused = false;
  String? _type;
  SahiFrameEntry? _selected;
  _View _view = _View.decoded;

  /// The frame [_detailFields] and [_detailHex] were worked out for.
  SahiFrameEntry? _detail;
  List<(String, String)>? _detailFields;
  List<String>? _detailHex;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible = TickerMode.valuesOf(context).enabled;
    // The feed notifies listeners; not during this build.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _syncInspect();
    });
  }

  @override
  void dispose() {
    // The shell owns the feed and stops it; nothing to switch off here.
    _search.dispose();
    super.dispose();
  }

  void _syncInspect() => widget.feed.setInspecting(_visible && !_paused);

  void _togglePause() {
    HapticFeedback.selectionClick();
    setState(() => _paused = !_paused);
    _syncInspect();
  }

  String _symbol(int? id) =>
      id == null ? '–' : _universe.byId[id]?.symbol ?? '#$id';

  bool _matches(SahiFrameEntry e, String query) {
    if (_type != null && e.typeName != _type) return false;
    return query.isEmpty || _symbol(e.instrumentId).contains(query);
  }

  bool get _live => widget.feed.status == SahiFeedStatus.live && !widget.racing;

  /// Decoded rows and hex dump of [entry], worked out once per frame shown
  /// rather than on every sample.
  List<(String, String)> _fieldsOf(SahiFrameEntry entry) {
    _hold(entry);
    return _detailFields ??= _flatten(entry.decoded);
  }

  List<String> _hexOf(SahiFrameEntry entry) {
    _hold(entry);
    return _detailHex ??= entry.hexDump.split('\n');
  }

  void _hold(SahiFrameEntry entry) {
    if (identical(entry, _detail)) return;
    _detail = entry;
    _detailFields = null;
    _detailHex = null;
  }

  @override
  Widget build(BuildContext context) {
    // Each part listens only to what it shows: the header to the feed's
    // windows, the stream to sampled frames and the filter.
    return ListView(
      padding: const EdgeInsets.only(top: 12, bottom: 24),
      children: [
        LiveBuilder(listenable: _headerSignals, builder: (_) => _header()),
        const SizedBox(height: 22),
        SectionHeader(
          'Stream',
          trailing: _PauseButton(paused: _paused, onTap: _togglePause),
        ),
        _SearchField(controller: _search),
        const SizedBox(height: 10),
        LiveBuilder(listenable: _streamSignals, builder: (_) => _stream()),
      ],
    );
  }

  Widget _header() {
    final feed = widget.feed;
    final controller = feed.controller;
    final s = feed.latest;
    final live = _live;
    final scenario = SahiScenario.forLoad(
      (controller.load ?? SahiLoad.normal).name,
    );
    final since = controller.connectedAt;
    // Stretch, so children get the list's full width as before.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Text('Feed', style: Bench.heading(20)),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                live && since != null
                    ? 'live ${Fmt.clock(DateTime.now().difference(since))}'
                    : _statusText(feed.status),
                style: Bench.label(13, color: live ? Bench.up : Bench.faint),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            SizedBox(
              width: 132,
              child: Segmented<SahiEngineKind>(
                values: SahiEngineKind.values,
                selected: feed.engine,
                enabled: !widget.racing,
                colorOf: Bench.of,
                label: (e) => e == SahiEngineKind.dart ? 'Dart' : 'Rust',
                onSelect: feed.select,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          '${controller.uri ?? feed.server ?? 'no server'} · proto3 · '
          '${feed.engine == SahiEngineKind.dart ? 'package:protobuf' : 'prost over FFI'}',
          style: Bench.label(12.5),
        ),
        const SizedBox(height: 4),
        Text(
          'Subscribed: depth ${scenario.depth.length} · '
          'quote ${scenario.quote.length} · LTP ${scenario.ltp.length}',
          style: Bench.label(12.5, color: Bench.faint),
        ),
        const SizedBox(height: 14),
        _Counters(
          cells: [
            ('Ticks/s', s == null ? '–' : Fmt.count(s.ticksPerSecond)),
            ('Payload/s', s == null ? '–' : Fmt.bytes(s.bytesPerSecond)),
            ('Ticks', Fmt.count(feed.totalTicks)),
            ('Errors', '${feed.decodeErrors}'),
          ],
          alert: feed.decodeErrors > 0 ? 3 : null,
        ),
      ],
    );
  }

  Widget _stream() {
    final feed = widget.feed;
    final live = _live;
    final entries = feed.frames.entries;
    final query = _search.text.trim().toUpperCase();
    final shown = [
      for (var i = entries.length - 1; i >= 0; i--)
        if (_matches(entries[i], query)) entries[i],
    ];
    final selected = _selected != null && entries.contains(_selected)
        ? _selected!
        : shown.isEmpty
        ? null
        : shown.first;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _TypeChips(
          types: _types,
          selected: _type,
          counts: feed.frames.typeCounts,
          total: feed.frames.sampled,
          onSelect: (t) => setState(() {
            _type = t;
            _selected = null;
          }),
        ),
        const SizedBox(height: 10),
        if (shown.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Text(
              _paused
                  ? 'Sampling paused.'
                  : live
                  ? 'Waiting for sampled frames.'
                  : 'Frames appear once the feed is live.',
              style: Bench.label(13, color: Bench.faint),
            ),
          )
        else
          _StreamTable(
            rows: shown.take(_streamRows).toList(),
            selected: selected,
            symbol: _symbol,
            onSelect: (e) => setState(() => _selected = e),
          ),
        const SizedBox(height: 6),
        Text(
          'Up to $sahiInspectMaxFramesPerSecond frames a second are '
          'sampled while this screen is open, then decoded again here '
          'for display. The engine path is unchanged.',
          style: Bench.label(12, color: Bench.faint),
        ),
        if (selected != null) ...[
          const SizedBox(height: 22),
          SectionHeader(
            '#${selected.seq} ${selected.typeName}',
            trailing: Text(
              '${selected.bytes.length} B · ${_symbol(selected.instrumentId)}',
              style: Bench.label(12, color: Bench.faint),
            ),
          ),
          SizedBox(
            width: 180,
            child: Segmented<_View>(
              values: _View.values,
              selected: _view,
              label: (v) => v == _View.decoded ? 'Decoded' : 'Hex',
              onSelect: (v) => setState(() => _view = v),
            ),
          ),
          const SizedBox(height: 10),
          if (_view == _View.decoded)
            _Fields(
              rows: _fieldsOf(selected),
              limit: _fieldRows,
              tradeTime: selected.lastTradeTimeMillis,
            )
          else
            _Hex(lines: _hexOf(selected)),
        ],
      ],
    );
  }

  static String _statusText(SahiFeedStatus status) => switch (status) {
    SahiFeedStatus.live => 'live',
    SahiFeedStatus.connecting => 'connecting',
    SahiFeedStatus.failed => 'no feed',
    SahiFeedStatus.idle => 'paused',
  };

  /// Proto3 JSON as `path: value` rows; repeated messages keep their index.
  static List<(String, String)> _flatten(Object? json) {
    final out = <(String, String)>[];
    void walk(String path, Object? v) {
      if (v is Map) {
        for (final e in v.entries) {
          walk(path.isEmpty ? '${e.key}' : '$path.${e.key}', e.value);
        }
      } else if (v is List) {
        if (v.isEmpty) out.add((path, '[]'));
        for (var i = 0; i < v.length; i++) {
          walk('$path[$i]', v[i]);
        }
      } else {
        out.add((path, '$v'));
      }
    }

    // The header already names the payload; drop its wrapper key.
    walk('', json is Map && json.length == 1 ? json.values.single : json);
    return out;
  }
}

class _Counters extends StatelessWidget {
  const _Counters({required this.cells, this.alert});

  final List<(String, String)> cells;
  final int? alert;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: ColoredBox(
        color: Bench.rule,
        child: Row(
          children: [
            for (var i = 0; i < cells.length; i++) ...[
              if (i > 0) const SizedBox(width: 1),
              Expanded(
                child: Container(
                  color: Bench.surface,
                  padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(cells[i].$1, style: Bench.label(11.5), maxLines: 1),
                      const SizedBox(height: 3),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(
                          cells[i].$2,
                          style: Bench.label(
                            15,
                            weight: 600,
                            color: i == alert ? Bench.down : Bench.text,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _PauseButton extends StatelessWidget {
  const _PauseButton({required this.paused, required this.onTap});

  final bool paused;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: paused ? 'Resume sampling' : 'Pause sampling',
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: Bench.raised,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                paused ? Icons.play_arrow_rounded : Icons.pause_rounded,
                size: 15,
                color: Bench.dim,
              ),
              const SizedBox(width: 3),
              Text(
                paused ? 'Resume' : 'Pause',
                style: Bench.label(12, color: Bench.dim, weight: 600),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SearchField extends StatelessWidget {
  const _SearchField({required this.controller});

  final TextEditingController controller;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 36,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: Bench.raised,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          const Icon(Icons.search_rounded, size: 17, color: Bench.faint),
          const SizedBox(width: 6),
          Expanded(
            child: Material(
              type: MaterialType.transparency,
              child: TextField(
                controller: controller,
                textCapitalization: TextCapitalization.characters,
                autocorrect: false,
                style: Bench.label(13.5, color: Bench.text),
                cursorColor: Bench.text,
                cursorWidth: 1,
                decoration: InputDecoration.collapsed(
                  hintText: 'Filter by instrument',
                  hintStyle: Bench.label(13.5, color: Bench.faint),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _TypeChips extends StatelessWidget {
  const _TypeChips({
    required this.types,
    required this.selected,
    required this.counts,
    required this.total,
    required this.onSelect,
  });

  final List<String> types;
  final String? selected;
  final Map<String, int> counts;
  final int total;
  final ValueChanged<String?> onSelect;

  @override
  Widget build(BuildContext context) {
    Widget chip(String? type) {
      final on = type == selected;
      final share = type == null || total == 0
          ? ''
          : ' ${((counts[type] ?? 0) * 100 / total).round()}%';
      final name = type == null
          ? 'All'
          : type == 'ltp'
          ? 'LTP'
          : '${type[0].toUpperCase()}${type.substring(1)}';
      return Semantics(
        button: true,
        selected: on,
        label: name,
        excludeSemantics: true,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => onSelect(type),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
            decoration: BoxDecoration(
              color: on ? Bench.text : Bench.raised,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Text(
              '$name$share',
              style: Bench.label(
                12.5,
                weight: 600,
                color: on ? Bench.bg : Bench.dim,
              ),
            ),
          ),
        ),
      );
    }

    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [chip(null), for (final t in types) chip(t)],
    );
  }
}

Color _typeColor(String type) => switch (type) {
  'depth' => const Color(0xFFB9A4FF),
  'quote' => const Color(0xFF7CB0FF),
  'ltp' => Bench.dim,
  _ => Bench.down,
};

/// Sampled frames, newest first.
///
/// Painted, not built: rows change on every sample, so all of them are
/// drawn by one painter, numbers from a [GlyphAtlas] and words from
/// [TextCache], with no widget rebuilds or text layout per row.
class _StreamTable extends StatelessWidget {
  const _StreamTable({
    required this.rows,
    required this.selected,
    required this.symbol,
    required this.onSelect,
  });

  final List<SahiFrameEntry> rows;
  final SahiFrameEntry? selected;
  final String Function(int? id) symbol;
  final ValueChanged<SahiFrameEntry> onSelect;

  static const double rowHeight = 30;

  @override
  Widget build(BuildContext context) {
    final head = Bench.label(11.5, color: Bench.faint);
    return Column(
      children: [
        Row(
          children: [
            SizedBox(width: 48, child: Text('#', style: head)),
            SizedBox(width: 62, child: Text('Type', style: head)),
            Expanded(child: Text('Instrument', style: head)),
            SizedBox(
              width: 44,
              child: Text('Bytes', style: head, textAlign: TextAlign.right),
            ),
          ],
        ),
        SizedBox(
          width: double.infinity,
          height: rows.length * rowHeight,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (d) {
              final i = d.localPosition.dy ~/ rowHeight;
              if (i >= 0 && i < rows.length) onSelect(rows[i]);
            },
            child: CustomPaint(
              painter: _StreamPainter(
                rows,
                selected,
                symbol,
                onSelect,
                MediaQuery.devicePixelRatioOf(context),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _StreamPainter extends CustomPainter {
  _StreamPainter(
    this.rows,
    this.selected,
    this.symbol,
    this.onSelect,
    this.dpr,
  );

  final List<SahiFrameEntry> rows;
  final SahiFrameEntry? selected;
  final String Function(int? id) symbol;
  final ValueChanged<SahiFrameEntry> onSelect;
  final double dpr;

  static final Paint _rule = Paint()..color = Bench.rule;
  static final Paint _edge = Paint()..color = Bench.highlight;
  static final Paint _fill = Paint()
    ..color = Bench.highlight.withValues(alpha: .08);
  static final Paint _badge = Paint();

  // Columns: 2 px edge and 4 px padding, then #, type, instrument, bytes.
  static const double _seqX = 6;
  static const double _typeX = _seqX + 44;
  static const double _symbolX = _typeX + 62;
  static const double _bytesWidth = 44;

  @override
  void paint(Canvas canvas, Size size) {
    final seq = GlyphAtlas.of(Bench.label(12.5), dpr);
    final bytes = GlyphAtlas.of(Bench.label(13), dpr);
    final symbolStyle = Bench.label(13, color: Bench.text);
    final symbolWidth = math.max(0.0, size.width - _symbolX - _bytesWidth);
    const h = _StreamTable.rowHeight;

    for (var i = 0; i < rows.length; i++) {
      final e = rows[i];
      final top = i * h;
      // Below the 1 px rule, centred in the rest of the row.
      double centre(double height) => top + 1 + (h - 1 - height) / 2;

      if (identical(e, selected)) {
        canvas
          ..drawRect(Rect.fromLTWH(0, top, size.width, h), _fill)
          ..drawRect(Rect.fromLTWH(0, top, 2, h), _edge);
      }
      canvas.drawRect(Rect.fromLTWH(0, top, size.width, 1), _rule);

      seq.add('${e.seq}', _seqX, centre(seq.height), Bench.dim);

      final color = _typeColor(e.typeName);
      final type = TextCache.of(
        e.typeName.toUpperCase(),
        Bench.label(10.5, weight: 700, color: color),
        maxWidth: 62 - 12,
      );
      final badgeTop = centre(type.height + 4);
      _badge.color = color.withValues(alpha: .14);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(_typeX, badgeTop, type.width + 12, type.height + 4),
          const Radius.circular(4),
        ),
        _badge,
      );
      type.paint(canvas, Offset(_typeX + 6, badgeTop + 2));

      final name = TextCache.of(
        symbol(e.instrumentId),
        symbolStyle,
        maxWidth: symbolWidth,
        ellipsis: true,
      );
      name.paint(canvas, Offset(_symbolX, centre(name.height)));

      bytes.addRight(
        '${e.bytes.length}',
        size.width,
        centre(bytes.height),
        Bench.dim,
      );
    }
    seq.draw(canvas);
    bytes.draw(canvas);
  }

  @override
  SemanticsBuilderCallback get semanticsBuilder =>
      (size) => [
        for (var i = 0; i < rows.length; i++)
          CustomPainterSemantics(
            rect: Rect.fromLTWH(
              0,
              i * _StreamTable.rowHeight,
              size.width,
              _StreamTable.rowHeight,
            ),
            properties: SemanticsProperties(
              label:
                  '${rows[i].seq} ${rows[i].typeName} '
                  '${symbol(rows[i].instrumentId)} ${rows[i].bytes.length}',
              textDirection: TextDirection.ltr,
              selected: identical(rows[i], selected),
              onTap: () => onSelect(rows[i]),
            ),
          ),
      ];

  @override
  bool shouldRepaint(_StreamPainter old) =>
      old.dpr != dpr ||
      !identical(old.selected, selected) ||
      !listEquals(old.rows, rows);

  @override
  bool shouldRebuildSemantics(_StreamPainter old) => shouldRepaint(old);
}

/// Decoded fields as `path  value` rows.
///
/// Painted like [_StreamTable]: with no selection the newest frame is shown,
/// so these rows change on every sample too.
class _Fields extends StatelessWidget {
  const _Fields({
    required this.rows,
    required this.limit,
    required this.tradeTime,
  });

  final List<(String, String)> rows;
  final int limit;
  final int? tradeTime;

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        LayoutBuilder(
          builder: (context, box) {
            final layout = _FieldsLayout.of(rows, limit, box.maxWidth, dpr);
            return SizedBox(
              width: box.maxWidth,
              height: layout.height,
              child: CustomPaint(painter: _FieldsPainter(layout)),
            );
          },
        ),
        if (rows.length > limit)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              '${rows.length - limit} more fields; switch to Hex for '
              'the whole frame.',
              style: Bench.label(12, color: Bench.faint),
            ),
          ),
      ],
    );
  }

  /// Prices are paise; show rupees beside them.
  static String _pretty(String path, String value) {
    final leaf = path.split('.').last.toLowerCase();
    final n = int.tryParse(value);
    if (n != null && (leaf.contains('price') || leaf.startsWith('dpr'))) {
      return '$value  (₹${formatRupees(n)})';
    }
    return value;
  }
}

/// One line of text in a field row: from the atlas when it fits on one
/// line, otherwise laid out once and wrapped like the [Text] it replaces.
typedef _FieldText = ({String text, TextPainter? wrapped, double height});

/// Where each field row goes, worked out once per frame and width.
class _FieldsLayout {
  _FieldsLayout._(
    this.source,
    this.width,
    this.dpr,
    this.rows,
    this.tops,
    this.height,
  );

  static _FieldsLayout? _last;

  static const double _gap = 10;

  // Each row: 1 px rule, 5 px padding above and below.
  static const double _inset = 1 + 5;

  final List<(String, String)> source;
  final double width;
  final double dpr;
  final List<(_FieldText, _FieldText)> rows;
  final List<double> tops;
  final double height;

  static TextStyle get pathStyle => Bench.mono(11, color: Bench.dim);
  static TextStyle get valueStyle => Bench.label(13, color: Bench.text);

  /// Path and value each get half the row less the gap, as an [Expanded]
  /// and a [Flexible] beside a 10 px gap do.
  double get column => math.max(0, (width - _gap) / 2);

  static _FieldsLayout of(
    List<(String, String)> source,
    int limit,
    double width,
    double dpr,
  ) {
    final last = _last;
    if (last != null &&
        identical(last.source, source) &&
        last.width == width &&
        last.dpr == dpr) {
      return last;
    }
    final column = math.max(0.0, (width - _gap) / 2);
    _FieldText fit(String text, TextStyle style, TextAlign align) {
      final atlas = GlyphAtlas.of(style, dpr);
      if (atlas.covers(text) && atlas.measure(text) <= column) {
        return (text: text, wrapped: null, height: atlas.height);
      }
      final p = TextCache.of(text, style, maxWidth: column, align: align);
      return (text: text, wrapped: p, height: p.height);
    }

    final rows = <(_FieldText, _FieldText)>[];
    final tops = <double>[];
    var y = 0.0;
    for (final (path, value) in source.take(limit)) {
      final p = fit(path, pathStyle, TextAlign.left);
      final v = fit(_Fields._pretty(path, value), valueStyle, TextAlign.right);
      rows.add((p, v));
      tops.add(y);
      y += _inset + math.max(p.height, v.height) + 5;
    }
    return _last = _FieldsLayout._(source, width, dpr, rows, tops, y);
  }
}

class _FieldsPainter extends CustomPainter {
  _FieldsPainter(this.layout);

  final _FieldsLayout layout;

  static final Paint _rule = Paint()..color = Bench.rule;

  @override
  void paint(Canvas canvas, Size size) {
    final paths = GlyphAtlas.of(_FieldsLayout.pathStyle, layout.dpr);
    final values = GlyphAtlas.of(_FieldsLayout.valueStyle, layout.dpr);
    final valueX = layout.column + _FieldsLayout._gap;
    for (var i = 0; i < layout.rows.length; i++) {
      final (path, value) = layout.rows[i];
      final top = layout.tops[i];
      final y = top + _FieldsLayout._inset;
      canvas.drawRect(Rect.fromLTWH(0, top, size.width, 1), _rule);
      if (path.wrapped case final p?) {
        p.paint(canvas, Offset(0, y));
      } else {
        paths.add(path.text, 0, y, Bench.dim);
      }
      if (value.wrapped case final p?) {
        p.paint(canvas, Offset(valueX, y));
      } else {
        values.add(value.text, valueX, y, Bench.text);
      }
    }
    paths.draw(canvas);
    values.draw(canvas);
  }

  @override
  SemanticsBuilderCallback get semanticsBuilder =>
      (size) => [
        for (var i = 0; i < layout.rows.length; i++)
          CustomPainterSemantics(
            rect: Rect.fromLTWH(
              0,
              layout.tops[i],
              size.width,
              (i + 1 < layout.tops.length
                      ? layout.tops[i + 1]
                      : layout.height) -
                  layout.tops[i],
            ),
            properties: SemanticsProperties(
              label: '${layout.rows[i].$1.text} ${layout.rows[i].$2.text}',
              textDirection: TextDirection.ltr,
            ),
          ),
      ];

  @override
  bool shouldRepaint(_FieldsPainter old) => !identical(old.layout, layout);

  @override
  bool shouldRebuildSemantics(_FieldsPainter old) => shouldRepaint(old);
}

/// The whole frame as a hex dump, painted from a monospaced [GlyphAtlas].
class _Hex extends StatelessWidget {
  const _Hex({required this.lines});

  final List<String> lines;

  static TextStyle get _style => Bench.mono(10.5, color: Bench.dim);

  @override
  Widget build(BuildContext context) {
    final atlas = GlyphAtlas.of(_style, MediaQuery.devicePixelRatioOf(context));
    var width = 0.0;
    for (final line in lines) {
      width = math.max(width, atlas.measure(line));
    }
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Bench.surface,
        borderRadius: BorderRadius.circular(8),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: CustomPaint(
          size: Size(width, lines.length * atlas.height),
          painter: _HexPainter(lines, atlas),
        ),
      ),
    );
  }
}

class _HexPainter extends CustomPainter {
  _HexPainter(this.lines, this.atlas);

  final List<String> lines;
  final GlyphAtlas atlas;

  @override
  void paint(Canvas canvas, Size size) {
    for (var i = 0; i < lines.length; i++) {
      atlas.add(lines[i], 0, i * atlas.height, Bench.dim);
    }
    atlas.draw(canvas);
  }

  @override
  SemanticsBuilderCallback get semanticsBuilder =>
      (size) => [
        CustomPainterSemantics(
          rect: Offset.zero & size,
          properties: SemanticsProperties(
            label: lines.join('\n'),
            textDirection: TextDirection.ltr,
          ),
        ),
      ];

  @override
  bool shouldRepaint(_HexPainter old) =>
      !identical(old.lines, lines) || !identical(old.atlas, atlas);

  @override
  bool shouldRebuildSemantics(_HexPainter old) => shouldRepaint(old);
}
