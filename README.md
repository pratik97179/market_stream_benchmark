# Market Stream Benchmark

How much faster is a **Rust** engine than **Dart** at handling a real-time
market feed inside a Flutter app? Both engines read the same Protobuf feed,
shaped like an Indian broker's, on a real phone.

## Result: Rust needs 3.7× less worker time per tick

iPhone 16 Pro, heavy load (1,000 instruments, ~4,000 messages per second),
5 rounds × 20 s per engine, medians of rounds:

| | Dart | Rust |
|---|---:|---:|
| **Worker time per tick** (decode + coalesce) | 4.59 µs | **1.24 µs** |
| Decode per tick, p95 | 12.0 µs | 2.00 µs |
| Decode per tick, p99 | 34.0 µs | 9.00 µs |
| Worker isolate busy | 1.8 % | 0.5 % |
| Tick age when the UI applies it, median | 6.7 ms | 6.7 ms |

Rust cuts the worker's CPU time to about a quarter. Ticks still reach the UI
equally fast, because the worker was never the bottleneck: both engines hand
the UI one update per frame. On this phone the gain shows up as CPU and
battery, not smoothness.

What is compared is **library plus language**: Dart's `package:protobuf`
against Rust's `prost`, each with the same coalescing logic. It is one run on
one phone; Android is not measured yet. The full report is in
[results/](results/2026-12-16T00-11_iphone-16-pro_rust-vs-dart/REPORT.md).

### Earlier finding: JSON vs Protobuf

Before the Rust work, this project measured the data format.
Protobuf used 84 % less data and 39–55 % less decoding CPU than JSON, but moved
the frame rate by only 1–2 fps; how the app was built mattered far more. See
[FINDINGS.md](FINDINGS.md).

## How it works

```
feed server ──WebSocket──▶ worker isolate ──one delta per frame──▶ UI isolate
 (your computer)            Dart or Rust engine:                    store, screens
                            decode, keep newest tick per instrument
```

- **Dart engine:** `package:protobuf` decodes, Dart coalesces.
- **Rust engine:** the worker copies each frame into native memory; Rust decodes
  it with `prost` and coalesces, called through FFI.
- Both emit the identical delta (one `Int64List`), so everything after the
  worker is the same code. A test checks the two engines produce identical
  deltas for the same feed.

The app has three screens: **Live** (switch between the Dart and Rust engines
and watch their cost as the feed streams),
**Market** (the feed as a trading screen: price, chart, order book) and
**Race** (times both engines on the same feed, alternating).

## Reproducing

### What you need

- Flutter (my runs used **3.47.9**)
- [rustup](https://rustup.rs). The pinned toolchain (`rust/rust-toolchain.toml`)
  and its iOS and Android targets install on the first build.
- A **physical** phone. Simulators don't represent real phone performance.
- Android: USB debugging on, phone connected by USB.
- iPhone: Xcode, signing set up (open `ios/Runner.xcworkspace`, pick your team
  under *Signing & Capabilities*), phone on the same Wi-Fi as your computer.
  A USB cable is more reliable than wireless debugging.

### Run it

```bash
git clone https://github.com/pratik97179/market_stream_benchmark.git
cd market_stream_benchmark
flutter pub get
flutter devices                      # find your phone's id
dart run tool/bench.dart -d <device-id>
```

This starts the feed server on your computer, builds the app in profile mode,
runs the race, and writes:

```
results/<date>_<device>_rust-vs-dart/
  REPORT.md          readable report
  raw.jsonl          what the app measured, one line per run
  environment.json   device, OS, Flutter version, connection, git commit
```

| Option | |
|---|---|
| `--load heavy\|normal` | 1,000 instruments (default) or 100 |
| `--rounds <n>`, `--duration <s>` | Default 5 rounds × 20 s per engine |
| `--quick` | 1 round of 10 s. A smoke test, not a result to publish |
| `--notes "..."` | Recorded in the report, e.g. battery or thermal state |
| `--host <ip>` | Address the phone uses to reach your computer |

`dart run tool/bench.dart --help` lists everything.

**For results you can compare:** keep the phone plugged in and cool, close other
apps, leave the screen on and don't touch it during the run.

### Running by hand

```bash
dart run tool/feed_server.dart
flutter run --profile --dart-define=SERVER_HOST=<your computer's IP>
```

Open **Race** and tap *Start race*. For Android on USB, run
`adb reverse tcp:8080 tcp:8080` and keep the default host (`127.0.0.1`).

## Project layout

```
rust/                     Rust engine: prost messages (src/proto.rs), FFI (src/lib.rs)
hook/build.dart           builds rust/ into the app (native_toolchain_rust)
proto/                    message schema (Sahi-shaped)
lib/
  app/                    shell, theme, server settings
  features/sahi/data/     feed worker, Dart and Rust engines, FFI bindings, race
  features/sahi/domain/   instrument universe, store
  features/sahi/presentation/   Live, Market and Race screens
tool/
  bench.dart              one-command race runner
  feed_server.dart        standalone feed server
  report.dart             regenerates reports and the results index
results/                  recorded runs (see results/README.md)
test/                     unit and widget tests
```

## Tests

```bash
flutter test
```

They check that the Rust and Dart engines emit identical deltas and handle
errors the same way, that the bundled Rust library matches the bindings, the
feed generator, the store, and the app's screens.

## Changing the message schema

The Dart code is generated; the Rust messages are declared by hand and must
match the `.proto` field by field.

```bash
protoc --dart_out=lib/generated -Iproto proto/sahi_marketdata.proto
rm lib/generated/*.pbjson.dart   # descriptor constants; the app doesn't use them
```

Then update `rust/src/proto.rs` to match.
