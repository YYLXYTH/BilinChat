/// Normalizes a user-entered BilinChat server URL to `<scheme>://<authority>`.
String normalizeServerUrl(String input) {
  var text = input.trim();
  if (text.isEmpty || RegExp(r'\s').hasMatch(text)) {
    throw const FormatException('请输入有效的服务器地址');
  }

  final schemeMatch = RegExp(r'^([a-zA-Z][a-zA-Z0-9+.-]*)://').firstMatch(text);
  if (schemeMatch != null) {
    final rawScheme = schemeMatch.group(1)!.toLowerCase();
    if (rawScheme == 'ws') {
      text = 'http://${text.substring(schemeMatch.end)}';
    } else if (rawScheme == 'wss') {
      text = 'https://${text.substring(schemeMatch.end)}';
    } else if (rawScheme != 'http' && rawScheme != 'https') {
      throw const FormatException('请输入有效的服务器地址');
    }
  } else {
    text = 'https://$text';
  }

  final uri = Uri.tryParse(text);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty ||
      RegExp(r'\s').hasMatch(uri.host) ||
      RegExp(r'\s').hasMatch(uri.authority)) {
    throw const FormatException('请输入有效的服务器地址');
  }

  return '${uri.scheme}://${uri.authority}';
}

/// Builds the inbox WebSocket endpoint URL from a normalized server URL.
String inboxWsUrl(String serverUrl, String deviceId, String token) {
  final normalized = normalizeServerUrl(serverUrl);
  final uri = Uri.parse(normalized);
  final wsScheme = uri.scheme == 'https' ? 'wss' : 'ws';
  return uri
      .replace(
        scheme: wsScheme,
        path: '/api/ws/inbox',
        queryParameters: <String, String>{
          'deviceId': deviceId,
          'token': token,
        },
        fragment: '',
      )
      .toString();
}

/// Extracts an invitation token from a raw token or invite URL.
String extractInviteToken(String input) {
  final text = input.trim();
  if (text.isEmpty) return '';

  if (text.contains('://')) {
    final uri = Uri.tryParse(text);
    if (uri == null) return '';
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (uri.scheme.toLowerCase() == 'bilinchat') {
      if (uri.host.toLowerCase() == 'register' && segments.isNotEmpty) {
        return segments.first;
      }
      if (segments.length >= 2 && segments.first.toLowerCase() == 'register') {
        return segments[1];
      }
      if (segments.length == 1 && uri.host.isEmpty) return segments.first;
      return '';
    }
    if (uri.scheme == 'http' || uri.scheme == 'https') {
      final idx = segments.indexWhere((s) => s.toLowerCase() == 'register');
      if (idx >= 0 && idx + 1 < segments.length) return segments[idx + 1];
    }
    return '';
  }

  if (text.startsWith('/') || RegExp(r'\s').hasMatch(text)) return '';
  return text;
}

/// Extracts the normalized origin server from an HTTP(S) invite URL.
String? extractServerFromInviteUrl(String input) {
  final uri = Uri.tryParse(input.trim());
  if (uri == null) return null;
  if (uri.scheme != 'http' && uri.scheme != 'https') return null;
  final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
  if (!segments.any((s) => s.toLowerCase() == 'register')) return null;
  try {
    return normalizeServerUrl(uri.toString());
  } catch (_) {
    return null;
  }
}
