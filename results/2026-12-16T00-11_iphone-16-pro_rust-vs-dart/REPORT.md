# Dart vs Rust: iPhone 16 Pro

Both engines run on the feed worker isolate and read the same Protobuf feed. **Dart** decodes with `package:protobuf` and coalesces in Dart; **Rust** gets each frame over FFI, decodes with `prost` and coalesces in Rust. Both hand the UI the same per-frame delta, so everything after the worker is identical. Results compare library plus language, not language alone.

**Rust needs 3.71× less worker time per tick** (median of rounds).

| | |
|---|---|
| Device | iPhone 16 Pro |
| Model | iPhone17,1 |
| OS | iOS 26.0 23A340 |
| CPU cores | 6 |
| Build mode | profile |
| Load | heavy |
| Rounds | 5 × 20 s per engine, order alternating |
| Flutter | 3.47.9 |
| Dart | 3.13.7 |
| Date | 2026-12-16 |
| Git commit | 71598c6 (with uncommitted changes) |
| Command | `dart run tool/bench.dart -d <device> --variant all` |

## Medians of rounds

| | Dart | Rust |
|---|---:|---:|
| Worker time per tick (decode + coalesce) | 4.59 µs | 1.24 µs |
| Decode per tick, average | 3.38 µs | 0.74 µs |
| Decode per tick, median | 2.00 µs | 0.00 µs |
| Decode per tick, p95 | 12.0 µs | 2.00 µs |
| Decode per tick, p99 | 34.0 µs | 9.00 µs |
| Worker isolate busy | 1.8 % | 0.5 % |
| Ticks per second | 4000 | 4000 |
| Tick age when applied, median | 6.7 ms | 6.7 ms |
| Tick age when applied, p95 | 8.3 ms | 8.3 ms |
| UI apply per delta, average | 23.6 µs | 23.8 µs |

## Every run

| Round | Engine | Worker / tick | Decode p50 | Ticks/s | Errors |
|---:|---|---:|---:|---:|---:|
| 1 | dart | 5.28 µs | 2.00 µs | 3999 | 0 |
| 1 | rust | 1.24 µs | 0.00 µs | 4000 | 0 |
| 2 | rust | 1.17 µs | 0.00 µs | 4001 | 0 |
| 2 | dart | 4.59 µs | 2.00 µs | 4000 | 0 |
| 3 | dart | 4.57 µs | 2.00 µs | 4000 | 0 |
| 3 | rust | 1.31 µs | 0.00 µs | 4000 | 0 |
| 4 | rust | 1.34 µs | 0.00 µs | 4001 | 0 |
| 4 | dart | 4.80 µs | 2.00 µs | 4000 | 0 |
| 5 | dart | 4.46 µs | 2.00 µs | 4000 | 0 |
| 5 | rust | 1.23 µs | 0.00 µs | 3999 | 0 |

## Checks

- No decode errors in 10 runs.

## What the rows mean

- **Worker time per tick:** everything the worker does for one message, from bytes in Dart to state folded into the next delta. For Rust this includes copying the frame into native memory and the FFI calls. This is the race result.
- **Decode per tick:** bytes to a decoded message only. Timer resolution is 1 µs, so medians of very fast decodes round to 0 or 1.
- **Tick age when applied:** from the frame arriving on the worker to the UI applying the delta that carries it.
