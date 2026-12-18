import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

/// A Dart vs Rust run folder: `raw.jsonl` lines the app uploaded
/// (`BENCH_SUITE_START`, one `BENCH_RUN` per engine and round) and the
/// `environment.json` the runner recorded.
class RaceData {
  RaceData({
    required this.name,
    required this.environment,
    required this.suiteStart,
    required this.runs,
  });

  final String name;
  final Map<String, dynamic> environment;
  final Map<String, dynamic> suiteStart;
  final List<Map<String, dynamic>> runs;

  static RaceData load(Directory dir) {
    final env = File('${dir.path}/environment.json');
    var suiteStart = <String, dynamic>{};
    final runs = <Map<String, dynamic>>[];
    for (final line in File('${dir.path}/raw.jsonl').readAsLinesSync()) {
      final space = line.indexOf(' ');
      if (space < 0) continue;
      final body = line.substring(space + 1);
      switch (line.substring(0, space)) {
        case 'BENCH_SUITE_START':
          suiteStart = jsonDecode(body) as Map<String, dynamic>;
        case 'BENCH_RUN':
          runs.add(jsonDecode(body) as Map<String, dynamic>);
      }
    }
    return RaceData(
      name: dir.uri.pathSegments.where((s) => s.isNotEmpty).last,
      environment: env.existsSync()
          ? jsonDecode(env.readAsStringSync()) as Map<String, dynamic>
          : const {},
      suiteStart: suiteStart,
      runs: runs,
    );
  }

  String get deviceName {
    final device = environment['device'];
    if (device is Map && device['name'] != null) return '${device['name']}';
    return '${suiteStart['os'] ?? 'unknown device'}';
  }

  List<num> values(String engine, String key) => [
    for (final r in runs)
      if (r['engine'] == engine && r[key] is num) r[key] as num,
  ];

  double? median(String engine, String key) => _median(values(engine, key));

  /// How many times less worker time per tick Rust needs (median of runs).
  double? get rustSpeedup {
    final d = median('dart', 'workerUsPerTick');
    final r = median('rust', 'workerUsPerTick');
    return d == null || r == null || r == 0 ? null : d / r;
  }
}

double? _median(List<num> v) {
  if (v.isEmpty) return null;
  final s = [...v]..sort();
  final mid = s.length ~/ 2;
  return s.length.isOdd ? s[mid].toDouble() : (s[mid - 1] + s[mid]) / 2;
}

class _Metric {
  const _Metric(this.key, this.label, this.format);

  final String key;
  final String label;
  final String Function(double v) format;
}

String _us(double v) => '${v.toStringAsFixed(v < 10 ? 2 : 1)} µs';
String _ms(double v) => '${(v / 1000).toStringAsFixed(1)} ms';

final _metrics = <_Metric>[
  _Metric('workerUsPerTick', 'Worker time per tick (ingest, delta, send)', _us),
  _Metric('decodeAvgUs', 'Decode per tick, average', _us),
  _Metric('decodeP50Us', 'Decode per tick, median', _us),
  _Metric('decodeP95Us', 'Decode per tick, p95', _us),
  _Metric('decodeP99Us', 'Decode per tick, p99', _us),
  _Metric(
    'workerBusyPercent',
    'Worker isolate busy',
    (v) => '${v.toStringAsFixed(1)} %',
  ),
  _Metric('framesPerSecond', 'Frames per second', (v) => v.toStringAsFixed(1)),
  _Metric('ticksPerSecond', 'Ticks per second', (v) => v.toStringAsFixed(0)),
  _Metric('stalenessP50Us', 'Delta age when applied, median', _ms),
  _Metric('stalenessP95Us', 'Delta age when applied, p95', _ms),
  _Metric('applyAvgUs', 'UI apply per delta, average', _us),
];

