import 'package:flutter/material.dart';

import 'bench_theme.dart';
import 'bench_widgets.dart';
import 'server_address.dart';

/// Validates a dotted-quad IPv4 address without `dart:io`, so this file
/// also compiles for the web target.
bool isValidIPv4(String value) {
  final parts = value.split('.');
  if (parts.length != 4) return false;

  for (final part in parts) {
    if (part.isEmpty || part.length > 3) return false;
    if (part.length > 1 && part.startsWith('0')) return false;
    final octet = int.tryParse(part);
    if (octet == null || octet < 0 || octet > 255) return false;
    if (!RegExp(r'^[0-9]+$').hasMatch(part)) return false;
  }
  return true;
}

class AppSettings extends ChangeNotifier {
  AppSettings({String? initialHost}) : _host = initialHost ?? envHosts.first;

  /// Set with `--dart-define=SERVER_HOST=…` to skip typing the IP. A
  /// comma-separated list names every address of the server's computer;
  /// the app uses the first one it can reach.
  static const String _envHost = String.fromEnvironment('SERVER_HOST');

  /// The hosts from `SERVER_HOST`, or 127.0.0.1 when it is not set.
  static List<String> get envHosts {
    final hosts = [
      for (final h in _envHost.split(','))
        ?(h.trim().isEmpty ? null : h.trim()),
    ];
    return hosts.isEmpty ? const ['127.0.0.1'] : hosts;
  }

  static const int serverPort = 8080;

  String _host;

  String get host => _host;

  ServerAddress get serverAddress =>
      ServerAddress(host: _host, port: serverPort);

  void setHost(String value) {
    final nextHost = value.trim();
    if (_host == nextHost) return;

    _host = nextHost;
    notifyListeners();
  }
}

class AppSettingsScope extends InheritedNotifier<AppSettings> {
  const AppSettingsScope({
    required AppSettings settings,
    required super.child,
    super.key,
  }) : super(notifier: settings);

  static AppSettings of(BuildContext context) {
    final scope = context
        .dependOnInheritedWidgetOfExactType<AppSettingsScope>();

    assert(scope != null, 'AppSettingsScope not found in widget tree.');
    return scope!.notifier!;
  }

  static AppSettings read(BuildContext context) {
    final scope = context.getInheritedWidgetOfExactType<AppSettingsScope>();

    assert(scope != null, 'AppSettingsScope not found in widget tree.');
    return scope!.notifier!;
  }
}

/// Opens the server panel: the feed server's IPv4 address, nothing else.
/// [onRetry] reconnects when the address is saved unchanged.
Future<void> showServerSheet(
  BuildContext context, {
  required VoidCallback onRetry,
}) {
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Close server settings',
    barrierColor: const Color(0xB3000000),
    transitionDuration: const Duration(milliseconds: 260),
    pageBuilder: (context, _, _) => _ServerSheet(onRetry: onRetry),
    transitionBuilder: (context, animation, _, child) {
      final v = Bench.ease.transform(animation.value);
      return Opacity(
        opacity: v,
        child: Transform.translate(
          offset: Offset(0, 16 * (1 - v)),
          child: child,
        ),
      );
    },
  );
}

class _ServerSheet extends StatefulWidget {
  const _ServerSheet({required this.onRetry});

  final VoidCallback onRetry;

  @override
  State<_ServerSheet> createState() => _ServerSheetState();
}

class _ServerSheetState extends State<_ServerSheet> {
  late final AppSettings _settings = AppSettingsScope.read(context);
  late final TextEditingController _text = TextEditingController(
    text: _settings.host,
  );
  bool _invalid = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _save() {
    final host = _text.text.trim();
    if (!isValidIPv4(host)) {
      setState(() => _invalid = true);
      return;
    }
    if (host == _settings.host) {
      widget.onRetry();
    } else {
      _settings.setHost(host);
    }
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.viewInsetsOf(context).bottom;
    return Align(
      alignment: Alignment.bottomCenter,
      child: Container(
        width: double.infinity,
        decoration: const BoxDecoration(
          color: Bench.bg,
          border: Border(top: BorderSide(color: Bench.rule)),
        ),
        padding: EdgeInsets.fromLTRB(
          Bench.gutter,
          20,
          Bench.gutter,
          bottom + MediaQuery.paddingOf(context).bottom + 24,
        ),
        child: Material(
          type: MaterialType.transparency,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SectionHeader('Feed server'),
              const SizedBox(height: 8),
              Text(
                'Run `dart run tool/feed_server.dart` on a computer on the '
                'same network and enter its address.',
                style: Bench.heading(
                  12.5,
                  color: Bench.dim,
                  weight: 400,
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 20),
              TextField(
                controller: _text,
                autofocus: true,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                textInputAction: TextInputAction.done,
                onChanged: (_) {
                  if (_invalid) setState(() => _invalid = false);
                },
                onSubmitted: (_) => _save(),
                style: Bench.mono(22, weight: 300),
                cursorWidth: 1,
                cursorColor: Bench.rust,
                decoration: InputDecoration(
                  isDense: true,
                  contentPadding: const EdgeInsets.only(bottom: 10),
                  hintText: '192.168.1.20',
                  hintStyle: Bench.mono(22, color: Bench.faint, weight: 300),
                  suffixText: ':${AppSettings.serverPort}',
                  suffixStyle: Bench.mono(13, color: Bench.dim),
                  enabledBorder: UnderlineInputBorder(
                    borderSide: BorderSide(
                      color: _invalid ? Bench.down : Bench.rule,
                    ),
                  ),
                  focusedBorder: UnderlineInputBorder(
                    borderSide: BorderSide(
                      color: _invalid ? Bench.down : Bench.dim,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                _invalid ? 'Enter an IPv4 address, like 192.168.1.20.' : '',
                style: Bench.mono(10.5, color: Bench.down),
              ),
              const SizedBox(height: 16),
              BenchButton(label: 'Connect', primary: true, onTap: _save),
            ],
          ),
        ),
      ),
    );
  }
}
