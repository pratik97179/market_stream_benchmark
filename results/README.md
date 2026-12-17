# Benchmark runs

One folder per run: `REPORT.md` (readable), `raw.jsonl` (what the app measured) and `environment.json` (device, Flutter version, command). Regenerate the reports and this table with `dart run tool/report.dart`.

## Dart vs Rust

| Run | Device | Load | Worker per tick (Dart / Rust) | Rust speed-up |
|---|---|---|---|---|
| [2026-12-16T00-11_iphone-16-pro_rust-vs-dart](2026-12-16T00-11_iphone-16-pro_rust-vs-dart/REPORT.md) | iPhone 16 Pro | heavy | 4.59 µs / 1.24 µs | 3.71× |
