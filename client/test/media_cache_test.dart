import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:bilin_chat/src/core/auto_media_cache.dart';
import 'package:bilin_chat/src/core/local_files_cache.dart';

Uint8List _pngBytes() => Uint8List.fromList(<int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, // PNG signature
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
]);

void main() {
  group('AutoMediaCache', () {
    late Directory tempRoot;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp('bilin_media_cache_');
    });

    tearDown(() async {
      try {
        if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
      } catch (_) {}
    });

    test('caches images by account, dedupes concurrent downloads, recovers corrupt files', () async {
      var requests = 0;
      final client = MockClient((request) async {
        requests++;
        await Future<void>.delayed(const Duration(milliseconds: 30));
        return http.Response.bytes(
          _pngBytes(),
          200,
          headers: <String, String>{
            'content-type': 'image/png',
            'content-length': '${_pngBytes().length}',
          },
        );
      });
      final cache = AutoMediaCache(baseDirectory: tempRoot, httpClient: client);
      cache.configure(serverUrl: 'https://cache.example.com/', userId: 11);
      const url = 'https://cache.example.com/files/a.png';

      final results = await Future.wait(<Future<Uint8List>>[
        cache.getOrFetch(url, AutoMediaKind.image),
        cache.getOrFetch(url, AutoMediaKind.image),
      ]);
      expect(results[0], _pngBytes());
      expect(results[1], _pngBytes());
      expect(requests, 1);

      final stats = await cache.statsForAccount(
        'https://cache.example.com',
        11,
      );
      expect(stats.images.fileCount, 1);
      expect(stats.images.totalBytes, _pngBytes().length);
      expect(stats.audio.fileCount, 0);

      // Offline read uses the persisted file without requesting the network.
      final cached = await cache.readCachedBytes(url, AutoMediaKind.image);
      expect(cached, _pngBytes());
      expect(requests, 1);

      // Another account cannot read this account's cached file/stat.
      cache.configure(serverUrl: 'https://cache.example.com', userId: 22);
      expect(await cache.readCachedBytes(url, AutoMediaKind.image), isNull);
      expect(
        (await cache.statsForAccount(
          'https://cache.example.com',
          22,
        )).images.fileCount,
        0,
      );

      // Corrupted cached bytes are dropped, then recovered from network.
      cache.configure(serverUrl: 'https://cache.example.com', userId: 11);
      final path = await cache.cachedPath(url, AutoMediaKind.image);
      expect(path, isNotNull);
      await File(path!).writeAsBytes(<int>[1, 2, 3, 4, 5]);
      expect(await cache.readCachedBytes(url, AutoMediaKind.image), isNull);
      final healed = await cache.getOrFetch(url, AutoMediaKind.image);
      expect(healed, _pngBytes());
      expect(requests, 2);
    });

    test(
      'rejects non-image content and clears by kind and createdAt',
      () async {
        final client = MockClient((request) async {
          if (request.url.path.endsWith('bad.png')) {
            return http.Response(
              '<html>not image</html>',
              200,
              headers: <String, String>{'content-type': 'text/html'},
            );
          }
          return http.Response.bytes(
            _pngBytes(),
            200,
            headers: <String, String>{'content-type': 'image/png'},
          );
        });
        final cache = AutoMediaCache(
          baseDirectory: tempRoot,
          httpClient: client,
        );
        cache.configure(serverUrl: 'https://cache.example.com', userId: 33);
        await expectLater(
          cache.getOrFetch(
            'https://cache.example.com/files/bad.png',
            AutoMediaKind.image,
          ),
          throwsA(isA<Exception>()),
        );

        await cache.getOrFetch(
          'https://cache.example.com/files/ok.png',
          AutoMediaKind.image,
        );
        final before = await cache.statsForAccount(
          'https://cache.example.com',
          33,
        );
        expect(before.images.fileCount, 1);

        final removed = await cache.clearForAccount(
          'https://cache.example.com',
          33,
          kind: AutoMediaKind.image,
          cutoff: DateTime.now().add(const Duration(seconds: 5)),
        );
        expect(removed, 1);
        final after = await cache.statsForAccount(
          'https://cache.example.com',
          33,
        );
        expect(after.images.fileCount, 0);
      },
    );
  });

  group('LocalFilesCache manual cache', () {
    test('writes atomically, validates size, isolates accounts and transient files', () async {
      final stamp = DateTime.now().microsecondsSinceEpoch;
      final server = 'https://manual-$stamp.example.com';
      const userId = 880001;
      const otherUser = 880002;
      final dir = await LocalFilesCache.ensureDirectoryFor(server, userId);
      final otherDir = await LocalFilesCache.ensureDirectoryFor(
        server,
        otherUser,
      );
      final transientDir = await LocalFilesCache.ensureTransientDirectoryFor(
        server,
        userId,
      );
      try {
        final bytes = Uint8List.fromList(<int>[1, 2, 3, 4]);
        final path = await LocalFilesCache.cacheManualBytes(
          server,
          userId,
          'file.bin',
          bytes,
          expectedSize: 4,
          contentType: 'application/octet-stream',
        );
        expect(LocalFilesCache.isInAccountCache(server, userId, path), isTrue);
        expect(
          await LocalFilesCache.readManualCachedFile(
            server,
            userId,
            'file.bin',
            expectedSize: 4,
          ),
          bytes,
        );
        expect(
          await LocalFilesCache.readManualCachedFile(
            server,
            otherUser,
            'file.bin',
          ),
          isNull,
        );
        expect(
          LocalFilesCache.isInAccountCache(server, otherUser, path),
          isFalse,
        );

        // Manual cache stats ignore transient directory files.
        final transientFile = File(
          '${transientDir.path}${Platform.pathSeparator}tmp.bin',
        );
        await transientFile.writeAsBytes(<int>[9]);
        expect(
          LocalFilesCache.isInTransientCache(
            server,
            userId,
            transientFile.path,
          ),
          isTrue,
        );
        expect(
          LocalFilesCache.isInAccountCache(server, userId, transientFile.path),
          isFalse,
        );
        final stats = await LocalFilesCache.statsFor(server, userId);
        expect(stats.fileCount, 1);
        expect(stats.totalBytes, 4);

        // Size mismatch never creates a cached entry.
        await expectLater(
          LocalFilesCache.cacheManualBytes(
            server,
            userId,
            'bad.bin',
            Uint8List.fromList(<int>[1]),
            expectedSize: 2,
          ),
          throwsA(isA<Exception>()),
        );
        expect(
          File(LocalFilesCache.pathFor(server, userId, 'bad.bin')).existsSync(),
          isFalse,
        );

        // Clear only older entries when a cutoff is supplied.
        final cutoff = DateTime.now().subtract(const Duration(days: 1));
        expect(
          await LocalFilesCache.clearFor(server, userId, cutoff: cutoff),
          0,
        );
        expect(await File(path).exists(), isTrue);
        expect(await LocalFilesCache.clearFor(server, userId), 1);
        expect(await File(path).exists(), isFalse);
      } finally {
        try {
          if (await dir.exists()) await dir.delete(recursive: true);
        } catch (_) {}
        try {
          if (await otherDir.exists()) await otherDir.delete(recursive: true);
        } catch (_) {}
        try {
          if (await transientDir.exists()) {
            await transientDir.delete(recursive: true);
          }
        } catch (_) {}
      }
    });
  });
}