String renderRaceReport(RaceData data) {
  final env = data.environment;
  final suite = data.suiteStart;
  final device = (env['device'] as Map?) ?? const {};
  final flutter = (env['flutter'] as Map?) ?? const {};
  final out = StringBuffer()
    ..writeln('# Dart vs Rust: ${data.deviceName}')
    ..writeln()
    ..writeln(
      'Both engines run on the feed worker isolate and read the same '
      'Protobuf feed. **Dart** decodes with `package:protobuf` and coalesces '
      'in Dart; **Rust** gets each frame over FFI, decodes with `prost` and '
      'coalesces in Rust. Both hand the UI the same per-frame delta, so '
      'everything after the worker is identical. Results compare library '
      'plus language, not language alone.',
    )
    ..writeln();

  final speedup = data.rustSpeedup;
  if (speedup != null) {
    out
      ..writeln(
        speedup >= 1
            ? '**Rust needs ${speedup.toStringAsFixed(2)}× less worker time '
                  'per tick** (median of rounds).'
            : '**Dart needs ${(1 / speedup).toStringAsFixed(2)}× less worker '
                  'time per tick** (median of rounds).',
      )
      ..writeln();
  }

  out
    ..writeln('| | |')
    ..writeln('|---|---|');
  void row(String label, Object? value) {
    if (value != null) out.writeln('| $label | $value |');
  }

  row('Device', device['name']);
  row('Model', device['model']);
  row('Chip', device['chip']);
  row('OS', device['os'] ?? suite['osVersion']);
  row('CPU cores', suite['cpus']);
  row('Build mode', suite['mode']);
  // The device's own reading of its active mode, when the runner has one,
  // beats the app's: Flutter can report a rate the panel does not run at.
  final refreshRate = device['refreshRate'] ?? suite['refreshRate'];
  row(
    'Display',
    refreshRate == null ? null : '${(refreshRate as num).round()} Hz',
  );
  row('Load', suite['load']);
  row('Market screen pacing', switch (env['pacing']) {
    'fixed' => 'fixed: numbers 5 Hz, chart and book 30 Hz',
    'adaptive' => 'adaptive: numbers 5 Hz, chart and book by frame cost',
    'off' => 'off: every change',
    _ => null,
  });
  row(
    'Rounds',
    suite['rounds'] == null
        ? null
        : '${suite['rounds']} × ${suite['durationSeconds']} s per engine, '
              'order alternating',
  );
  row('Flutter', flutter['version']);
  row('Dart', flutter['dart']);
  row('Date', env['date']);
  row('Git commit', env['gitCommit']);
  row('Command', env['command'] == null ? null : '`${env['command']}`');
  row('Notes', env['notes']);

  out
    ..writeln()
    ..writeln('## Medians of rounds')
    ..writeln()
    ..writeln('| | Dart | Rust |')
    ..writeln('|---|---:|---:|');
  for (final m in _metrics) {
    final d = data.median('dart', m.key);
    final r = data.median('rust', m.key);
    if (d == null && r == null) continue;
    out.writeln(
      '| ${m.label} | ${d == null ? '–' : m.format(d)} '
      '| ${r == null ? '–' : m.format(r)} |',
    );
  }

  out
    ..writeln()
    ..writeln('## Every run')
    ..writeln()
    ..writeln(
      '| Round | Engine | Worker / tick | Decode p50 | Ticks/s | Errors |',
    )
    ..writeln('|---:|---|---:|---:|---:|---:|');
  for (final r in data.runs) {
    out.writeln(
      '| ${r['round']} | ${r['engine']} '
      '| ${_us((r['workerUsPerTick'] as num).toDouble())} '
      '| ${_us((r['decodeP50Us'] as num).toDouble())} '
      '| ${(r['ticksPerSecond'] as num).toStringAsFixed(0)} '
      '| ${r['decodeErrors']} |',
    );
  }

  out
    ..writeln()
    ..writeln('## Checks')
    ..writeln();
  for (final check in _checks(data)) {
    out.writeln('- $check');
  }
  out
    ..writeln()
    ..writeln('## What the rows mean')
    ..writeln()
    ..writeln(
      '- **Worker time per tick:** the worker\'s time from a frame\'s bytes '
      'in Dart to state folded in, plus taking each delta (packing it, and '
      'for Rust copying it out of native memory) and sending it to the UI '
      'isolate, divided by ticks. For Rust this includes copying the frame '
      'into native memory and the FFI calls. Each delta\'s take and send '
      'time is counted with that delta, the last one of a run included. '
      'Idle time between messages, WebSocket framing and garbage collection '
      'on other threads are not included. This is the race result.',
    )
    ..writeln(
      '- **Worker isolate busy:** the same worker time over the run, as a '
      'share of wall time.',
    )
    ..writeln(
      '- **Frames per second:** frames the UI drew during the window. The '
      'automatic suite shows the Market screen, so this is the trading UI '
      'drawing the race\'s feed. With ticks arriving all the time the UI '
      'wants every frame, so anything under the display rate is missed frames.',
    )
    ..writeln(
      '- **Decode per tick:** bytes to a decoded message. For Rust this also '
      'covers copying the frame into native memory and the FFI calls, which '
      'Dart does not need. Timer resolution is 1 µs, so medians of very fast '
      'decodes round to 0 or 1.',
    )
    ..writeln(
      '- **Delta age when applied:** for each delta, the age of its oldest '
      'tick when the UI applies it, from the frame arriving on the worker. '
      'One delta is pulled per displayed frame, so this mostly measures '
      'frame pacing, not the engine.',
    );
  return out.toString();
}

