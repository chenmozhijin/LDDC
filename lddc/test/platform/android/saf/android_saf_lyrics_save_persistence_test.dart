import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lddc/src/platform/android/saf/android_saf_lyrics_save_persistence.dart';
import 'package:lddc_lyrics_core/lddc_lyrics_core.dart';
import 'package:lddc_lyrics_runtime/lddc_lyrics_runtime.dart';

const songTree =
    'content://com.android.externalstorage.documents/tree/primary%3AMusic';
const saveTree =
    'content://com.android.externalstorage.documents/tree/primary%3ALyrics';
const nestedSong = '$songTree/document/opaque-a';
LyricsSavePlan plan({
  LocalMatchSaveMode mode = LocalMatchSaveMode.song,
  LocalMatchFileNameMode name = LocalMatchFileNameMode.formatBySong,
  String source = nestedSong,
  String relativePath = 'Album/a.mp3',
  String? title = 'Local',
  bool cue = false,
  String? root = songTree,
  String? destination = saveTree,
  SongInfo? cloud = const SongInfo(source: Source.qm, title: 'Cloud'),
}) => LyricsSavePlanner.planLocalMatch(
  directoryMode: mode,
  fileNameMode: name,
  localInfo: SongInfo(
    source: Source.local,
    path: source,
    title: title,
    fromCue: cue,
  ),
  lyricsInfo: cloud,
  lyricsFormat: LyricsFormat.lineByLineLrc,
  fileNameFormat: '%<title>',
  lyricLangs: const ['orig'],
  saveRootPath: destination,
  songRootPath: root,
  safRelativePath: relativePath,
  songTreeLabel: 'Music',
  saveTreeLabel: 'Lyrics',
  allowLyricsPlaceholder: false,
);

