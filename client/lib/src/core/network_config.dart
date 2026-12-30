import 'dart:io';

/// Resolved proxy settings for the current process environment.
///
/// Supports `BILINCHAT_PROXY` (overrides everything), scheme-specific
/// `HTTPS_PROXY` / `HTTP_PROXY`, generic `ALL_PROXY`, and `NO_PROXY`.
/// Variable names are matched case-insensitively so both `HTTPS_PROXY` and
/// `https_proxy` work on every platform.
class _ProxyConfig {
  const _ProxyConfig({
    this.overrideProxy,
    this.httpProxy,
    this.httpsProxy,
    this.allProxy,
    this.noProxy = const <String>[],
  });

  final String? overrideProxy;
  final String? httpProxy;
  final String? httpsProxy;
  final String? allProxy;
  final List<String> noProxy;

  bool get hasProxy =>
      overrideProxy != null ||
      httpProxy != null ||
      httpsProxy != null ||
      allProxy != null;

  factory _ProxyConfig.fromEnvironment() {
    final env = Platform.environment;
    String? read(String name) {
      final direct = env[name];
      if (direct != null && direct.trim().isNotEmpty) return direct.trim();
      final lower = name.toLowerCase();
      for (final entry in env.entries) {
        if (entry.key.toLowerCase() == lower) {
          final value = entry.value.trim();
          if (value.isNotEmpty) return value;
        }
      }
      return null;
    }

    String? firstOf(List<String> names) {
      for (final name in names) {
        final v = read(name);
        if (v != null) return v;
      }
      return null;
    }

    final noProxyRaw = firstOf(const ['NO_PROXY', 'no_proxy']);
    final noProxy = <String>[];
    if (noProxyRaw != null) {
      for (final part in noProxyRaw.split(',')) {
        final item = part.trim().toLowerCase();
        if (item.isNotEmpty) noProxy.add(item);
      }
    }

    return _ProxyConfig(
      overrideProxy: read('BILINCHAT_PROXY'),
      httpProxy: firstOf(const ['HTTP_PROXY', 'http_proxy']),
      httpsProxy: firstOf(const ['HTTPS_PROXY', 'https_proxy']),
      allProxy: firstOf(const ['ALL_PROXY', 'all_proxy']),
      noProxy: noProxy,
    );
  }

  String findProxy(Uri uri) {
    final host = uri.host.toLowerCase();
    if (_isNoProxy(host)) return 'DIRECT';
    final scheme = uri.scheme.toLowerCase();
    final raw =
        overrideProxy ??
        (scheme == 'https'
            ? httpsProxy
            : scheme == 'http'
            ? httpProxy
            : null) ??
        allProxy;
    if (raw == null || raw.isEmpty) return 'DIRECT';
    final formatted = _formatProxy(raw);
    if (formatted.isEmpty) return 'DIRECT';
    return 'PROXY $formatted';
  }

  bool _isNoProxy(String host) {
    if (host.isEmpty || noProxy.isEmpty) return false;
    final hostNoBrackets = host.startsWith('[') && host.endsWith(']')
        ? host.substring(1, host.length - 1)
        : host;
    for (final rawEntry in noProxy) {
      var entry = rawEntry;
      if (entry == '*') return true;
      // Strip scheme if someone wrote http://host.
      final schemeIdx = entry.indexOf('://');
      if (schemeIdx >= 0) entry = entry.substring(schemeIdx + 3);
      // Strip path.
      final slashIdx = entry.indexOf('/');
      if (slashIdx >= 0) entry = entry.substring(0, slashIdx);
      // Strip port for host:port entries (not bare IPv6).
      if (!entry.startsWith('[')) {
        final colonIdx = entry.lastIndexOf(':');
        if (colonIdx > 0 && entry.indexOf(':') == colonIdx) {
          entry = entry.substring(0, colonIdx);
        }
      } else if (entry.contains(']')) {
        entry = entry.substring(1, entry.indexOf(']'));
      }
      if (entry.isEmpty) continue;
      if (hostNoBrackets == entry) return true;
      final suffix = entry.startsWith('.') ? entry : '.$entry';
      if (hostNoBrackets.endsWith(suffix)) return true;
    }
    return false;
  }

  static String _formatProxy(String raw) {
    var value = raw.trim();
    if (value.isEmpty) return '';
    if (!value.contains('://')) value = 'http://$value';
    final uri = Uri.tryParse(value);
    if (uri == null || uri.host.isEmpty) {
      // Fall back to trimming any trailing slash on a raw host:port value.
      return raw.trim().replaceAll(RegExp(r'/+$'), '');
    }
    final host = uri.host.contains(':') ? '[${uri.host}]' : uri.host;
    final port = uri.hasPort ? ':${uri.port}' : '';
    return '$host$port';
  }
}

final _ProxyConfig _cachedProxyConfig = _ProxyConfig.fromEnvironment();

/// Whether any proxy environment variable (`BILINCHAT_PROXY`, `HTTPS_PROXY`,
/// `HTTP_PROXY`, `ALL_PROXY`) is configured for this process.
bool get proxyConfigured => _cachedProxyConfig.hasProxy;

/// Returns the proxy selector callback configured for this process. Exposed
/// for tests/diagnostics; returns `DIRECT` when no proxy applies.
String resolveProxyForUri(Uri uri) {
  final config = _cachedProxyConfig;
  if (!config.hasProxy) {
    // Defer to Dart's own environment-based implementation so NO_PROXY and
    // platform conventions stay consistent when no explicit proxy is set.
    return 'DIRECT';
  }
  return config.findProxy(uri);
}

/// Creates a new [HttpClient] wired to this process's proxy configuration.
///
/// Callers own the returned client and must close it. Environment lookup is
/// cached; missing variables simply result in `DIRECT` connections.
HttpClient createConfiguredHttpClient({Duration? connectionTimeout}) {
  final client = HttpClient();
  if (connectionTimeout != null) {
    client.connectionTimeout = connectionTimeout;
  }
  final config = _cachedProxyConfig;
  if (config.hasProxy) {
    client.findProxy = config.findProxy;
  } else {
    client.findProxy = HttpClient.findProxyFromEnvironment;
  }
  return client;
}