List<String> _checks(RaceData data) {
  final checks = <String>[];
  final errors = data.runs.fold<num>(
    0,
    (sum, r) => sum + ((r['decodeErrors'] as num?) ?? 0),
  );
  checks.add(
    errors == 0
        ? 'No decode errors in ${data.runs.length} runs.'
        : '**$errors decode errors.** The run is not valid.',
  );
  final streamErrors = data.runs.fold<num>(
    0,
    (sum, r) => sum + ((r['streamErrors'] as num?) ?? 0),
  );
  if (streamErrors > 0) {
    checks.add(
      '**The server sent $streamErrors error messages.** The run is not '
      'valid.',
    );
  }
  final expected = 2 * ((data.suiteStart['rounds'] as num?) ?? 0);
  if (data.runs.length < expected) {
    checks.add(
      '**Only ${data.runs.length} of $expected runs completed.** The suite '
      'was stopped early.',
    );
  }
  for (final engine in ['dart', 'rust']) {
    final v = data.values(engine, 'workerUsPerTick');
    if (v.length < 2) continue;
    final low = v.reduce(math.min).toDouble();
    final high = v.reduce(math.max).toDouble();
    if (high > 1.5 * low) {
      checks.add(
        '$engine: worker time per tick ranged ${_us(low)}–${_us(high)} '
        'across rounds, likely thermal throttling. Engines alternate order, '
        'so both are affected.',
      );
    }
  }
  return checks;
}

String renderRaceConsole(RaceData data) {
  final out = StringBuffer()
    ..writeln('Medians of ${data.runs.length ~/ 2} rounds')
    ..writeln('${''.padRight(44)}${'Dart'.padLeft(12)}${'Rust'.padLeft(12)}');
  for (final m in _metrics.take(7)) {
    final d = data.median('dart', m.key);
    final r = data.median('rust', m.key);
    if (d == null || r == null) continue;
    out.writeln(
      '${m.label.padRight(44)}${m.format(d).padLeft(12)}'
      '${m.format(r).padLeft(12)}',
    );
  }
  final s = data.rustSpeedup;
  if (s != null) {
    out.writeln(
      'Rust speed-up (Dart ÷ Rust worker time per tick): '
      '${s.toStringAsFixed(2)}×',
    );
  }
  return out.toString();
}

/// Index section for Dart vs Rust runs.
String renderRaceIndex(List<RaceData> runs) {
  if (runs.isEmpty) return '';
  final out = StringBuffer()
    ..writeln('## Dart vs Rust')
    ..writeln()
    ..writeln(
      '| Run | Device | Load | Worker per tick (Dart / Rust) | Rust speed-up |',
    )
    ..writeln('|---|---|---|---|---|');
  for (final data in runs) {
    final d = data.median('dart', 'workerUsPerTick');
    final r = data.median('rust', 'workerUsPerTick');
    final s = data.rustSpeedup;
    out.writeln(
      '| [${data.name}](${data.name}/REPORT.md) | ${data.deviceName} '
      '| ${data.suiteStart['load'] ?? '–'} '
      '| ${d == null || r == null ? '–' : '${_us(d)} / ${_us(r)}'} '
      '| ${s == null ? '–' : '${s.toStringAsFixed(2)}×'} |',
    );
  }
  return out.toString();
}

/// Run folders under [resultsDir], oldest first.
List<Directory> runFolders(Directory resultsDir) =>
    resultsDir
        .listSync()
        .whereType<Directory>()
        .where((d) => File('${d.path}/raw.jsonl').existsSync())
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));

/// Regenerates every report under [resultsDir] and its README index.
void writeReports(Directory resultsDir, {List<Directory>? only}) {
  for (final folder in only ?? runFolders(resultsDir)) {
    File('${folder.path}/REPORT.md')
        .writeAsStringSync(renderRaceReport(RaceData.load(folder)));
  }
  if (!resultsDir.existsSync()) return;
  final races = [for (final f in runFolders(resultsDir)) RaceData.load(f)];
  File('${resultsDir.path}/README.md').writeAsStringSync(
    '# Benchmark runs\n\n'
    'One folder per run: `REPORT.md` (readable), `raw.jsonl` (what the app '
    'measured) and `environment.json` (device, Flutter version, command). '
    'Regenerate the reports and this table with `dart run tool/report.dart`.'
    '\n\n${renderRaceIndex(races)}',
  );
}
