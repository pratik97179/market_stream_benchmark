import 'package:flutter/material.dart';

import 'server_settings.dart';
import 'zen.dart';
import 'zen_shell.dart';

class BenchmarkApp extends StatefulWidget {
  const BenchmarkApp({super.key});

  @override
  State<BenchmarkApp> createState() => _BenchmarkAppState();
}

class _BenchmarkAppState extends State<BenchmarkApp> {
  late final AppSettings _settings;

  @override
  void initState() {
    super.initState();
    _settings = AppSettings();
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
        title: 'Dart or Rust',
        debugShowCheckedModeBanner: false,
        // Only text editing and selection come from Material; every visible
        // component is drawn by the app.
        theme: ThemeData(
          brightness: Brightness.dark,
          scaffoldBackgroundColor: Zen.bg,
          fontFamily: 'Outfit',
          splashFactory: NoSplash.splashFactory,
          highlightColor: Colors.transparent,
          textSelectionTheme: const TextSelectionThemeData(
            cursorColor: Zen.rust,
            selectionColor: Color(0x40FF9A5C),
            selectionHandleColor: Zen.rust,
          ),
        ),
        home: const ZenShell(),
      ),
    );
  }
}
