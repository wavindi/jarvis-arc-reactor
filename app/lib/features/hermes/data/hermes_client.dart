import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// Client for the Hermes gateway (gateway/main.py, docs/API.md).
///
/// The app never talks to the VPS directly and never holds Hermes credentials — only the
/// gateway bearer token, stored in secure storage. Every method surfaces an explicit
/// [HermesFailure] instead of fabricating a response.
class HermesClient {
  HermesClient({
    required this.baseUrl,
    required this.token,
    Dio? dio,
    WebSocketConnector? connector,
    this.timeout = const Duration(seconds: 130),
  })  : _connector = connector ?? _defaultConnector,
        _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 12),
                receiveTimeout: const Duration(seconds: 130),
                headers: {'Content-Type': 'application/json'},
              ),
            );

  /// Base URL of the gateway, e.g. https://hermes.example.com.
  final String baseUrl;

  /// Bearer token for the gateway (not a Hermes/VPS credential).
  final String? token;

  final Dio _dio;
  final WebSocketConnector _connector;
  final Duration timeout;

  Map<String, String> get _authHeaders =>
      token == null ? {} : {'Authorization': 'Bearer $token'};

  /// Public liveness probe — works without a token, so the UI can distinguish
  /// "gateway unreachable" from "token rejected".
  Future<HermesHealth> health() async {
    try {
      final response = await _dio.get<Map<String, dynamic>>(
        '$baseUrl/api/v1/health',
        options: Options(receiveTimeout: const Duration(seconds: 8)),
      );
      final data = response.data ?? {};
      return HermesHealth(
        reachable: true,
        status: data['status'] as String? ?? 'unknown',
        hermesAvailable: data['hermes_available'] as bool? ?? false,
        apiVersion: data['api_version'] as String? ?? '?',
      );
    } on DioException catch (error) {
      return HermesHealth(
        reachable: false,
        status: _describe(error),
        hermesAvailable: false,
        apiVersion: '?',
      );
    }
  }

  /// Runs one conversation turn. Throws [HermesFailure] on any transport or agent error —
  /// callers must show the failure, never a substitute answer.
  Future<HermesReply> chat({
    required String message,
    required String sessionId,
    bool confirmed = false,
  }) async {
    if (token == null || token!.isEmpty) {
      throw const HermesFailure('gateway_token_missing', 'No gateway token configured.');
    }
    try {
      final response = await _dio.post<Map<String, dynamic>>(
        '$baseUrl/api/v1/chat',
        data: {
          'message': message,
          'session_id': sessionId,
          'confirmed': confirmed,
          'client_timestamp': DateTime.now().millisecondsSinceEpoch,
        },
        options: Options(headers: _authHeaders, receiveTimeout: timeout),
      );
      final data = response.data ?? {};
      return HermesReply(
        content: data['content'] as String? ?? '',
        messageId: data['message_id'] as String? ?? '',
        requestId: data['request_id'] as String? ?? '',
        durationMs: (data['duration_ms'] as num?)?.toInt() ?? 0,
        toolEvents: ((data['tool_events'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => ToolEvent(
                  name: e['name'] as String? ?? '',
                  status: e['status'] as String? ?? '',
                ))
            .toList(),
      );
    } on DioException catch (error) {
      throw _failureFrom(error);
    }
  }

  /// Streaming turn over the gateway WebSocket. Yields deltas then a final reply.
  ///
  /// Falls back to nothing on error — the caller decides whether to retry with [chat].
  Stream<HermesStreamEvent> stream({
    required String message,
    required String sessionId,
  }) async* {
    if (token == null || token!.isEmpty) {
      throw const HermesFailure('gateway_token_missing', 'No gateway token configured.');
    }
    final wsUrl = '$baseUrl/api/v1/events?token=${Uri.encodeComponent(token!)}'
        .replaceFirst('https://', 'wss://')
        .replaceFirst('http://', 'ws://');
    final socket = _connector(wsUrl);
    try {
      socket.sink.add(jsonEncode({'message': message, 'session_id': sessionId}));
      await for (final raw in socket.stream) {
        final frame = jsonDecode(raw as String) as Map<String, dynamic>;
        final type = frame['type'] as String? ?? '';
        switch (type) {
          case 'status':
            yield HermesStreamEvent.status(frame['status'] as String? ?? '');
          case 'delta':
            yield HermesStreamEvent.delta(frame['content'] as String? ?? '');
          case 'final':
            yield HermesStreamEvent.finalReply(frame['content'] as String? ?? '');
            return;
          case 'error':
            throw HermesFailure(
              frame['error_code'] as String? ?? 'unknown',
              'Gateway reported an error.',
            );
        }
      }
    } finally {
      await socket.sink.close();
    }
  }

  HermesFailure _failureFrom(DioException error) {
    final status = error.response?.statusCode;
    final data = error.response?.data;
    String? code;
    if (data is Map && data['error_code'] is String) {
      code = data['error_code'] as String;
    }
    if (status == 401) {
      return const HermesFailure('unauthorized', 'The gateway rejected the token.');
    }
    if (status == 503) {
      return HermesFailure(
        code ?? 'gateway_unavailable',
        'The gateway is not configured correctly.',
      );
    }
    if (status == 502) {
      return HermesFailure(
        code ?? 'hermes_error',
        'Hermes could not complete the request.',
      );
    }
    switch (error.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.sendTimeout:
        return HermesFailure(code ?? 'timeout', 'Hermes took too long to respond.');
      case DioExceptionType.connectionError:
        return const HermesFailure('offline', 'No network connection to the gateway.');
      default:
        return HermesFailure(code ?? 'network_error', _describe(error));
    }
  }

  String _describe(DioException error) {
    if (error.type == DioExceptionType.connectionError) return 'offline';
    return error.message ?? error.type.name;
  }
}

/// Abstraction over the WebSocket so tests inject a fake without a real socket.
typedef WebSocketConnector = WebSocketChannel Function(String url);

WebSocketChannel _defaultConnector(String url) =>
    WebSocketChannel.connect(Uri.parse(url));

class HermesHealth {
  const HermesHealth({
    required this.reachable,
    required this.status,
    required this.hermesAvailable,
    required this.apiVersion,
  });

  final bool reachable;
  final String status;
  final bool hermesAvailable;
  final String apiVersion;
}

class HermesReply {
  const HermesReply({
    required this.content,
    required this.messageId,
    required this.requestId,
    required this.durationMs,
    required this.toolEvents,
  });

  final String content;
  final String messageId;
  final String requestId;
  final int durationMs;
  final List<ToolEvent> toolEvents;
}

class ToolEvent {
  const ToolEvent({required this.name, required this.status});
  final String name;
  final String status;
}

sealed class HermesStreamEvent {
  const HermesStreamEvent();

  factory HermesStreamEvent.status(String status) = HermesStreamStatus._;
  factory HermesStreamEvent.delta(String content) = HermesStreamDelta._;
  factory HermesStreamEvent.finalReply(String content) = HermesStreamFinal._;
}

class HermesStreamStatus extends HermesStreamEvent {
  const HermesStreamStatus._(this.status);
  final String status;
}

class HermesStreamDelta extends HermesStreamEvent {
  const HermesStreamDelta._(this.content);
  final String content;
}

class HermesStreamFinal extends HermesStreamEvent {
  const HermesStreamFinal._(this.content);
  final String content;
}

class HermesFailure implements Exception {
  const HermesFailure(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => 'HermesFailure($code): $message';
}