void main() {
  Uint8List bytes() => Uint8List.fromList([1, 2, 3]);
  for (final mode in LocalMatchSaveMode.values) {
    for (final name in LocalMatchFileNameMode.values) {
      test('预览/存在查询/执行同一目标：$mode / $name', () async {
        final planned = plan(mode: mode, name: name);
        final expected = switch (name) {
          LocalMatchFileNameMode.song => 'a.lrc',
          LocalMatchFileNameMode.formatBySong => 'Local.lrc',
          LocalMatchFileNameMode.formatByLyrics => 'Cloud.lrc',
        };
        final target = planned.target! as SafDocumentTarget;
        final fake = _FakeTreePort();
        final persistence = AndroidSafLyricsSavePersistence(treePort: fake);
        expect(planned.fileName, expected);
        expect(
          target.target.treeUri,
          mode == LocalMatchSaveMode.song ? songTree : saveTree,
        );
        expect(
          target.target.directorySegments,
          mode == LocalMatchSaveMode.specify ? isEmpty : ['Album'],
        );
        expect(await persistence.exists(target: target), isFalse);
        final outcome = await persistence.saveBytes(
          target: target,
          bytes: bytes(),
        );
        expect(fake.writes.single.name, expected);
        expect(fake.writes.single.tree, target.target.treeUri);
        expect(fake.writes.single.segments, target.target.directorySegments);
        expect(await persistence.exists(target: target), isTrue);
        expect(outcome.displayPath, planned.displayPath);
      });
    }
    test('CUE 源文件名模式包含唱片目录：$mode', () async {
      final planned = plan(
        mode: mode,
        name: LocalMatchFileNameMode.song,
        relativePath: 'Album/Disc.flac',
        title: 'Cue Track',
        cue: true,
      );
      final fake = _FakeTreePort();
      await AndroidSafLyricsSavePersistence(
        treePort: fake,
      ).saveBytes(target: planned.target!, bytes: bytes());
      expect(fake.writes.single.name, 'Cue Track.lrc');
      expect(
        fake.writes.single.segments,
        mode == LocalMatchSaveMode.specify ? ['Disc'] : ['Album', 'Disc'],
      );
    });
    test('没有标题时使用扫描到的文件名：$mode', () async {
      final planned = plan(mode: mode, title: null);
      expect(planned.fileName, 'a.lrc');
      final fake = _FakeTreePort();
      await AndroidSafLyricsSavePersistence(
        treePort: fake,
      ).saveBytes(target: planned.target!, bytes: bytes());
      expect(fake.writes.single.name, 'a.lrc');
    });
    test('云端标题不改变本地目录：$mode', () {
      final planned = plan(
        mode: mode,
        name: LocalMatchFileNameMode.formatByLyrics,
      );
      expect(planned.fileName, 'Cloud.lrc');
      expect(
        (planned.target! as SafDocumentTarget).target.directorySegments,
        mode == LocalMatchSaveMode.specify ? isEmpty : ['Album'],
      );
    });
  }
  test('搜索直接规划所选树根', () async {
    final planned = LyricsSavePlanner.planSearch(
      folder: saveTree,
      treeLabel: 'Lyrics',
      fileNameFormat: '%<title>',
      songInfo: const SongInfo(source: Source.qm, title: 'Remote'),
      lyricLangs: const ['orig'],
      lyricsFormat: LyricsFormat.lineByLineLrc,
    );
    final fake = _FakeTreePort();
    final outcome = await AndroidSafLyricsSavePersistence(
      treePort: fake,
    ).saveText(target: planned.target!, text: 'text');
    expect(fake.writes.single.segments, isEmpty);
    expect(fake.writes.single.name, 'Remote.lrc');
    expect(outcome.displayPath, 'Lyrics/Remote.lrc');
  });
  test('树根下歌曲写树根', () {
    final target = plan(relativePath: 'a.mp3').target! as SafDocumentTarget;
    expect(target.target.directorySegments, isEmpty);
  });
  test('mirror 保存树与歌曲树相同时仍保持层级', () {
    final target =
        plan(mode: LocalMatchSaveMode.mirror, destination: songTree).target!
            as SafDocumentTarget;
    expect(target.target.treeUri, songTree);
    expect(target.target.directorySegments, ['Album']);
  });
  for (final mode in [LocalMatchSaveMode.song, LocalMatchSaveMode.mirror]) {
    test('不同 provider 同名 id 不产生可写目标：$mode', () {
      final result = plan(
        mode: mode,
        source: nestedSong.replaceFirst(
          'com.android.externalstorage.documents',
          'other.documents',
        ),
      );
      expect(result.target, isNull);
      expect(result.errorCode, LyricsSavePlanErrorCode.songOutsideRoot);
    });
  }
  test('缺少保存树不产生可写目标', () {
    for (final mode in [
      LocalMatchSaveMode.mirror,
      LocalMatchSaveMode.specify,
    ]) {
      expect(
        plan(mode: mode, destination: null).errorCode,
        LyricsSavePlanErrorCode.missingSaveRoot,
      );
    }
  });
  test('子目录授权的查询与写入保留原 tree 身份', () async {
    final selected = safDocumentUri(
      treeUri: songTree,
      documentId: 'primary:Music/Album',
    )!;
    final target = plan(root: selected, relativePath: 'Sub/a.mp3').target!;
    final fake = _FakeTreePort();
    final persistence = AndroidSafLyricsSavePersistence(treePort: fake);
    await persistence.saveBytes(target: target, bytes: bytes());
    expect(await persistence.exists(target: target), isTrue);
    expect(Uri.parse(fake.queries.last).pathSegments[1], 'primary:Music');
    expect(fake.writes.single.tree, selected);
    expect(fake.writes.single.segments, ['Sub']);
  });
  test('同名目录也视为冲突', () async {
    final target = plan().target! as SafDocumentTarget;
    final fake = _FakeTreePort();
    fake.children[fake.prepareDirectory(target.target)] = [
      const AndroidSafTreeEntry(
        uri: 'content://directory',
        displayName: 'Local.lrc',
        mimeType: null,
        isDirectory: true,
        isFile: false,
      ),
    ];
    expect(
      await AndroidSafLyricsSavePersistence(
        treePort: fake,
      ).exists(target: target),
      isTrue,
    );
  });
  test('存在性查询隔离目录，连续查询能观察外部删除', () async {
    final fake = _FakeTreePort();
    final persistence = AndroidSafLyricsSavePersistence(treePort: fake);
    final target = plan().target!;
    await persistence.saveBytes(target: target, bytes: bytes());
    expect(await persistence.exists(target: target), isTrue);
    final other = plan(relativePath: 'Other/a.mp3').target!;
    expect(await persistence.exists(target: other), isFalse);
    fake.children.clear();
    expect(await persistence.exists(target: target), isFalse);
  });
  test('权限或 provider 故障不能伪装成目标不存在', () async {
    final fake = _FakeTreePort()
      ..queryError = PlatformException(code: 'permission_denied');
    final persistence = AndroidSafLyricsSavePersistence(treePort: fake);
    await expectLater(
      persistence.exists(target: plan().target!),
      throwsA(same(fake.queryError)),
    );
    expect(fake.writes, isEmpty);
  });
  test('provider 明确报告目录不存在时允许首次保存预检', () async {
    final fake = _FakeTreePort()
      ..queryError = const AndroidSafDirectoryNotFoundException(
        'content://missing',
      );
    expect(
      await AndroidSafLyricsSavePersistence(
        treePort: fake,
      ).exists(target: plan().target!),
      isFalse,
    );
    expect(fake.writes, isEmpty);
  });
  test('存在性查询只保留单页，能查到后续页面', () async {
    final fake = _FakeTreePort();
    final target = plan().target! as SafDocumentTarget;
    final directory = fake.prepareDirectory(target.target);
    fake.children[directory] = List.generate(
      257,
      (i) => AndroidSafTreeEntry(
        uri: 'content://file/$i',
        displayName: i == 256 ? 'Local.lrc' : '$i.txt',
        mimeType: null,
        isDirectory: false,
        isFile: true,
      ),
    );
    expect(
      await AndroidSafLyricsSavePersistence(
        treePort: fake,
      ).exists(target: target),
      isTrue,
    );
    expect(fake.offsets, [0, 0, 128, 256]);
  });
  test('provider 调整输出名称时返回真实可读落点和正确 MIME', () async {
    final fake = _FakeTreePort()..actualName = 'Renamed.lrc';
    final outcome = await AndroidSafLyricsSavePersistence(
      treePort: fake,
    ).saveBytes(target: plan().target!, bytes: bytes());
    expect(outcome.displayPath, 'Music/Album/Renamed.lrc');
    expect(outcome.path, endsWith('/Renamed.lrc'));
    expect(fake.writes.single.mime, lyricsMimeTypeForName('Local.lrc'));
  });
  test('SAF 端口拒绝本地目标', () async {
    final fake = _FakeTreePort();
    await expectLater(
      AndroidSafLyricsSavePersistence(
        treePort: fake,
      ).saveBytes(target: LocalFileTarget('lyrics.lrc'), bytes: bytes()),
      throwsArgumentError,
    );
    expect(fake.writes, isEmpty);
  });
}

