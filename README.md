# Market Stream Benchmark

A Flutter trading app that measures how a **Rust** engine and a **Dart** engine
handle a real-time Protobuf market feed on a real phone. Both engines read the
same feed, shaped like an Indian broker's; the app shows what each one costs.

What is compared is **library plus language**: Dart's `package:protobuf`
against Rust's `prost`, each with the same coalescing logic.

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
  worker is the same code.
- The UI applies at most one delta per frame to the store.

## Screens

- **Engines:** switch between Dart and Rust and watch their cost live: worker
  time per tick, throughput, decode time, tick age, CPU and memory.
- **Market:** the feed as a trading screen: index tape, candles, order book,
  watchlist and last trades.
- **Feed:** the raw frames as they arrive, filterable by type and instrument;
  tap one to see it decoded or as hex. Sampled at up to 20 frames a second,
  only while the screen is open.
- **Benchmark:** runs both engines on the same feed, alternating, and shows the
  medians, Rust's change against Dart, the decode distribution and every run.

## Requirements

- Flutter
- [rustup](https://rustup.rs). The pinned toolchain (`rust/rust-toolchain.toml`)
  and its iOS and Android targets install on the first build.
- A **physical** phone. Simulators don't represent real phone performance.
- Android: USB debugging on, phone connected by USB.
- iPhone: Xcode and signing set up (open `ios/Runner.xcworkspace`, pick your
  team under *Signing & Capabilities*). Use a USB cable, or the same Wi-Fi as
  your computer.

## Run the benchmark

```bash
flutter pub get
flutter devices
dart run tool/bench.dart -d <device-id>
```

Take `<device-id>` from the `flutter devices` output. This starts the feed
server, builds the app in profile mode, runs both engines and writes:

```
results/<date>_<device>_rust-vs-dart/
  REPORT.md          readable report
  raw.jsonl          what the app measured, one line per run
  environment.json   device, OS, Flutter version, connection, git commit
```

| Option | |
|---|---|
| `--load heavy\|normal` | 1,000 instruments (default) or 100 |
| `--rounds <n>`, `--duration <s>` | Default 4 rounds × 20 s per engine; rounds must be even |
| `--quick` | 1 round of 10 s, a smoke test |
| `--notes "..."` | Recorded in the report, e.g. battery or thermal state |
| `--host <ip>` | Address the phone uses to reach your computer |

`dart run tool/bench.dart --help` lists everything. For comparable numbers keep
the phone plugged in and cool, close other apps and don't touch it during the
run.

## Run the app by hand

Start the feed server and leave it running:

```bash
dart run tool/feed_server.dart
```

iPhone: in a second terminal, pass every address of your computer. The app
uses the first one it can reach, over USB or Wi-Fi:

```bash
flutter run --profile --dart-define=SERVER_HOST=$(ifconfig | awk '/inet /{print $2}' | paste -sd, -)
```

Android over USB: forward the port and keep the default host:

```bash
adb reverse tcp:8080 tcp:8080
flutter run --profile
```

If `flutter run` stays on *Installing and launching* over Wi-Fi, the app is
still running. Allow *Local Network* for the app in the iPhone's Settings, or
use a USB cable.

## Tests

```bash
dart analyze
flutter test
cd rust && cargo test
```

They check that both engines emit identical deltas and handle errors the same
way, that the bundled Rust library matches the bindings, the feed generator,
the store and the screens.

## Project layout

```
rust/                     Rust engine: prost messages (src/proto.rs), FFI (src/lib.rs)
hook/build.dart           builds rust/ into the app (native_toolchain_rust)
proto/                    message schema
lib/
  app/                    shell, theme, shared widgets, server settings
  features/sahi/data/     feed worker, Dart and Rust engines, FFI bindings,
                          benchmark runner, runtime probe, frame log
  features/sahi/domain/   instrument universe, store
  features/sahi/presentation/   Engines, Market, Feed and Benchmark screens
tool/
  bench.dart              one-command benchmark runner
  feed_server.dart        standalone feed server
  report.dart             regenerates the reports in results/
test/                     unit and widget tests
```

## Changing the message schema

The Dart code is generated; the Rust messages are declared by hand and must
match the `.proto` field by field.

```bash
protoc --dart_out=lib/generated -Iproto proto/sahi_marketdata.proto
rm lib/generated/*.pbjson.dart
```

Then update `rust/src/proto.rs` to match.
