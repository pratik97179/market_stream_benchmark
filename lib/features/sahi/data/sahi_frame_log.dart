import 'package:flutter/foundation.dart';

import '../../../generated/sahi_marketdata.pb.dart';
import 'sahi_feed_worker.dart';

/// One sampled frame, decoded for display.
class SahiFrameEntry {
  SahiFrameEntry._(this.seq, this.receiveMicros, this.bytes, this.message);

  /// Order of arrival among sampled frames.
  final int seq;
  final int receiveMicros;
  final Uint8List bytes;

  /// Null when the bytes are not a valid [ServerMessage].
  final ServerMessage? message;

  ServerMessage_Payload get type =>
      message?.whichPayload() ?? ServerMessage_Payload.notSet;

  /// Short name of the payload: `ltp`, `quote`, `depth`, `ack`, `error`,
  /// or `invalid` when the frame did not decode.
  String get typeName => message == null
      ? 'invalid'
      : switch (type) {
          ServerMessage_Payload.ltpTick => 'ltp',
          ServerMessage_Payload.quoteTick => 'quote',
          ServerMessage_Payload.depthTick => 'depth',
          ServerMessage_Payload.ack => 'ack',
          ServerMessage_Payload.error => 'error',
          ServerMessage_Payload.notSet => 'empty',
        };

  int? get instrumentId => switch (type) {
    ServerMessage_Payload.ltpTick => message!.ltpTick.instrumentId.toInt(),
    ServerMessage_Payload.quoteTick => message!.quoteTick.instrumentId.toInt(),
    ServerMessage_Payload.depthTick => message!.depthTick.instrumentId.toInt(),
    _ => null,
  };

  /// Exchange time of the last trade, ms since epoch, when the tick has one.
  int? get lastTradeTimeMillis => switch (type) {
    ServerMessage_Payload.ltpTick when message!.ltpTick.hasLastTradeTime() =>
      message!.ltpTick.lastTradeTime.toInt(),
    ServerMessage_Payload.quoteTick
        when message!.quoteTick.hasLastTradeTime() =>
      message!.quoteTick.lastTradeTime.toInt(),
    ServerMessage_Payload.depthTick
        when message!.depthTick.hasLastTradeTime() =>
      message!.depthTick.lastTradeTime.toInt(),
    _ => null,
  };

  /// Decoded fields as proto3 JSON, field names as in the .proto file.
  Object? get decoded => message?.toProto3Json();

  /// Classic hex dump: offset, 16 bytes in hex, then printable ASCII.
  String get hexDump => formatHexDump(bytes);
}

/// The Feed Inspector's buffer: the last [capacity] frames the worker
/// sampled, at most [sahiInspectMaxFramesPerSecond] a second.
///
/// The engines do not keep decoded messages, so each sampled frame is
/// decoded once more here, on the UI isolate, for display only. Frames
/// that were not sampled are never copied or decoded twice.
class SahiFrameLog extends ChangeNotifier {
  static const int capacity = 200;

  final List<SahiFrameEntry> _entries = [];
  final Map<String, int> _typeCounts = {};
  int _seq = 0;

  /// Newest last.
  List<SahiFrameEntry> get entries => _entries;

  /// Sampled frames by [SahiFrameEntry.typeName] since the last [clear].
  Map<String, int> get typeCounts => _typeCounts;

  int get sampled => _seq;

  void add(SahiFrameSample sample) {
    ServerMessage? message;
    try {
      message = ServerMessage.fromBuffer(sample.bytes);
    } catch (_) {
      message = null;
    }
    final entry = SahiFrameEntry._(
      _seq++,
      sample.receiveMicros,
      sample.bytes,
      message,
    );
    _typeCounts.update(entry.typeName, (n) => n + 1, ifAbsent: () => 1);
    _entries.add(entry);
    if (_entries.length > capacity) _entries.removeAt(0);
    notifyListeners();
  }

  void clear() {
    _entries.clear();
    _typeCounts.clear();
    _seq = 0;
    notifyListeners();
  }
}

String formatHexDump(Uint8List bytes) {
  final out = StringBuffer();
  for (var row = 0; row < bytes.length; row += 16) {
    if (row > 0) out.writeln();
    out.write(row.toRadixString(16).padLeft(4, '0'));
    out.write('  ');
    final end = row + 16 < bytes.length ? row + 16 : bytes.length;
    for (var i = row; i < row + 16; i++) {
      out.write(i < end ? bytes[i].toRadixString(16).padLeft(2, '0') : '  ');
      out.write(i == row + 7 ? '  ' : ' ');
    }
    out.write(' ');
    for (var i = row; i < end; i++) {
      final b = bytes[i];
      out.writeCharCode(b >= 0x20 && b < 0x7f ? b : 0x2e);
    }
  }
  return out.toString();
}