// 只记录边界输入与 provider 返回，不复制生产规划算法。
class _FakeTreePort implements AndroidSafTreePort {
  final writes =
      <({String tree, List<String> segments, String name, String mime})>[];
  final children = <String, List<AndroidSafTreeEntry>>{};
  final queries = <String>[];
  final offsets = <int>[];
  Object? queryError;
  String? actualName;

  String prepareDirectory(AndroidSafSaveTarget target) {
    var parent = target.treeUri;
    for (final segment in target.directorySegments) {
      final entries = children.putIfAbsent(parent, () => []);
      final matches = entries.where((entry) => entry.displayName == segment);
      if (matches.isNotEmpty) {
        parent = matches.single.uri;
        continue;
      }
      // 文档 ID 由夹具单独分配，目录名不属于 ID。
      final child = safDocumentUri(
        treeUri: target.treeUri,
        documentId: 'fixture-directory-${children.length}',
      )!;
      entries.add(
        AndroidSafTreeEntry(
          uri: child,
          displayName: segment,
          mimeType: null,
          isDirectory: true,
          isFile: false,
        ),
      );
      parent = child;
    }
    return parent;
  }

  @override
  Future<AndroidSafWriteDocumentResult> writeDocument({
    required String treeUri,
    required List<String> directorySegments,
    required String displayName,
    required String mimeType,
    required Uint8List bytes,
  }) async {
    writes.add((
      tree: treeUri,
      segments: List.of(directorySegments),
      name: displayName,
      mime: mimeType,
    ));
    final directory = prepareDirectory(
      AndroidSafSaveTarget(
        treeUri: treeUri,
        directorySegments: directorySegments,
        treeLabel: '',
      ),
    );
    final name = actualName ?? displayName;
    final uri = '$directory/$name';
    (children[directory] ??= []).add(
      AndroidSafTreeEntry(
        uri: uri,
        displayName: name,
        mimeType: mimeType,
        isDirectory: false,
        isFile: true,
      ),
    );
    return AndroidSafWriteDocumentResult(uri: uri, displayName: name);
  }

  @override
  Stream<List<AndroidSafTreeEntry>> listChildren({
    required String uri,
    int chunkSize = 128,
  }) async* {
    queries.add(uri);
    if (queryError != null) throw queryError!;
    final entries = children[uri] ?? [];
    for (int offset = 0; offset < entries.length; offset += chunkSize) {
      offsets.add(offset);
      yield entries.sublist(
        offset,
        (offset + chunkSize).clamp(0, entries.length),
      );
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
}
