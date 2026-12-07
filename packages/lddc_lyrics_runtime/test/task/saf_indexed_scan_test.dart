import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:lddc_lyrics_runtime/lddc_lyrics_runtime.dart';
import 'package:lddc_lyrics_runtime/src/task/saf_scan_index.dart';
import 'package:test/test.dart';

void main() {
  late Directory temporaryParent;
  setUp(() async {
    temporaryParent = await Directory.systemTemp.createTemp(
      'lddc-indexed-scan-',
    );
  });
  tearDown(() async {
    await temporaryParent.delete(recursive: true);
  });

  AndroidSafLocalMatchGetInfosUseCase useCase(
    _Tree tree,
    _Content content,
    _Metadata metadata, {
    int? quota,
  }) => AndroidSafLocalMatchGetInfosUseCase(
    treePort: tree,
    contentPort: content,
    audioMetadataPort: metadata,
    indexFactory: () => SafScanIndex.create(
      temporaryParent: temporaryParent.path,
      maxDatabaseBytes: quota ?? SafScanIndex.defaultMaxDatabaseBytes,
    ),
  );
  const root = AndroidSafTreeToken(
    uri: 'content://tree/root',
    displayName: '音乐',
  );

  test('二十份CUE全树回退查找共用索引，每个目录只打开一次', () async {
    final tree = _Tree({
      root.uri: [
        for (int i = 0; i < 20; i += 1) _entry('content://cue/$i', '$i.cue'),
        _entry('content://dir/album', 'Album', directory: true),
      ],
      'content://dir/album': [_entry('content://audio/disc', 'Disc.flac')],
    });
    final content = _Content({
      for (int i = 0; i < 20; i += 1)
        'content://cue/$i': _cue('wrong/path/Disc.wav', 'Track $i'),
    });
    final result = await useCase(
      tree,
      content,
      _Metadata(),
    ).run(rootTree: root);
    expect(result.errors, isEmpty);
    expect(result.entries.length, 20);
    expect(result.entries.every((entry) => entry.songInfo.fromCue), isTrue);
    expect(
      result.entries.every(
        (entry) => entry.displayPath == '音乐/Album/Disc.flac',
      ),
      isTrue,
    );
    expect(tree.opens, {root.uri: 1, 'content://dir/album': 1});
    expect(tree.active, 0);
    expect(await temporaryParent.list().isEmpty, isTrue);
  });

  test('暂停删除索引，恢复重放排除效果但不重复输出CUE歌曲', () async {
    final tree = _Tree({
      root.uri: [
        _entry('content://cue/album', '00.cue'),
        _entry('content://audio/disc', '1.flac'),
        _entry('content://audio/extra-2', '2.mp3'),
        _entry('content://audio/extra-3', '3.mp3'),
      ],
    });
    final content = _Content({
      'content://cue/album': _cue('1.flac', 'Cue Track'),
    });
    final metadata = _Metadata();
    final scanner = useCase(tree, content, metadata);
    final token = LocalMatchCancellationToken();
    final first = await scanner.run(
      rootTree: root,
      cancellationToken: token,
      onProgress: (progress) {
        if (progress.text.startsWith('解析歌曲文件')) token.cancel();
      },
    );
    expect(first.cancelled, isTrue);
    expect(first.entries.single.songInfo.fromCue, isTrue);
    expect(first.checkpoint!.stage, AndroidSafScanStage.audioParsing);
    expect(first.checkpoint!.lastAudioId, 0);
    expect(await temporaryParent.list().isEmpty, isTrue);

    final second = await scanner.run(
      rootTree: root,
      checkpoint: first.checkpoint,
    );
    expect(second.cancelled, isFalse);
    expect(second.entries.length, 2);
    expect(second.entries.every((entry) => !entry.songInfo.fromCue), isTrue);
    expect(
      [
        ...first.entries,
        ...second.entries,
      ].map((entry) => entry.songInfo.path).toSet().length,
      3,
    );
    expect(content.reads, 2);
    expect(tree.opens, {root.uri: 2});
    expect(tree.active, 0);
    expect(await temporaryParent.list().isEmpty, isTrue);
  });

  test('建索引时取消不会开始解析或打开下个目录，退出清理临时索引', () async {
    final token = LocalMatchCancellationToken();
    final tree = _Tree({
      root.uri: [_entry('content://dir/later', 'later', directory: true)],
    })..beforeChunk = token.cancel;
    final content = _Content({});
    final metadata = _Metadata();
    final result = await useCase(
      tree,
      content,
      metadata,
    ).run(rootTree: root, cancellationToken: token);
    expect(result.cancelled, isTrue);
    expect(result.entries, isEmpty);
    expect(content.reads, 0);
    expect(metadata.reads, 0);
    expect(tree.opens, {root.uri: 1});
    expect(tree.active, 0);
    expect(await temporaryParent.list().isEmpty, isTrue);
  });

  test('条目回调抛错保留原错误并清理索引', () async {
    final failure = StateError('受控消费者失败');
    final tree = _Tree({
      root.uri: [_entry('content://audio/song', 'song.mp3')],
    });
    await expectLater(
      useCase(tree, _Content({}), _Metadata()).run(
        rootTree: root,
        collectEntries: false,
        onEntries: (_) => throw failure,
      ),
      throwsA(same(failure)),
    );
    expect(tree.active, 0);
    expect(await temporaryParent.list().isEmpty, isTrue);
  });

  test('满批回调的Exception必须终止作业，不能当作坏歌曲吞掉', () async {
    final failure = Exception('受控批量消费者失败');
    final tree = _Tree({
      root.uri: [
        for (int i = 0; i < 64; i += 1) _entry('content://audio/$i', '$i.mp3'),
      ],
    });
    await expectLater(
      useCase(tree, _Content({}), _Metadata()).run(
        rootTree: root,
        collectEntries: false,
        onEntries: (_) => throw failure,
      ),
      throwsA(same(failure)),
    );
    expect(tree.active, 0);
    expect(await temporaryParent.list().isEmpty, isTrue);
  });

  test('索引配额错误终止整个扫描，不能伪装为坏目录继续输出半批', () async {
    final tree = _Tree({
      root.uri: [
        for (int i = 0; i < 1000; i += 1)
          _entry(
            'content://provider/tree/root/document/long-track-$i.flac',
            'long-track-$i.flac',
          ),
      ],
    });
    final metadata = _Metadata();
    await expectLater(
      useCase(
        tree,
        _Content({}),
        metadata,
        quota: 64 * 1024,
      ).run(rootTree: root),
      throwsA(isA<SafScanIndexException>()),
    );
    expect(metadata.reads, 0);
    expect(tree.active, 0);
    expect(await temporaryParent.list().isEmpty, isTrue);
  });
}

