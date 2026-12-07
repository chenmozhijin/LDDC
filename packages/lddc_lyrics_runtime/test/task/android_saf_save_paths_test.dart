import 'package:test/test.dart';
import 'package:lddc_lyrics_runtime/lddc_lyrics_runtime.dart';

void main() {
  const String songTree =
      'content://com.android.externalstorage.documents/tree/primary%3AMusic';
  const String saveTree =
      'content://com.android.externalstorage.documents/tree/primary%3ALyrics';
  const String nestedSongUri =
      'content://com.android.externalstorage.documents/tree/primary%3AMusic/document/primary%3AMusic%2FAlbum%2Fa.mp3';
  const String rootLevelSongUri =
      'content://com.android.externalstorage.documents/tree/primary%3AMusic/document/primary%3AMusic%2Fb.mp3';
  const String outsideTreeSongUri =
      'content://com.android.externalstorage.documents/tree/primary%3AOther/document/opaque-c';
  const String opaqueNestedSongUri =
      'content://com.android.externalstorage.documents/tree/primary%3AMusic/document/doc-97bd1';

  group('safDocumentIdOf', () {
    test('文档 URI 取第 4 段并与平台 getDocumentId 一致', () {
      expect(safDocumentIdOf(nestedSongUri), 'primary:Music/Album/a.mp3');
    });

    test('树根 URI 取第 2 段', () {
      expect(safDocumentIdOf(songTree), 'primary:Music');
    });

    test('非 SAF 路径与空值返回 null', () {
      expect(safDocumentIdOf(null), isNull);
      expect(safDocumentIdOf('  '), isNull);
      expect(safDocumentIdOf(r'D:\music\a.mp3'), isNull);
    });

    test('形似 SAF 的其他协议和损坏 URI 不会成为保存位置', () {
      expect(safDocumentIdOf('https://provider/tree/root'), isNull);
      expect(safDocumentIdOf('file:///tree/root'), isNull);
      expect(safDocumentIdOf('content:///tree/root'), isNull);
      expect(safDocumentIdOf('content://[bad/tree/root'), isNull);
    });
  });

  group('safDirectoryUri', () {
    test('空层级返回树根 URI', () {
      expect(
        safDirectoryUri(treeUri: songTree, directorySegments: const <String>[]),
        songTree,
      );
    });

    test('相对层级拼成树内文档 URI，含 / 的文档 id 保持单一段', () {
      final String? directoryUri = safDirectoryUri(
        treeUri: songTree,
        directorySegments: const <String>['Album', 'Disc 1'],
      );

      // 关键不变量：构造出的目录 URI 能被同一套解析逻辑还原回原文档 id（原生侧同样解析），
      // 因此含 '/' 的文档 id 必须保持为单个路径段。
      expect(safDocumentIdOf(directoryUri), 'primary:Music/Album/Disc 1');
      expect(directoryUri, contains('%2FAlbum%2FDisc%201'));
      expect(
        directoryUri,
        startsWith('content://com.android.externalstorage.documents/tree/'),
      );
    });

    test('非 content URI 无法构造', () {
      expect(
        safDirectoryUri(
          treeUri: r'D:\music',
          directorySegments: const <String>['Album'],
        ),
        isNull,
      );
    });

    test('即使目录层级为空也拒绝伪造树根', () {
      expect(
        safDirectoryUri(
          treeUri: 'https://provider/tree/root',
          directorySegments: const [],
        ),
        isNull,
      );
    });

    test('选中子目录后保留原授权树 id，只改变 document id', () {
      final uri = safDirectoryUri(
        treeUri: nestedSongUri.replaceFirst('a.mp3', 'Sub'),
        directorySegments: const ['Disc'],
      );
      expect(uri, isNotNull);
      final segments = Uri.parse(uri!).pathSegments;
      expect(segments[1], 'primary:Music');
      expect(segments[3], 'primary:Music/Album/Sub/Disc');
    });

    test('拒绝会逃出目标目录的点段，不把它当作普通子目录', () {
      for (final segment in ['', '.', '..', 'Album/Other', 'bad\u0000name']) {
        expect(
          safDirectoryUri(treeUri: songTree, directorySegments: [segment]),
          isNull,
          reason: '不安全的目录段：$segment',
        );
      }
    });
  });

  group('resolveAndroidSafSaveTarget', () {
    test('song 模式写到歌曲所在目录', () {
      final AndroidSafSaveTargetResult result = resolveAndroidSafSaveTarget(
        saveMode: LocalMatchSaveMode.song,
        songPath: '$songTree/document/opaque-a',
        songTreeUri: songTree,
        songRelativePath: 'Album/a.mp3',
        saveTreeUri: null,
        songTreeLabel: 'Music',
      );

      expect(result.failure, isNull);
      expect(result.target!.treeUri, songTree);
      expect(result.target!.directorySegments, <String>['Album']);
      expect(result.target!.directoryLabel, 'Music/Album');
    });

    test('song 模式下位于树根的歌曲写树根', () {
      final AndroidSafSaveTargetResult result = resolveAndroidSafSaveTarget(
        saveMode: LocalMatchSaveMode.song,
        songPath: rootLevelSongUri,
        songTreeUri: songTree,
        songRelativePath: 'b.mp3',
        saveTreeUri: null,
        songTreeLabel: 'Music',
      );

      expect(result.target!.directorySegments, isEmpty);
      expect(result.target!.directoryLabel, 'Music');
    });

    test('mirror 模式写到保存根并保留歌曲相对层级', () {
      final AndroidSafSaveTargetResult result = resolveAndroidSafSaveTarget(
        saveMode: LocalMatchSaveMode.mirror,
        songPath: nestedSongUri,
        songTreeUri: songTree,
        songRelativePath: 'Album/a.mp3',
        saveTreeUri: saveTree,
        saveTreeLabel: 'Lyrics',
      );

      expect(result.target!.treeUri, saveTree);
      expect(result.target!.directorySegments, <String>['Album']);
      expect(result.target!.directoryLabel, 'Lyrics/Album');
    });

    test('mirror 保存根就是歌曲树时与 song 等价', () {
      final AndroidSafSaveTargetResult result = resolveAndroidSafSaveTarget(
        saveMode: LocalMatchSaveMode.mirror,
        songPath: nestedSongUri,
        songTreeUri: songTree,
        songRelativePath: 'Album/a.mp3',
        saveTreeUri: songTree,
        songTreeLabel: 'Music',
      );

      expect(result.target!.treeUri, songTree);
      expect(result.target!.directorySegments, <String>['Album']);
    });

    test('provider 不透明文档 id 按扫描目录规划 song 和 mirror', () {
      for (final LocalMatchSaveMode mode in [
        LocalMatchSaveMode.song,
        LocalMatchSaveMode.mirror,
      ]) {
        final result = resolveAndroidSafSaveTarget(
          saveMode: mode,
          songPath: opaqueNestedSongUri,
          songTreeUri: songTree,
          songRelativePath: 'Album/Disc 1/song.flac',
          saveTreeUri: saveTree,
        );
        expect(result.target, isNotNull);
        expect(result.target!.directorySegments, ['Album', 'Disc 1']);
      }
    });

    test('不安全的 provider 名称不能进入授权树目标路径', () {
      for (final String path in [
        'Album/../song.mp3',
        'Album/nested/name.mp3',
        'Album\\nested.mp3',
      ]) {
        final result = resolveAndroidSafSaveTarget(
          saveMode: LocalMatchSaveMode.song,
          songPath: opaqueNestedSongUri,
          songTreeUri: songTree,
          songRelativePath: path,
          saveTreeUri: null,
        );
        expect(result.target, isNull, reason: path);
      }
    });

    test('specify 模式扁平写到保存根', () {
      final AndroidSafSaveTargetResult result = resolveAndroidSafSaveTarget(
        saveMode: LocalMatchSaveMode.specify,
        songPath: nestedSongUri,
        songTreeUri: songTree,
        songRelativePath: 'Album/a.mp3',
        saveTreeUri: saveTree,
        saveTreeLabel: 'Lyrics',
      );

      expect(result.target!.treeUri, saveTree);
      expect(result.target!.directorySegments, isEmpty);
      expect(result.target!.directoryLabel, 'Lyrics');
    });

    test('mirror/specify 缺保存根时报 missingSaveTree', () {
      for (final LocalMatchSaveMode mode in <LocalMatchSaveMode>[
        LocalMatchSaveMode.mirror,
        LocalMatchSaveMode.specify,
      ]) {
        final AndroidSafSaveTargetResult result = resolveAndroidSafSaveTarget(
          saveMode: mode,
          songPath: nestedSongUri,
          songTreeUri: songTree,
          songRelativePath: 'Album/a.mp3',
          saveTreeUri: null,
        );
        expect(result.target, isNull);
        expect(result.failure, AndroidSafSaveTargetFailure.missingSaveTree);
      }
    });

    test('歌曲不在授权树内时报 songOutsideTree', () {
      final AndroidSafSaveTargetResult result = resolveAndroidSafSaveTarget(
        saveMode: LocalMatchSaveMode.song,
        songPath: outsideTreeSongUri,
        songTreeUri: songTree,
        songRelativePath: 'Album/a.mp3',
        saveTreeUri: null,
      );

      expect(result.target, isNull);
      expect(result.failure, AndroidSafSaveTargetFailure.songOutsideTree);
    });

    test('本地路径报 unknownSongPath', () {
      final AndroidSafSaveTargetResult result = resolveAndroidSafSaveTarget(
        saveMode: LocalMatchSaveMode.song,
        songPath: r'D:\music\a.mp3',
        songTreeUri: songTree,
        songRelativePath: 'Album/a.mp3',
        saveTreeUri: null,
      );

      expect(result.target, isNull);
      expect(result.failure, AndroidSafSaveTargetFailure.unknownSongPath);
    });

    test('文档 id 相同也不能把其他 provider 当成歌曲授权树', () {
      final result = resolveAndroidSafSaveTarget(
        saveMode: LocalMatchSaveMode.song,
        songPath: nestedSongUri.replaceFirst(
          'com.android.externalstorage.documents',
          'other.documents',
        ),
        songTreeUri: songTree,
        songRelativePath: 'Album/a.mp3',
        saveTreeUri: null,
      );
      expect(result.target, isNull);
      expect(result.failure, AndroidSafSaveTargetFailure.songOutsideTree);
    });

    test('缺少扫描路径时不能默认写入树根', () {
      final result = resolveAndroidSafSaveTarget(
        saveMode: LocalMatchSaveMode.song,
        songPath:
            'content://com.android.externalstorage.documents/'
            'tree/primary%3AMusic/document/unrelated-id',
        songTreeUri: songTree,
        songRelativePath: null,
        saveTreeUri: null,
      );
      expect(result.target, isNull);
    });

    test('mirror 和 specify 拒绝非 SAF 保存根', () {
      for (final mode in [
        LocalMatchSaveMode.mirror,
        LocalMatchSaveMode.specify,
      ]) {
        final result = resolveAndroidSafSaveTarget(
          saveMode: mode,
          songPath: nestedSongUri,
          songTreeUri: songTree,
          songRelativePath: 'Album/a.mp3',
          saveTreeUri: 'https://provider/tree/root',
        );
        expect(result.target, isNull);
        expect(result.failure, AndroidSafSaveTargetFailure.missingSaveTree);
      }
    });

    test('树内文档带父目录点段时不推导可写目录', () {
      expect(
        resolveAndroidSafSaveTarget(
          saveMode: LocalMatchSaveMode.song,
          songPath: nestedSongUri,
          songTreeUri: songTree,
          songRelativePath: '../a.mp3',
          saveTreeUri: null,
        ).target,
        isNull,
      );
    });

    test('保存目标固定目录快照，调用方不能在预检后改写落点', () {
      final segments = ['Album'];
      final target = AndroidSafSaveTarget(
        treeUri: saveTree,
        directorySegments: segments,
        treeLabel: 'Lyrics',
      );
      segments[0] = 'Other';
      expect(target.directorySegments, ['Album']);
      expect(
        () => target.directorySegments.add('Other'),
        throwsUnsupportedError,
      );
    });
  });
}
