import 'dart:ui';

import 'package:flutter/material.dart';

import 'server_address.dart';
import 'zen.dart';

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
  AppSettings({String? initialHost})
    : _host = initialHost ?? (_envHost.isEmpty ? '127.0.0.1' : _envHost);

  /// Set with `--dart-define=SERVER_HOST=…` to skip typing the IP.
  static const String _envHost = String.fromEnvironment('SERVER_HOST');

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

/// Opens the server sheet: the feed server's IPv4 address, nothing else.
/// [onRetry] reconnects when the address is saved unchanged.
Future<void> showServerSheet(
  BuildContext context, {
  required VoidCallback onRetry,
}) {
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Close server settings',
    barrierColor: const Color(0x99050610),
    transitionDuration: const Duration(milliseconds: 550),
    pageBuilder: (context, _, _) => _ServerSheet(onRetry: onRetry),
    transitionBuilder: (context, animation, _, child) {
      final v = Zen.ease.transform(animation.value);
      return BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 10 * v, sigmaY: 10 * v),
        child: Opacity(
          opacity: v,
          child: Transform.translate(
            offset: Offset(0, 24 * (1 - v)),
            child: child,
          ),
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
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          Zen.gutter,
          0,
          Zen.gutter,
          bottom + MediaQuery.paddingOf(context).bottom + 40,
        ),
        child: Material(
          type: MaterialType.transparency,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Feed server', style: Zen.serif(34)),
              const SizedBox(height: 28),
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
                style: Zen.mono(28),
                cursorWidth: 1,
                decoration: InputDecoration(
                  isDense: true,
                  contentPadding: const EdgeInsets.only(bottom: 10),
                  hintText: '192.168.1.20',
                  hintStyle: Zen.mono(28, color: Zen.faint),
                  suffixText: ':${AppSettings.serverPort}',
                  suffixStyle: Zen.mono(14, color: Zen.dim),
                  enabledBorder: UnderlineInputBorder(
                    borderSide: BorderSide(
                      color: _invalid ? Zen.down : Zen.line,
                      width: 1,
                    ),
                  ),
                  focusedBorder: UnderlineInputBorder(
                    borderSide: BorderSide(
                      color: _invalid ? Zen.down : Zen.dim,
                      width: 1,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              AnimatedOpacity(
                opacity: _invalid ? 1 : 0,
                duration: const Duration(milliseconds: 300),
                child: Text(
                  'An IPv4 address, like 192.168.1.20',
                  style: Zen.sans(12, color: Zen.down),
                ),
              ),
              const SizedBox(height: 22),
              ZenButton(label: 'Connect', onTap: _save),
            ],
          ),
        ),
      ),
    );
  }
}

/// Outlined, thin, springy. The app's one button shape.
class ZenButton extends StatefulWidget {
  const ZenButton({super.key, required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  State<ZenButton> createState() => _ZenButtonState();
}

class _ZenButtonState extends State<ZenButton> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => _down = true),
        onTapCancel: () => setState(() => _down = false),
        onTapUp: (_) => setState(() => _down = false),
        onTap: widget.onTap,
        child: AnimatedScale(
          scale: _down ? .97 : 1,
          duration: const Duration(milliseconds: 400),
          curve: Zen.spring,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 400),
            height: 54,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: _down ? const Color(0x55FFFFFF) : Zen.line,
              ),
            ),
            child: Text(
              widget.label,
              style: Zen.sans(14, color: Zen.ink, tracking: .3),
            ),
          ),
        ),
      ),
    );
  }
}