String _cue(String file, String title) =>
    'FILE "$file" WAVE\n  TRACK 01 AUDIO\n    TITLE "$title"\n    INDEX 01 00:00:00';

AndroidSafTreeEntry _entry(String uri, String name, {bool directory = false}) =>
    AndroidSafTreeEntry(
      uri: uri,
      displayName: name,
      mimeType: null,
      isDirectory: directory,
      isFile: !directory,
    );

final class _Tree implements AndroidSafTreePort {
  _Tree(this.children);
  final Map<String, List<AndroidSafTreeEntry>> children;
  final opens = <String, int>{};
  int active = 0;
  void Function()? beforeChunk;
  @override
  Stream<List<AndroidSafTreeEntry>> listChildren({
    required String uri,
    int chunkSize = 128,
  }) async* {
    opens.update(uri, (count) => count + 1, ifAbsent: () => 1);
    active += 1;
    try {
      final entries = children[uri] ?? const <AndroidSafTreeEntry>[];
      for (int start = 0; start < entries.length; start += chunkSize) {
        beforeChunk?.call();
        yield entries.sublist(
          start,
          math.min(start + chunkSize, entries.length),
        );
      }
    } finally {
      active -= 1;
    }
  }

  @override
  Future<List<AndroidSafPersistedTree>> listPersistedTrees() async => [];
  @override
  Future<AndroidSafTreeToken> pickTree({String? initialUri}) =>
      throw UnimplementedError();
  @override
  Future<void> releaseTreePermission(String uri) async {}

  @override
  Future<void> persistTreePermission(String uri) async {}
  @override
  Future<AndroidSafWriteDocumentResult> writeDocument({
    required String treeUri,
    required List<String> directorySegments,
    required String displayName,
    required String mimeType,
    required Uint8List bytes,
  }) => throw UnimplementedError();
}

final class _Content implements AndroidSafContentPort {
  _Content(this.texts);
  final Map<String, String> texts;
  int reads = 0;
  @override
  Future<Uint8List> readBytes(String uri, {int? maxBytes}) async {
    reads += 1;
    return Uint8List.fromList(texts[uri]!.codeUnits);
  }
}

final class _Metadata implements AndroidSafAudioMetadataPort {
  int reads = 0;
  @override
  Future<AndroidSafAudioMetadata> readMetadata({
    required String uri,
    String? nameHint,
  }) async {
    reads += 1;
    return AndroidSafAudioMetadata(
      nameHint: nameHint ?? 'audio',
      title: nameHint,
      artist: null,
      album: null,
      durationMs: 1000,
      trackNumber: null,
      cuesheet: null,
    );
  }
}
