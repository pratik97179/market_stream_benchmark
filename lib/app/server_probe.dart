import 'dart:async';
import 'dart:io';

/// Returns the first of [hosts] that accepts a TCP connection on [port], or
/// null when none does within [timeout]. All are tried at once: which of a
/// computer's addresses a phone can reach depends on the link (USB, Wi-Fi,
/// simulator loopback), and an unreachable one can fail slowly.
Future<String?> firstReachableHost(
  List<String> hosts,
  int port, {
  Duration timeout = const Duration(seconds: 2),
}) async {
  if (hosts.isEmpty) return null;
  final found = Completer<String?>();
  var pending = hosts.length;
  for (final host in hosts) {
    Socket.connect(host, port, timeout: timeout).then(
      (socket) {
        socket.destroy();
        if (!found.isCompleted) found.complete(host);
      },
      onError: (Object _) {
        if (--pending == 0 && !found.isCompleted) found.complete(null);
      },
    );
  }
  return found.future;
}
