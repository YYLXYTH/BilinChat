import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import '../core/auto_media_cache.dart';

/// Returns the persistent disk-backed provider for remote images/avatars.
///
/// On web (where dart:io-backed disk caching is unavailable) this falls back to
/// Flutter's standard [NetworkImage].
ImageProvider cachedImageProvider(String url, {Map<String, String>? headers}) {
  if (kIsWeb || url.trim().isEmpty) {
    return NetworkImage(url, headers: headers);
  }
  return CachedImageProvider(url, headers: headers);
}

/// ImageProvider backed by [AutoMediaCache] with URL-hashed files, LRU disk
/// eviction, offline reads, in-flight dedupe and corrupted-file recovery.
@immutable
class CachedImageProvider extends ImageProvider<CachedImageProvider> {
  CachedImageProvider(this.url, {this.headers})
    : _scopeKey = AutoMediaCache.instance.accountKey,
      _headersKey = _fingerprintHeaders(headers);

  final String url;
  final Map<String, String>? headers;
  final String _scopeKey;
  final String _headersKey;

  static String _fingerprintHeaders(Map<String, String>? headers) {
    if (headers == null || headers.isEmpty) return '';
    final keys = headers.keys.toList()..sort();
    return keys.map((k) => '$k=${headers[k]}').join('\n');
  }

  @override
  Future<CachedImageProvider> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture<CachedImageProvider>(this);
  }

  @override
  ImageStreamCompleter loadImage(
    CachedImageProvider key,
    ImageDecoderCallback decode,
  ) {
    if (kIsWeb) {
      final network = NetworkImage(url, headers: headers);
      return network.loadImage(network, decode);
    }
    return MultiFrameImageStreamCompleter(
      codec: _loadAsync(key, decode),
      scale: 1.0,
      debugLabel: 'CachedImageProvider($url)',
    );
  }

  Future<ui.Codec> _loadAsync(
    CachedImageProvider key,
    ImageDecoderCallback decode,
  ) async {
    final cache = AutoMediaCache.instance;
    try {
      final bytes = await cache.getOrFetch(
        url,
        AutoMediaKind.image,
        headers: headers,
      );
      try {
        return await decode(await ui.ImmutableBuffer.fromUint8List(bytes));
      } catch (_) {
        // Corrupted/truncated cached file: drop it and retry once from network.
        await cache.remove(url, AutoMediaKind.image);
        final fresh = await cache.getOrFetch(
          url,
          AutoMediaKind.image,
          headers: headers,
          forceRefresh: true,
        );
        return await decode(await ui.ImmutableBuffer.fromUint8List(fresh));
      }
    } catch (e) {
      scheduleMicrotask(() {
        PaintingBinding.instance.imageCache.evict(key);
      });
      rethrow;
    }
  }

  @override
  bool operator ==(Object other) {
    if (other.runtimeType != runtimeType) return false;
    final typed = other as CachedImageProvider;
    return typed.url == url &&
        typed._scopeKey == _scopeKey &&
        typed._headersKey == _headersKey;
  }

  @override
  int get hashCode => Object.hash(url, _scopeKey, _headersKey);

  @override
  String toString() => 'CachedImageProvider("$url")';
}
