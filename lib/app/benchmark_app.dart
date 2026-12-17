import 'package:flutter/material.dart';

import 'app_shell.dart';
import 'bench_theme.dart';
import 'server_settings.dart';

class BenchmarkApp extends StatefulWidget {
  const BenchmarkApp({super.key, this.initialHost});

  /// Server host to start with; null uses `SERVER_HOST`'s first.
  final String? initialHost;

  @override
  State<BenchmarkApp> createState() => _BenchmarkAppState();
}

class _BenchmarkAppState extends State<BenchmarkApp> {
  late final AppSettings _settings;

  @override
  void initState() {
    super.initState();
    _settings = AppSettings(initialHost: widget.initialHost);
  }

  @override
  void dispose() {
    _settings.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AppSettingsScope(
      settings: _settings,
      child: MaterialApp(
        title: 'Dart vs Rust bench',
        debugShowCheckedModeBanner: false,
        // Only text editing and selection come from Material; every visible
        // component is drawn by the app.
        theme: ThemeData(
          brightness: Brightness.dark,
          scaffoldBackgroundColor: Bench.bg,
          splashFactory: NoSplash.splashFactory,
          highlightColor: Colors.transparent,
          textSelectionTheme: const TextSelectionThemeData(
            cursorColor: Bench.rust,
            selectionColor: Color(0x40FF7A2F),
            selectionHandleColor: Bench.rust,
          ),
        ),
        home: const AppShell(),
      ),
    );
  }
}
