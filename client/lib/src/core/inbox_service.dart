import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:web_socket_channel/io.dart';

import 'network_config.dart';

class InboxService {
  final StreamController<Map<String, dynamic>> _eventsController =
      StreamController<Map<String, dynamic>>.broadcast();

  Stream<Map<String, dynamic>> get events => _eventsController.stream;

  void Function()? onReady;
  void Function(Map<String, dynamic> message)? onMessage;
  void Function(Map<String, dynamic> event)? onEvent;
  void Function(int code)? onCloseCode;
  void Function(int code)? onClosedCode;
  void Function(String status)? onStatus;

  IOWebSocketChannel? _channel;
  HttpClient? _wsHttpClient;
  StreamSubscription<dynamic>? _subscription;
  Timer? _pingTimer;
  Timer? _reconnectTimer;
  final Random _random = Random();

  String? _url;
  Map<String, String>? _headers;
  String _status = 'disconnected';
  bool _shouldRun = false;
  int _generation = 0;
  int _reconnectAttempts = 0;
  DateTime? _lastFrameAt;

  String get status => _status;
  bool get isConnected => _status == 'connected';

  void _setStatus(String value) {
    if (_status == value) return;
    _status = value;
    onStatus?.call(value);
  }

  void connect({required String url, Map<String, String>? headers}) {
    _shouldRun = true;
    _url = url;
    _headers = headers;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    final oldChannel = _channel;
    final oldSub = _subscription;
    _generation++;
    _channel = null;
    _subscription = null;
    _stopHeartbeat();
    unawaited(oldSub?.cancel());
    unawaited(oldChannel?.sink.close());
    _open();
  }

  void _open() {
    if (!_shouldRun || _url == null) return;
    final gen = ++_generation;
    _stopHeartbeat();
    _setStatus(_reconnectAttempts == 0 ? 'connecting' : 'reconnecting');

    IOWebSocketChannel ch;
    try {
      final wsClient =
          _wsHttpClient ??= createConfiguredHttpClient(
            connectionTimeout: const Duration(seconds: 15),
          );
      ch = IOWebSocketChannel.connect(
        Uri.parse(_url!),
        headers: _headers,
        connectTimeout: const Duration(seconds: 15),
        customClient: wsClient,
      );
    } catch (_) {
      _scheduleReconnect(gen);
      return;
    }

    _channel = ch;
    ch.ready.then<void>(
      (_) {
        if (gen != _generation || !_shouldRun) return;
        _reconnectAttempts = 0;
        _lastFrameAt = DateTime.now();
        _setStatus('connected');
        _startHeartbeat(gen);
      },
      onError: (Object _) {},
    );

    _subscription = ch.stream.listen(
      (data) => _handleData(data, gen),
      onError: (Object _) => _handleDisconnect(gen, ch.closeCode),
      onDone: () => _handleDisconnect(gen, ch.closeCode),
      cancelOnError: true,
    );
  }

  void _handleData(dynamic data, int gen) {
    if (gen != _generation) return;
    _lastFrameAt = DateTime.now();
    String? raw;
    if (data is String) {
      raw = data;
    } else if (data is List<int>) {
      raw = utf8.decode(data, allowMalformed: true);
    } else if (data != null) {
      raw = data.toString();
    }
    if (raw == null || raw.isEmpty) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      final map = Map<String, dynamic>.from(decoded);
      final type = map['type'];
      if (type == 'ready') {
        _reconnectAttempts = 0;
        _setStatus('connected');
        _startHeartbeat(gen);
        onReady?.call();
      } else if (type == 'pong') {
        // Heartbeat response; nothing to do.
      } else {
        onMessage?.call(map);
        onEvent?.call(map);
        if (!_eventsController.isClosed) _eventsController.add(map);
      }
    } catch (_) {
      // Ignore malformed frames.
    }
  }

  void _handleDisconnect(int gen, int? closeCode) {
    if (gen != _generation) return;
    _stopHeartbeat();
    final sub = _subscription;
    final ch = _channel;
    _subscription = null;
    _channel = null;
    unawaited(sub?.cancel());
    if (ch != null) unawaited(ch.sink.close());

    if (closeCode != null) {
      onCloseCode?.call(closeCode);
      onClosedCode?.call(closeCode);
    }

    if (!_shouldRun) {
      _setStatus('disconnected');
      return;
    }

    // 4401 means the session is invalid; never auto-reconnect with a bad token.
    if (closeCode == 4401) {
      _shouldRun = false;
      _setStatus('disconnected');
      return;
    }

    _scheduleReconnect(gen);
  }

  void _scheduleReconnect(int gen) {
    if (!_shouldRun || gen != _generation || _reconnectTimer != null) return;
    _setStatus('reconnecting');
    final exponent = _reconnectAttempts > 5 ? 5 : _reconnectAttempts;
    final baseSeconds = min(30, 1 << exponent);
    final jitter = 0.75 + _random.nextDouble() * 0.5;
    _reconnectAttempts++;
    final delayMs = (baseSeconds * 1000 * jitter).round();
    _reconnectTimer = Timer(Duration(milliseconds: delayMs), () {
      _reconnectTimer = null;
      if (!_shouldRun || gen != _generation) return;
      _open();
    });
  }

  void _startHeartbeat(int gen) {
    _pingTimer?.cancel();
    _pingTimer = Timer.periodic(const Duration(seconds: 25), (_) {
      if (!_shouldRun || gen != _generation) return;
      final last = _lastFrameAt;
      if (last != null &&
          DateTime.now().difference(last) > const Duration(seconds: 60)) {
        _handleDisconnect(gen, null);
        return;
      }
      sendMessage(<String, dynamic>{'type': 'ping'});
    });
  }

  void _stopHeartbeat() {
    _pingTimer?.cancel();
    _pingTimer = null;
  }

  void sendMessage(Object message) {
    final ch = _channel;
    if (ch == null) return;
    try {
      ch.sink.add(message is String ? message : jsonEncode(message));
    } catch (_) {}
  }

  void reconnectNow() {
    if (_url == null) return;
    _shouldRun = true;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    final oldChannel = _channel;
    final oldSub = _subscription;
    _generation++;
    _channel = null;
    _subscription = null;
    _stopHeartbeat();
    unawaited(oldSub?.cancel());
    unawaited(oldChannel?.sink.close());
    _open();
  }

  Future<void> close() async {
    _shouldRun = false;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _stopHeartbeat();
    _generation++;
    final sub = _subscription;
    final ch = _channel;
    _subscription = null;
    _channel = null;
    if (sub != null) {
      try {
        await sub.cancel();
      } catch (_) {}
    }
    if (ch != null) {
      try {
        await ch.sink.close();
      } catch (_) {}
    }
    _setStatus('disconnected');
  }

  Future<void> dispose() async {
    await close();
    final wsClient = _wsHttpClient;
    _wsHttpClient = null;
    wsClient?.close(force: true);
    await _eventsController.close();
  }
}
