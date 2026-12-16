// Command-line tool: printing to stdout is intended.
// ignore_for_file: avoid_print

import 'dart:io';

import 'src/race_report.dart';

/// Regenerates `REPORT.md` in every run folder under `results/` (or the
/// folders given) and the `results/README.md` index.
///
///     dart run tool/report.dart                # all runs + index
///     dart run tool/report.dart results/<run>  # one run
void main(List<String> args) {
  writeReports(
    Directory('results'),
    only: args.isEmpty ? null : [for (final path in args) Directory(path)],
  );
  print('Reports and results/README.md regenerated.');
}
