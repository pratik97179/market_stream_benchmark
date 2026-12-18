import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../app/bench_theme.dart';
import '../../../app/bench_widgets.dart';
import '../data/sahi_engine.dart';
import '../data/sahi_feed_worker.dart' show sahiInspectMaxFramesPerSecond;
import '../data/sahi_frame_log.dart';
import '../data/sahi_live_feed.dart';
import '../data/sahi_market_controller.dart' show SahiLoad;
import '../domain/sahi_universe.dart';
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

  // Built once, so the builders below keep one subscription each.
  late final Listenable _results = Listenable.merge([
    widget.feed.frames,
    _search,
  ]);

  bool _visible = false;
  bool _paused = false;
  String? _type;
  SahiFrameEntry? _selected;
  _View _view = _View.decoded;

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

  bool _matches(SahiFrameEntry e) {
    if (_type != null && e.typeName != _type) return false;
    final q = _search.text.trim().toUpperCase();
    return q.isEmpty || _symbol(e.instrumentId).contains(q);
  }

  /// Sampled frames that pass the type filter and search, newest first.
  List<SahiFrameEntry> _shown() {
    final entries = widget.feed.frames.entries;
    return [
      for (var i = entries.length - 1; i >= 0; i--)
        if (_matches(entries[i])) entries[i],
    ];
  }

  /// The tapped frame while it is still sampled, else the newest shown.
  SahiFrameEntry? _selectedIn(List<SahiFrameEntry> shown) {
    final picked = _selected;
    if (picked != null && widget.feed.frames.entries.contains(picked)) {
      return picked;
    }
    return shown.isEmpty ? null : shown.first;
  }

  bool get _live => widget.feed.status == SahiFeedStatus.live && !widget.racing;

  @override
  Widget build(BuildContext context) {
    final feed = widget.feed;
    // Connection and engine changes rebuild the status lines, sampled
    // frames the chips and table, search the table and details. The rest
    // is built only with this screen's own setState.
    Widget onFeed(WidgetBuilder builder) => ListenableBuilder(
      listenable: feed,
      builder: (context, _) => builder(context),
    );

    return ListView(
      padding: const EdgeInsets.only(top: 12, bottom: 24),
      children: [
        Row(
          children: [
            Text('Feed', style: Bench.heading(20)),
            const SizedBox(width: 10),
            Expanded(
              child: onFeed((context) {
                final since = feed.controller.connectedAt;
                final live = _live;
                return Text(
                  live && since != null
                      ? 'live ${Fmt.clock(DateTime.now().difference(since))}'
                      : _statusText(feed.status),
                  style: Bench.label(13, color: live ? Bench.up : Bench.faint),
                  overflow: TextOverflow.ellipsis,
                );
              }),
            ),
            SizedBox(
              width: 132,
              child: onFeed(
                (context) => Segmented<SahiEngineKind>(
                  values: SahiEngineKind.values,
                  selected: feed.engine,
                  enabled: !widget.racing,
                  colorOf: Bench.of,
                  label: (e) => e == SahiEngineKind.dart ? 'Dart' : 'Rust',
                  onSelect: feed.select,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        onFeed((context) {
          final controller = feed.controller;
          final scenario = SahiScenario.forLoad(
            (controller.load ?? SahiLoad.normal).name,
          );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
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
            ],
          );
        }),
        const SizedBox(height: 14),
        onFeed((context) {
          final s = feed.latest;
          return _Counters(
            cells: [
              ('Ticks/s', s == null ? '–' : Fmt.count(s.ticksPerSecond)),
              ('Payload/s', s == null ? '–' : Fmt.bytes(s.bytesPerSecond)),
              ('Ticks', Fmt.count(feed.totalTicks)),
              ('Errors', '${feed.decodeErrors}'),
            ],
            alert: feed.decodeErrors > 0 ? 3 : null,
          );
        }),
        const SizedBox(height: 22),
        SectionHeader(
          'Stream',
          trailing: _PauseButton(paused: _paused, onTap: _togglePause),
        ),
        _SearchField(controller: _search),
        const SizedBox(height: 10),
        ListenableBuilder(
          listenable: feed.frames,
          builder: (context, _) => _TypeChips(
            types: _types,
            selected: _type,
            counts: feed.frames.typeCounts,
            total: feed.frames.sampled,
            onSelect: (t) => setState(() {
              _type = t;
              _selected = null;
            }),
          ),
        ),
        const SizedBox(height: 10),
        ListenableBuilder(
          listenable: _results,
          builder: (context, _) {
            final shown = _shown();
            if (shown.isEmpty) {
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: onFeed(
                  (context) => Text(
                    _paused
                        ? 'Sampling paused.'
                        : _live
                        ? 'Waiting for sampled frames.'
                        : 'Frames appear once the feed is live.',
                    style: Bench.label(13, color: Bench.faint),
                  ),
                ),
              );
            }
            return _StreamTable(
              rows: shown.take(_streamRows).toList(),
              selected: _selectedIn(shown),
              symbol: _symbol,
              onSelect: (e) => setState(() => _selected = e),
            );
          },
        ),
        const SizedBox(height: 6),
        Text(
          'Up to $sahiInspectMaxFramesPerSecond frames a second are '
          'sampled while this screen is open, then decoded again here '
          'for display. The engine path is unchanged.',
          style: Bench.label(12, color: Bench.faint),
        ),
        ListenableBuilder(
          listenable: _results,
          builder: (context, _) {
            final selected = _selectedIn(_shown());
            if (selected == null) return const SizedBox.shrink();
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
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
                    rows: _flatten(selected.decoded),
                    limit: _fieldRows,
                    tradeTime: selected.lastTradeTimeMillis,
                  )
                else
                  _Hex(text: selected.hexDump),
              ],
            );
          },
        ),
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
        for (final e in rows)
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => onSelect(e),
            child: Container(
              height: 30,
              decoration: BoxDecoration(
                color: identical(e, selected)
                    ? Bench.highlight.withValues(alpha: .08)
                    : null,
                border: Border(
                  top: const BorderSide(color: Bench.rule),
                  left: BorderSide(
                    width: 2,
                    color: identical(e, selected)
                        ? Bench.highlight
                        : Colors.transparent,
                  ),
                ),
              ),
              padding: const EdgeInsets.only(left: 4),
              child: Row(
                children: [
                  SizedBox(
                    width: 44,
                    child: Text('${e.seq}', style: Bench.label(12.5)),
                  ),
                  SizedBox(
                    width: 62,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: _typeColor(e.typeName).withValues(alpha: .14),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          e.typeName.toUpperCase(),
                          style: Bench.label(
                            10.5,
                            weight: 700,
                            color: _typeColor(e.typeName),
                          ),
                        ),
                      ),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      symbol(e.instrumentId),
                      style: Bench.label(13, color: Bench.text),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  SizedBox(
                    width: 44,
                    child: Text(
                      '${e.bytes.length}',
                      style: Bench.label(13),
                      textAlign: TextAlign.right,
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

/// Decoded fields as `path  value` rows.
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
    final shown = rows.take(limit).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final (path, value) in shown)
          Container(
            padding: const EdgeInsets.symmetric(vertical: 5),
            decoration: const BoxDecoration(
              border: Border(top: BorderSide(color: Bench.rule)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(path, style: Bench.mono(11, color: Bench.dim)),
                ),
                const SizedBox(width: 10),
                Flexible(
                  child: Text(
                    _pretty(path, value),
                    style: Bench.label(13, color: Bench.text),
                    textAlign: TextAlign.right,
                  ),
                ),
              ],
            ),
          ),
        if (rows.length > shown.length)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              '${rows.length - shown.length} more fields; switch to Hex for '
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

class _Hex extends StatelessWidget {
  const _Hex({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Bench.surface,
        borderRadius: BorderRadius.circular(8),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Text(text, style: Bench.mono(10.5, color: Bench.dim)),
      ),
    );
  }
}
