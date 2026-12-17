import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

import 'sahi_engine.dart';

/// One probe window of the whole app process.
class RuntimeSample {
  const RuntimeSample({
    required this.engine,
    required this.rssBytes,
    required this.cpuPercent,
    required this.frames,
    required this.buildP50Micros,
    required this.buildP95Micros,
    required this.rasterP50Micros,
    required this.rasterP95Micros,
    required this.seconds,
  });

  /// Engine reading the feed during this window; null when none was.
  final SahiEngineKind? engine;

  /// Resident set size of the process: Dart heaps plus native memory,
  /// the Rust engine's included.
  final int rssBytes;

  /// Process CPU time (user + system) over wall time, all threads.
  /// 100 is one core. Null where the platform gives no reading.
  final double? cpuPercent;

  /// Frames the engine rendered in this window.
  final int frames;
  final int buildP50Micros;
  final int buildP95Micros;
  final int rasterP50Micros;
  final int rasterP95Micros;
  final double seconds;

  double get framesPerSecond => seconds == 0 ? 0 : frames / seconds;
}

/// Samples process memory, process CPU and frame timings once per
/// [window]. Reads only what the OS and the Flutter engine report; nothing
/// is estimated.
class RuntimeProbe extends ChangeNotifier {
  RuntimeProbe({required this.engineOf});

  /// Which engine reads the feed right now, for tagging samples.
  final SahiEngineKind? Function() engineOf;

  static const Duration window = Duration(seconds: 1);

  /// Samples kept: ten minutes, enough for a 5-round race of 20 s runs.
  static const int historyLength = 600;

  final List<RuntimeSample> _history = [];
  final List<FrameTiming> _timings = [];
  final Stopwatch _wall = Stopwatch();
  Timer? _timer;
  int? _cpuMicros;

  // Engine when the window opened, and whether it changed since.
  SahiEngineKind? _windowEngine;
  bool _engineChanged = false;

  /// Oldest first.
  List<RuntimeSample> get history => _history;
  RuntimeSample? get latest => _history.isEmpty ? null : _history.last;

  bool get running => _timer != null;

  void start() {
    if (_timer != null) return;
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
    _cpuMicros = processCpuMicros();
    _windowEngine = engineOf();
    _engineChanged = false;
    _wall
      ..reset()
      ..start();
    _timer = Timer.periodic(window, (_) => _sample());
  }

  void stop() {
    if (_timer == null) return;
    _timer!.cancel();
    _timer = null;
    _wall.stop();
    SchedulerBinding.instance.removeTimingsCallback(_onTimings);
    _timings.clear();
  }

  void _onTimings(List<FrameTiming> timings) => _timings.addAll(timings);

  /// Call whenever [engineOf] may have changed. A window that saw a change
  /// is not credited to any engine: it mixes two, or a reconnect.
  void checkEngine() {
    if (engineOf() != _windowEngine) _engineChanged = true;
  }

  void _sample() {
    final seconds = _wall.elapsedMicroseconds / 1e6;
    _wall
      ..reset()
      ..start();
    final cpu = processCpuMicros();
    final lastCpu = _cpuMicros;
    _cpuMicros = cpu;

    final build = [for (final t in _timings) t.buildDuration.inMicroseconds]
      ..sort();
    final raster = [for (final t in _timings) t.rasterDuration.inMicroseconds]
      ..sort();
    _timings.clear();

    final engine = engineOf();
    final steady = !_engineChanged && engine == _windowEngine;
    _windowEngine = engine;
    _engineChanged = false;

    _history.add(
      RuntimeSample(
        engine: steady ? engine : null,
        rssBytes: ProcessInfo.currentRss,
        cpuPercent: cpu == null || lastCpu == null || seconds == 0
            ? null
            : (cpu - lastCpu) / (seconds * 1e4),
        frames: build.length,
        buildP50Micros: percentile(build, 50),
        buildP95Micros: percentile(build, 95),
        rasterP50Micros: percentile(raster, 50),
        rasterP95Micros: percentile(raster, 95),
        seconds: seconds,
      ),
    );
    if (_history.length > historyLength) _history.removeAt(0);
    notifyListeners();
  }

  /// Nearest-rank percentile of sorted [v]; 0 when empty.
  static int percentile(List<int> v, int p) {
    if (v.isEmpty) return 0;
    final rank = (p / 100 * v.length).ceil().clamp(1, v.length);
    return v[rank - 1];
  }

  @override
  void dispose() {
    stop();
    super.dispose();
  }
}

// getrusage(RUSAGE_SELF) through libc. struct rusage starts with ru_utime
// then ru_stime. On 64-bit Darwin, Linux and Android each is 16 bytes:
// tv_sec (int64) then tv_usec (read as its low 32 bits, little-endian).
// On 32-bit Android and Linux each is 8 bytes: tv_sec then tv_usec, int32.
typedef _GetrusageC = Int32 Function(Int32 who, Pointer<Uint8> usage);
typedef _Getrusage = int Function(int who, Pointer<Uint8> usage);
typedef _MallocC = Pointer<Uint8> Function(IntPtr size);
typedef _Malloc = Pointer<Uint8> Function(int size);

final bool _wide = sizeOf<IntPtr>() == 8;

final ({_Getrusage call, Pointer<Uint8> buffer})? _rusage = () {
  final supported = _wide
      ? Platform.isIOS ||
            Platform.isMacOS ||
            Platform.isAndroid ||
            Platform.isLinux
      : Platform.isAndroid || Platform.isLinux;
  if (!supported) return null;
  try {
    final libc = DynamicLibrary.process();
    final call = libc.lookupFunction<_GetrusageC, _Getrusage>('getrusage');
    // struct rusage is at most 144 bytes on these platforms; one buffer,
    // kept for the life of the process.
    final buffer = libc.lookupFunction<_MallocC, _Malloc>('malloc')(256);
    if (buffer == nullptr) return null;
    return (call: call, buffer: buffer);
  } catch (_) {
    return null;
  }
}();

/// CPU time used by this process so far (user + system, all threads), µs.
/// Null where it cannot be read.
int? processCpuMicros() {
  final r = _rusage;
  if (r == null || r.call(0, r.buffer) != 0) return null;
  final b = r.buffer;
  int timeval(int offset) => _wide
      ? (b + offset).cast<Int64>().value * 1000000 +
            (b + offset + 8).cast<Int32>().value
      : (b + offset).cast<Int32>().value * 1000000 +
            (b + offset + 4).cast<Int32>().value;
  return timeval(0) + timeval(_wide ? 16 : 8);
}
