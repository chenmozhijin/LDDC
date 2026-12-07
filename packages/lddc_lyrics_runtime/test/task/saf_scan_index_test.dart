import 'dart:convert';
import 'dart:developer' show Service;
import 'dart:io';
import 'dart:math' as math;

import 'package:lddc_lyrics_runtime/lddc_lyrics_runtime.dart';
import 'package:lddc_lyrics_runtime/src/task/saf_scan_index.dart';
import 'package:test/test.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

void main() {
  late Directory parent;
  setUp(() async {
    parent = await Directory.systemTemp.createTemp('lddc-index-test-');
  });
  tearDown(() async {
    await parent.delete(recursive: true);
  });

  test('F22 每轮索引只运行一个 Drift isolate，关闭后退出', () async {
    final serviceUri = (await Service.getInfo()).serverUri;
    expect(serviceUri, isNotNull, reason: '请在定向测试中启用 Dart VM Service');
    final endpoint = serviceUri!.resolve('getVM');
    final client = HttpClient();
    addTearDown(() => client.close(force: true));

    Future<List<String>> indexWorkers() async {
      final request = await client.getUrl(endpoint);
      final response = await request.close();
      expect(response.statusCode, HttpStatus.ok);
      final report =
          jsonDecode(await response.transform(utf8.decoder).join())
              as Map<String, dynamic>;
      final result = report['result'] as Map<String, dynamic>;
      return (result['isolates'] as List<dynamic>)
          .cast<Map<String, dynamic>>()
          .map((isolate) => isolate['name'] as String)
          .where(
            (name) =>
                name.startsWith('Drift isolate ') && name.contains(parent.path),
          )
          .toList();
    }

    expect(await indexWorkers(), isEmpty);
    for (var round = 0; round < 3; round += 1) {
      final index = await SafScanIndex.create(temporaryParent: parent.path);
      try {
        await index.addRoot('content://tree/root');
        expect(await indexWorkers(), hasLength(1));
      } finally {
        await index.close();
      }
      // VM Service 收到 isolate 退出通知可能晚于关闭 Future，短轮询避免时序误判。
      var remaining = await indexWorkers();
      for (
        var attempt = 0;
        remaining.isNotEmpty && attempt < 20;
        attempt += 1
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
        remaining = await indexWorkers();
      }
      expect(remaining, isEmpty);
      expect(await parent.list().isEmpty, isTrue);
    }
  }, skip: Platform.environment['LDDC_TEST_SCAN_INDEX_ISOLATES'] != '1');

  test('目录队列和URI去重留在索引，目录环不会重新入队', () async {
    final index = await SafScanIndex.create(temporaryParent: parent.path);
    try {
      await index.addRoot('content://tree/root');
      final root = (await index.nextDirectory())!;
      await index.markDirectoryScanned(root.id);
      await index.addChildren('', [
        _entry('content://tree/root', 'loop', directory: true),
        _entry('content://doc/album', 'Album', directory: true),
        _entry('content://doc/song', 'song.flac'),
        _entry('content://doc/song', 'duplicate.flac'),
        _entry('content://doc/cover', 'cover.jpg'),
      ]);
      final album = (await index.nextDirectory())!;
      expect(album.uri, 'content://doc/album');
      await index.markDirectoryScanned(album.id);
      expect(await index.nextDirectory(), isNull);
      expect(await index.count(SafIndexedKind.directory), 2);
      expect(await index.count(SafIndexedKind.audio), 1);
    } finally {
      await index.close();
    }
    expect(await parent.list().isEmpty, isTrue);
  });

  test('查找优先CUE相对路径，再按文件名和stem稳定回退', () async {
    final index = await SafScanIndex.create(temporaryParent: parent.path);
    try {
      await index.addChildren('Album', [
        _entry('content://doc/z', 'Disc.FLAC'),
      ]);
      await index.addChildren('Other', [
        _entry('content://doc/a', 'Disc.FLAC'),
        _entry('content://doc/b', 'only.mp3'),
      ]);
      expect(
        (await index.resolveAudio('Album/disc.cue', 'disc.flac'))!.uri,
        'content://doc/z',
      );
      expect(
        (await index.resolveAudio('missing.cue', 'disc.flac'))!.uri,
        'content://doc/a',
      );
      expect(
        (await index.resolveAudio('missing.cue', '../bad/only.wav'))!.uri,
        'content://doc/b',
      );
      expect(await index.resolveAudio('missing.cue', 'absent.flac'), isNull);
    } finally {
      await index.close();
    }
  });

  test('排除标记在数据库中，批量读取仍有界且可从固定位置续读', () async {
    final index = await SafScanIndex.create(temporaryParent: parent.path);
    try {
      await index.addChildren('', [
        for (int i = 0; i < 300; i += 1) _entry('content://doc/$i', '$i.flac'),
      ]);
      await index.excludeAudio(['content://doc/0', 'content://doc/299']);
      var rows = 0;
      var excluded = 0;
      var lastId = 0;
      await for (final chunk in index.files(SafIndexedKind.audio)) {
        expect(chunk.length, lessThanOrEqualTo(128));
        rows += chunk.length;
        excluded += chunk.where((file) => file.excluded).length;
        lastId = chunk.last.id;
      }
      expect(rows, 300);
      expect(excluded, 2);
      expect(
        await index.files(SafIndexedKind.audio, afterId: lastId).isEmpty,
        isTrue,
      );
    } finally {
      await index.close();
    }
  });

  test('两万条目录元数据按128行读写，记录物理文件并在退出删除', () async {
    final index = await SafScanIndex.create(temporaryParent: parent.path);
    const count = 20000;
    try {
      for (int start = 0; start < count; start += 128) {
        await index.addChildren('Artist/Album', [
          for (int i = start; i < math.min(start + 128, count); i += 1)
            _entry(
              'content://provider/tree/music/document/Artist%2FAlbum%2Ftrack-$i.flac',
              'track-$i.flac',
            ),
        ]);
      }
      var delivered = 0;
      var peakRows = 0;
      await for (final chunk in index.files(SafIndexedKind.audio)) {
        peakRows = math.max(peakRows, chunk.length);
        delivered += chunk.length;
      }
      final bytes = await index.physicalBytes();
      final inspection = sqlite.sqlite3.open(
        index.databasePath,
        mode: sqlite.OpenMode.readOnly,
      );
      try {
        final plan = inspection
            .select('EXPLAIN QUERY PLAN ${SafScanIndex.fileReadSql}', [
              SafIndexedKind.audio.index,
              0,
              0x1fffffffffffff,
            ])
            .map((row) => row['detail'])
            .join('\n');
        expect(plan, contains('nodes_files'));
        expect(plan, isNot(contains('TEMP B-TREE')));
      } finally {
        inspection.close();
      }
      expect(delivered, count);
      expect(peakRows, 128);
      expect(bytes, lessThanOrEqualTo(index.maxDatabaseBytes));
      // 这是实际文件大小和分块保留行数，不把它伪称进程RSS测量。
      print(
        'F22_INDEX_METRICS rows=$delivered bytes=$bytes peakChunkRows=$peakRows',
      );
    } finally {
      await index.close();
    }
    expect(await parent.list().isEmpty, isTrue);
  });

  test('小配额溢出明确失败且关闭后不残留数据库或日志', () async {
    const limit = 64 * 1024;
    final index = await SafScanIndex.create(
      temporaryParent: parent.path,
      maxDatabaseBytes: limit,
    );
    try {
      await expectLater(() async {
        for (int start = 0; start < 4096; start += 128) {
          await index.addChildren('Artist/Album', [
            for (int i = start; i < start + 128; i += 1)
              _entry(
                'content://provider/tree/music/document/track-$i-long-file-name.flac',
                'track-$i-long-file-name.flac',
              ),
          ]);
        }
      }(), throwsA(isA<SafScanIndexException>()));
      expect(await index.physicalBytes(), lessThanOrEqualTo(limit));
    } finally {
      await index.close();
    }
    expect(await parent.list().isEmpty, isTrue);
  });
}

AndroidSafTreeEntry _entry(String uri, String name, {bool directory = false}) =>
    AndroidSafTreeEntry(
      uri: uri,
      displayName: name,
      mimeType: null,
      isDirectory: directory,
      isFile: !directory,
    );
