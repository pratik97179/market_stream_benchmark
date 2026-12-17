import 'package:flutter/material.dart';

import 'app/benchmark_app.dart';
import 'app/server_probe.dart';
import 'app/server_settings.dart';

Future<void> main() async {
  final hosts = AppSettings.envHosts;
  String? host;
  if (hosts.length > 1) {
    host = await firstReachableHost(hosts, AppSettings.serverPort);
    print('[Server] ${host ?? 'none'} reachable of ${hosts.join(', ')}');
  }
  runApp(BenchmarkApp(initialHost: host));
}
