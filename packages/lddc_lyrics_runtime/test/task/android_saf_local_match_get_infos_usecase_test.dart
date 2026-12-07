import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:lddc_lyrics_runtime/lddc_lyrics_runtime.dart';

void main() {
  group('AndroidSafLocalMatchGetInfosUseCase', () {
    test('子目录里的 CUE 也能拼出可读位置', () async {
      // 覆盖"CUE 位于子目录"时的展示路径分支：dirname 非空时要把目录拼进去。
      const String rootUri = 'content://tree/root';
      const String albumUri = 'content://doc/album-dir';
      const String cueUri = 'content://doc/album/disc.cue';
      const String discUri = 'content://doc/album/disc.flac';
      final _FakeAndroidSafTreePort treePort = _FakeAndroidSafTreePort(
        childrenByUri: <String, List<AndroidSafTreeEntry>>{
          rootUri: const <AndroidSafTreeEntry>[
            AndroidSafTreeEntry(
              uri: albumUri,
              displayName: 'Album',
              mimeType: 'vnd.android.document/directory',
              isDirectory: true,
              isFile: false,
            ),
          ],
          albumUri: const <AndroidSafTreeEntry>[
            AndroidSafTreeEntry(
              uri: cueUri,
              displayName: 'disc.cue',
              mimeType: 'text/plain',
              isDirectory: false,
              isFile: true,
            ),
            AndroidSafTreeEntry(
              uri: discUri,
              displayName: 'disc.flac',
              mimeType: 'audio/flac',
              isDirectory: false,
              isFile: true,
            ),
          ],
        },
        bytesByUri: <String, Uint8List>{},
      );
      final _FakeAndroidSafContentPort contentPort = _FakeAndroidSafContentPort(
        bytesByUri: <String, Uint8List>{
          cueUri: Uint8List.fromList(
            '''
FILE "disc.flac" WAVE
  TRACK 01 AUDIO
    TITLE "Nested Track"
    PERFORMER "Cue Artist"
    INDEX 01 00:00:00
'''
                .codeUnits,
          ),
        },
      );
      final _FakeAndroidSafAudioMetadataPort metadataPort =
          _FakeAndroidSafAudioMetadataPort(
            metadataByUri: const <String, AndroidSafAudioMetadata>{
              discUri: AndroidSafAudioMetadata(
                nameHint: 'disc.flac',
                title: 'Disc',
                artist: 'Cue Artist',
                album: 'Cue Album',
                durationMs: 180000,
                trackNumber: 1,
                cuesheet: null,
              ),
            },
          );
      final AndroidSafLocalMatchGetInfosUseCase useCase =
          AndroidSafLocalMatchGetInfosUseCase(
            treePort: treePort,
            contentPort: contentPort,
            audioMetadataPort: metadataPort,
          );

      final AndroidSafLocalMatchGetInfosResult result = await useCase.run(
        rootTree: const AndroidSafTreeToken(uri: rootUri, displayName: 'root'),
      );

      expect(result.entries, hasLength(1));
      expect(result.entries.single.displayPath, 'root/Album/disc.flac');
      expect(result.entries.single.safRelativePath, 'Album/disc.flac');
    });

    test('多个嵌套目录中的外置 CUE 共用一次目录索引', () async {
      const String rootUri = 'content://tree/root';
      const String albumUri = 'content://doc/album';
      const String discAUri = 'content://doc/album/disc-a';
      const String discBUri = 'content://doc/album/disc-b';
      const String cueAUri = 'content://doc/album/disc-a/track-a.cue';
      const String cueBUri = 'content://doc/album/disc-b/track-b.cue';
      const String audioAUri = 'content://doc/album/disc-a/track-a.flac';
      const String audioBUri = 'content://doc/album/disc-b/track-b.flac';
      final _FakeAndroidSafTreePort treePort = _FakeAndroidSafTreePort(
        childrenByUri: <String, List<AndroidSafTreeEntry>>{
          rootUri: const <AndroidSafTreeEntry>[
            AndroidSafTreeEntry(
              uri: albumUri,
              displayName: 'Album',
              mimeType: 'vnd.android.document/directory',
              isDirectory: true,
              isFile: false,
            ),
          ],
          albumUri: const <AndroidSafTreeEntry>[
            AndroidSafTreeEntry(
              uri: discAUri,
              displayName: 'Disc A',
              mimeType: 'vnd.android.document/directory',
              isDirectory: true,
              isFile: false,
            ),
            AndroidSafTreeEntry(
              uri: discBUri,
              displayName: 'Disc B',
              mimeType: 'vnd.android.document/directory',
              isDirectory: true,
              isFile: false,
            ),
          ],
          discAUri: const <AndroidSafTreeEntry>[
            AndroidSafTreeEntry(
              uri: cueAUri,
              displayName: 'Track A.cue',
              mimeType: 'text/plain',
              isDirectory: false,
              isFile: true,
            ),
            AndroidSafTreeEntry(
              uri: audioAUri,
              displayName: 'Track A.flac',
              mimeType: 'audio/flac',
              isDirectory: false,
              isFile: true,
            ),
          ],
          discBUri: const <AndroidSafTreeEntry>[
            AndroidSafTreeEntry(
              uri: cueBUri,
              displayName: 'Track B.cue',
              mimeType: 'text/plain',
              isDirectory: false,
              isFile: true,
            ),
            AndroidSafTreeEntry(
              uri: audioBUri,
              displayName: 'Track B.flac',
              mimeType: 'audio/flac',
              isDirectory: false,
              isFile: true,
            ),
          ],
        },
        bytesByUri: <String, Uint8List>{},
      );
      final _FakeAndroidSafContentPort contentPort = _FakeAndroidSafContentPort(
        bytesByUri: <String, Uint8List>{
          cueAUri: Uint8List.fromList(
            'FILE "Track A.flac" WAVE\n  TRACK 01 AUDIO\n    TITLE "External Cue A"\n    INDEX 01 00:00:00'
                .codeUnits,
          ),
          cueBUri: Uint8List.fromList(
            'FILE "Track B.flac" WAVE\n  TRACK 01 AUDIO\n    TITLE "External Cue B"\n    INDEX 01 00:00:00'
                .codeUnits,
          ),
        },
      );
      final _FakeAndroidSafAudioMetadataPort metadataPort =
          _FakeAndroidSafAudioMetadataPort(
            metadataByUri: const <String, AndroidSafAudioMetadata>{
              audioAUri: AndroidSafAudioMetadata(
                nameHint: 'Track A.flac',
                title: 'Disc A',
                artist: 'Fixture Singer',
                album: 'Album',
                durationMs: 180000,
                trackNumber: 1,
                cuesheet: null,
              ),
              audioBUri: AndroidSafAudioMetadata(
                nameHint: 'Track B.flac',
                title: 'Disc B',
                artist: 'Fixture Singer',
                album: 'Album',
                durationMs: 180000,
                trackNumber: 1,
                cuesheet: null,
              ),
            },
          );
      final AndroidSafLocalMatchGetInfosResult result =
          await AndroidSafLocalMatchGetInfosUseCase(
            treePort: treePort,
            contentPort: contentPort,
            audioMetadataPort: metadataPort,
          ).run(rootTree: const AndroidSafTreeToken(uri: rootUri));

      expect(result.cancelled, isFalse);
      expect(result.errors, isEmpty);
      expect(
        result.entries.map((LocalMatchSongEntry entry) => entry.songInfo.title),
        unorderedEquals(<String>['External Cue A', 'External Cue B']),
      );
      expect(treePort.listCalls, <String, int>{
        rootUri: 1,
        albumUri: 1,
        discAUri: 1,
        discBUri: 1,
      });
      expect(metadataPort.readUris.toSet(), <String>{audioAUri, audioBUri});
      expect(treePort.activeSessions, 0);
    });

    test('先解析外部 cue 并排除已覆盖音频，再解析普通音频', () async {
      const String rootUri = 'content://tree/root';
      const String cueUri = 'content://doc/disc.cue';
      const String discUri = 'content://doc/disc.flac';
      const String extraUri = 'content://doc/extra.mp3';
      final _FakeAndroidSafTreePort treePort = _FakeAndroidSafTreePort(
        childrenByUri: <String, List<AndroidSafTreeEntry>>{
          rootUri: const <AndroidSafTreeEntry>[
            AndroidSafTreeEntry(
              uri: cueUri,
              displayName: 'disc.cue',
              mimeType: 'text/plain',
              isDirectory: false,
              isFile: true,
            ),
            AndroidSafTreeEntry(
              uri: discUri,
              displayName: 'disc.flac',
              mimeType: 'audio/flac',
              isDirectory: false,
              isFile: true,
            ),
            AndroidSafTreeEntry(
              uri: extraUri,
              displayName: 'extra.mp3',
              mimeType: 'audio/mpeg',
              isDirectory: false,
              isFile: true,
            ),
          ],
        },
        bytesByUri: <String, Uint8List>{},
      );
      final _FakeAndroidSafContentPort contentPort = _FakeAndroidSafContentPort(
        bytesByUri: <String, Uint8List>{
          cueUri: Uint8List.fromList(
            '''
FILE "disc.flac" WAVE
  TRACK 01 AUDIO
    TITLE "Cue Track 1"
    PERFORMER "Cue Artist"
    INDEX 01 00:00:00
  TRACK 02 AUDIO
    TITLE "Cue Track 2"
    PERFORMER "Cue Artist"
    INDEX 01 01:00:00
'''
                .codeUnits,
          ),
        },
      );
      final _FakeAndroidSafAudioMetadataPort metadataPort =
          _FakeAndroidSafAudioMetadataPort(
            metadataByUri: const <String, AndroidSafAudioMetadata>{
              discUri: AndroidSafAudioMetadata(
                nameHint: 'disc.flac',
                title: 'Disc',
                artist: 'Cue Artist',
                album: 'Cue Album',
                durationMs: 180000,
                trackNumber: 1,
                cuesheet: null,
              ),
              extraUri: AndroidSafAudioMetadata(
                nameHint: 'extra.mp3',
                title: 'Extra',
                artist: 'Extra Artist',
                album: 'Extra Album',
                durationMs: 200000,
                trackNumber: 7,
                cuesheet: null,
              ),
            },
          );
      final AndroidSafLocalMatchGetInfosUseCase useCase =
          AndroidSafLocalMatchGetInfosUseCase(
            treePort: treePort,
            contentPort: contentPort,
            audioMetadataPort: metadataPort,
          );
      final List<LocalMatchGetInfosProgress> progress =
          <LocalMatchGetInfosProgress>[];

      final AndroidSafLocalMatchGetInfosResult result = await useCase.run(
        rootTree: const AndroidSafTreeToken(uri: rootUri, displayName: 'root'),
        onProgress: progress.add,
      );

      expect(result.cancelled, isFalse);
      expect(result.errors, isEmpty);
      expect(result.entries, hasLength(3));
      expect(
        result.entries
            .where((LocalMatchSongEntry item) => item.songInfo.path == discUri)
            .length,
        2,
      );
      expect(
        result.entries
            .where((LocalMatchSongEntry item) => item.songInfo.path == extraUri)
            .length,
        1,
      );
      expect(
        result.entries.every(
          (LocalMatchSongEntry item) => item.rootPath == rootUri,
        ),
        isTrue,
      );
      // 可读位置在扫描阶段就拼好：安卓端 songInfo.path 是编码 URI，
      // 展示层不允许再解析 URI，所以必须由这里随条目返回。
      expect(
        result.entries.every(
          (LocalMatchSongEntry item) =>
              (item.displayPath ?? '').startsWith('root/') &&
              !(item.displayPath ?? '').contains('content://'),
        ),
        isTrue,
      );
      expect(progress.first.text, '遍历文件...');
      expect(progress.last.text, isEmpty);
    });

    test('缺少 INDEX 01 的外部 CUE 不截断后续文件并处理关联音频', () async {
      const String rootUri = 'content://tree/root';
      const String cue1 = 'content://doc/01-good.cue';
      const String cue2 = 'content://doc/02-bad.cue';
      const String cue3 = 'content://doc/03-later.cue';
      const String audio1 = 'content://doc/1.flac';
      const String audio2 = 'content://doc/2.flac';
      const String audio3 = 'content://doc/3.flac';
      final _FakeAndroidSafTreePort treePort = _FakeAndroidSafTreePort(
        childrenByUri: <String, List<AndroidSafTreeEntry>>{
          rootUri: const <AndroidSafTreeEntry>[
            AndroidSafTreeEntry(
              uri: cue1,
              displayName: '01-good.cue',
              mimeType: 'text/plain',
              isDirectory: false,
              isFile: true,
            ),
            AndroidSafTreeEntry(
              uri: audio1,
              displayName: '1.flac',
              mimeType: 'audio/flac',
              isDirectory: false,
              isFile: true,
            ),
            AndroidSafTreeEntry(
              uri: cue2,
              displayName: '02-bad.cue',
              mimeType: 'text/plain',
              isDirectory: false,
              isFile: true,
            ),
            AndroidSafTreeEntry(
              uri: audio2,
              displayName: '2.flac',
              mimeType: 'audio/flac',
              isDirectory: false,
              isFile: true,
            ),
            AndroidSafTreeEntry(
              uri: cue3,
              displayName: '03-later.cue',
              mimeType: 'text/plain',
              isDirectory: false,
              isFile: true,
            ),
            AndroidSafTreeEntry(
              uri: audio3,
              displayName: '3.flac',
              mimeType: 'audio/flac',
              isDirectory: false,
              isFile: true,
            ),
          ],
        },
        bytesByUri: <String, Uint8List>{},
      );
      final _FakeAndroidSafContentPort contentPort = _FakeAndroidSafContentPort(
        bytesByUri: <String, Uint8List>{
          cue1: Uint8List.fromList(
            'FILE "1.flac" WAVE\n  TRACK 01 AUDIO\n    TITLE "Good before"\n    INDEX 01 00:00:00'
                .codeUnits,
          ),
          cue2: Uint8List.fromList(
            'FILE "2.flac" WAVE\n  TRACK 02 AUDIO\n    TITLE "Missing index"'
                .codeUnits,
          ),
          cue3: Uint8List.fromList(
            'FILE "3.flac" WAVE\n  TRACK 03 AUDIO\n    TITLE "Good after"\n    INDEX 01 00:00:00'
                .codeUnits,
          ),
        },
      );
      final _FakeAndroidSafAudioMetadataPort metadataPort =
          _FakeAndroidSafAudioMetadataPort(
            metadataByUri: const <String, AndroidSafAudioMetadata>{
              audio1: AndroidSafAudioMetadata(
                nameHint: '1.flac',
                title: 'Audio 1',
                artist: null,
                album: null,
                durationMs: 1000,
                trackNumber: null,
                cuesheet: null,
              ),
              audio2: AndroidSafAudioMetadata(
                nameHint: '2.flac',
                title: 'Audio 2',
                artist: null,
                album: null,
                durationMs: 1000,
                trackNumber: null,
                cuesheet: null,
              ),
              audio3: AndroidSafAudioMetadata(
                nameHint: '3.flac',
                title: 'Audio 3',
                artist: null,
                album: null,
                durationMs: 1000,
                trackNumber: null,
                cuesheet: null,
              ),
            },
          );

      final AndroidSafLocalMatchGetInfosResult result =
          await AndroidSafLocalMatchGetInfosUseCase(
            treePort: treePort,
            contentPort: contentPort,
            audioMetadataPort: metadataPort,
          ).run(
            rootTree: const AndroidSafTreeToken(
              uri: rootUri,
              displayName: 'root',
            ),
          );

      expect(result.cancelled, isFalse);
      expect(result.errors, hasLength(1));
      expect(result.errors.single, contains('INDEX 01'));
      expect(result.errors.single, contains(cue2));
      // 读取过时长不能证明歌曲已输出；坏 CUE 不能排除关联的普通音频。
      expect(result.entries, hasLength(3));
      expect(
        result.entries.map((LocalMatchSongEntry entry) => entry.songInfo.title),
        containsAll(<String?>['Good before', 'Audio 2', 'Good after']),
      );
      expect(
        result.entries.where(
          (LocalMatchSongEntry entry) => entry.songInfo.fromCue,
        ),
        hasLength(2),
      );
      expect(metadataPort.readUris, contains(audio2));
      expect(
        result.entries
            .singleWhere(
              (LocalMatchSongEntry entry) => entry.songInfo.path == audio2,
            )
            .songInfo
            .fromCue,
        isFalse,
      );
    });

    test('音频内嵌 cuesheet 优先按多轨输出 SongInfo', () async {
      const String rootUri = 'content://tree/root';
      const String albumUri = 'content://doc/album.flac';
      final _FakeAndroidSafTreePort treePort = _FakeAndroidSafTreePort(
        childrenByUri: <String, List<AndroidSafTreeEntry>>{
          rootUri: const <AndroidSafTreeEntry>[
            AndroidSafTreeEntry(
              uri: albumUri,
              displayName: 'album.flac',
              mimeType: 'audio/flac',
              isDirectory: false,
              isFile: true,
            ),
          ],
        },
        bytesByUri: <String, Uint8List>{},
      );
      final _FakeAndroidSafAudioMetadataPort metadataPort =
          _FakeAndroidSafAudioMetadataPort(
            metadataByUri: const <String, AndroidSafAudioMetadata>{
              albumUri: AndroidSafAudioMetadata(
                nameHint: 'album.flac',
                title: 'Album',
                artist: 'Album Artist',
                album: 'Album',
                durationMs: 180000,
                trackNumber: 1,
                cuesheet: '''
FILE "album.flac" WAVE
  TRACK 01 AUDIO
    TITLE "Track A"
    PERFORMER "Singer A"
    INDEX 01 00:00:00
  TRACK 02 AUDIO
    TITLE "Track B"
    PERFORMER "Singer B"
    INDEX 01 01:00:00
''',
              ),
            },
          );
      final AndroidSafLocalMatchGetInfosUseCase useCase =
          AndroidSafLocalMatchGetInfosUseCase(
            treePort: treePort,
            contentPort: const _FakeAndroidSafContentPort(
              bytesByUri: <String, Uint8List>{},
            ),
            audioMetadataPort: metadataPort,
          );

      final AndroidSafLocalMatchGetInfosResult result = await useCase.run(
        rootTree: const AndroidSafTreeToken(uri: rootUri, displayName: 'root'),
      );

      expect(result.cancelled, isFalse);
      expect(result.errors, isEmpty);
      expect(result.entries, hasLength(2));
      expect(result.entries[0].songInfo.title, 'Track A');
      expect(result.entries[1].songInfo.title, 'Track B');
      // CUE 多轨条目同样要带可读位置：按 CUE 声明的位置拼，不解析 URI。
      expect(result.entries[0].displayPath, 'root/album.flac');
      expect(result.entries[1].displayPath, 'root/album.flac');
      expect(result.entries.map((entry) => entry.safRelativePath), <String>[
        'album.flac',
        'album.flac',
      ]);
      expect(
        result.entries.every(
          (LocalMatchSongEntry item) => item.songInfo.fromCue,
        ),
        isTrue,
      );
    });

    test('支持 >1000 文件扫描、取消与 checkpoint 恢复', () async {
      const String rootUri = 'content://tree/root';
      final Map<String, List<AndroidSafTreeEntry>> childrenByUri =
          <String, List<AndroidSafTreeEntry>>{};
      final Map<String, AndroidSafAudioMetadata> metadataByUri =
          <String, AndroidSafAudioMetadata>{};
      final List<AndroidSafTreeEntry> children = <AndroidSafTreeEntry>[];

      for (int i = 0; i < 1005; i += 1) {
        final String uri = 'content://doc/song-$i.mp3';
        final String displayName = 'song-$i.mp3';
        children.add(
          AndroidSafTreeEntry(
            uri: uri,
            displayName: displayName,
            mimeType: 'audio/mpeg',
            isDirectory: false,
            isFile: true,
          ),
        );
        metadataByUri[uri] = AndroidSafAudioMetadata(
          nameHint: displayName,
          title: 'Song $i',
          artist: 'Artist',
          album: 'Album',
          durationMs: 180000,
          trackNumber: i + 1,
          cuesheet: null,
        );
      }
      childrenByUri[rootUri] = children;

      final _FakeAndroidSafTreePort treePort = _FakeAndroidSafTreePort(
        childrenByUri: childrenByUri,
        bytesByUri: <String, Uint8List>{},
      );
      final _FakeAndroidSafAudioMetadataPort metadataPort =
          _FakeAndroidSafAudioMetadataPort(metadataByUri: metadataByUri);
      final AndroidSafLocalMatchGetInfosUseCase useCase =
          AndroidSafLocalMatchGetInfosUseCase(
            treePort: treePort,
            contentPort: const _FakeAndroidSafContentPort(
              bytesByUri: <String, Uint8List>{},
            ),
            audioMetadataPort: metadataPort,
          );

      final LocalMatchCancellationToken token = LocalMatchCancellationToken();
      final List<LocalMatchSongEntry> deliveredEntries =
          <LocalMatchSongEntry>[];
      final List<int> deliveredBatchSizes = <int>[];
      final AndroidSafLocalMatchGetInfosResult first = await useCase.run(
        rootTree: const AndroidSafTreeToken(uri: rootUri, displayName: 'root'),
        cancellationToken: token,
        collectEntries: false,
        onEntries: (List<LocalMatchSongEntry> entries) {
          deliveredBatchSizes.add(entries.length);
          deliveredEntries.addAll(entries);
        },
        onProgress: (LocalMatchGetInfosProgress value) {
          if (value.maxValue > 1000 && value.value >= 10) {
            token.cancel();
          }
        },
      );

      expect(first.cancelled, isTrue);
      expect(first.checkpoint, isNotNull);
      expect(first.entries, isEmpty);
      expect(treePort.activeSessions, 0);
      expect(deliveredEntries.length, greaterThan(0));
      expect(deliveredEntries.length, lessThan(1005));
      expect(first.checkpoint!.stage, AndroidSafScanStage.audioParsing);
      // 检查点只有位置与计数，不再持有随整树增长的URI/排除集合。
      expect(first.checkpoint!.lastAudioId, greaterThan(0));
      expect(first.checkpoint!.processedAudioFileCount, greaterThan(0));

      final AndroidSafLocalMatchGetInfosResult resumed = await useCase.run(
        rootTree: const AndroidSafTreeToken(uri: rootUri, displayName: 'root'),
        checkpoint: first.checkpoint,
        collectEntries: false,
        onEntries: (List<LocalMatchSongEntry> entries) {
          deliveredBatchSizes.add(entries.length);
          deliveredEntries.addAll(entries);
        },
      );

      expect(resumed.cancelled, isFalse);
      expect(treePort.activeSessions, 0);
      expect(resumed.entries, isEmpty);
      expect(deliveredEntries.length, 1005);
      expect(deliveredBatchSizes.every((int size) => size <= 64), isTrue);
    });

    test('连续扫描不同目录树后不会复用上一轮 metadata 缓存', () async {
      const String firstRootUri = 'content://tree/first';
      const String secondRootUri = 'content://tree/second';
      const String sharedAudioUri = 'content://doc/shared.mp3';
      final _FakeAndroidSafTreePort treePort = _FakeAndroidSafTreePort(
        childrenByUri: <String, List<AndroidSafTreeEntry>>{
          firstRootUri: const <AndroidSafTreeEntry>[
            AndroidSafTreeEntry(
              uri: sharedAudioUri,
              displayName: 'shared.mp3',
              mimeType: 'audio/mpeg',
              isDirectory: false,
              isFile: true,
            ),
          ],
          secondRootUri: const <AndroidSafTreeEntry>[
            AndroidSafTreeEntry(
              uri: sharedAudioUri,
              displayName: 'shared.mp3',
              mimeType: 'audio/mpeg',
              isDirectory: false,
              isFile: true,
            ),
          ],
        },
        bytesByUri: <String, Uint8List>{},
      );
      final Map<String, AndroidSafAudioMetadata> metadataByUri =
          <String, AndroidSafAudioMetadata>{
            sharedAudioUri: const AndroidSafAudioMetadata(
              nameHint: 'shared.mp3',
              title: 'First',
              artist: 'Artist',
              album: 'Album',
              durationMs: 1000,
              trackNumber: 1,
              cuesheet: null,
            ),
          };
      final _FakeAndroidSafAudioMetadataPort metadataPort =
          _FakeAndroidSafAudioMetadataPort(metadataByUri: metadataByUri);
      final AndroidSafLocalMatchGetInfosUseCase useCase =
          AndroidSafLocalMatchGetInfosUseCase(
            treePort: treePort,
            contentPort: const _FakeAndroidSafContentPort(
              bytesByUri: <String, Uint8List>{},
            ),
            audioMetadataPort: metadataPort,
          );

      final AndroidSafLocalMatchGetInfosResult first = await useCase.run(
        rootTree: const AndroidSafTreeToken(
          uri: firstRootUri,
          displayName: 'first',
        ),
      );
      metadataByUri[sharedAudioUri] = const AndroidSafAudioMetadata(
        nameHint: 'shared.mp3',
        title: 'Second',
        artist: 'Artist',
        album: 'Album',
        durationMs: 2000,
        trackNumber: 2,
        cuesheet: null,
      );
      final AndroidSafLocalMatchGetInfosResult second = await useCase.run(
        rootTree: const AndroidSafTreeToken(
          uri: secondRootUri,
          displayName: 'second',
        ),
      );

      expect(first.entries.single.songInfo.title, 'First');
      expect(second.entries.single.songInfo.title, 'Second');
      expect(metadataPort.readUris, <String>[sharedAudioUri, sharedAudioUri]);
    });

    test('目录环和重复文档 URI 不会造成无限遍历或重复歌曲', () async {
      const String rootUri = 'content://tree/root';
      const String audioUri = 'content://doc/song.mp3';
      final _FakeAndroidSafTreePort treePort = _FakeAndroidSafTreePort(
        childrenByUri: <String, List<AndroidSafTreeEntry>>{
          rootUri: const <AndroidSafTreeEntry>[
            AndroidSafTreeEntry(
              uri: rootUri,
              displayName: 'loop',
              mimeType: null,
              isDirectory: true,
              isFile: false,
            ),
            AndroidSafTreeEntry(
              uri: audioUri,
              displayName: 'song.mp3',
              mimeType: 'audio/mpeg',
              isDirectory: false,
              isFile: true,
            ),
            AndroidSafTreeEntry(
              uri: audioUri,
              displayName: 'song-copy.mp3',
              mimeType: 'audio/mpeg',
              isDirectory: false,
              isFile: true,
            ),
          ],
        },
        bytesByUri: <String, Uint8List>{},
      );
      final AndroidSafLocalMatchGetInfosUseCase useCase =
          AndroidSafLocalMatchGetInfosUseCase(
            treePort: treePort,
            contentPort: const _FakeAndroidSafContentPort(
              bytesByUri: <String, Uint8List>{},
            ),
            audioMetadataPort: _FakeAndroidSafAudioMetadataPort(
              metadataByUri: const <String, AndroidSafAudioMetadata>{
                audioUri: AndroidSafAudioMetadata(
                  nameHint: 'song.mp3',
                  title: 'Song',
                  artist: 'Artist',
                  album: null,
                  durationMs: 1000,
                  trackNumber: 1,
                  cuesheet: null,
                ),
              },
            ),
          );

      final AndroidSafLocalMatchGetInfosResult result = await useCase.run(
        rootTree: const AndroidSafTreeToken(uri: rootUri),
      );

      expect(result.cancelled, isFalse);
      expect(result.entries, hasLength(1));
      expect(treePort.listCalls[rootUri], 1);
    });
  });
}

class _FakeAndroidSafTreePort implements AndroidSafTreePort {
  _FakeAndroidSafTreePort({
    required this.childrenByUri,
    required this.bytesByUri,
  });

  final Map<String, List<AndroidSafTreeEntry>> childrenByUri;
  final Map<String, Uint8List> bytesByUri;
  final Map<String, int> listCalls = <String, int>{};
  int activeSessions = 0;

  @override
  Stream<List<AndroidSafTreeEntry>> listChildren({
    required String uri,
    int chunkSize = 128,
  }) async* {
    listCalls.update(uri, (int value) => value + 1, ifAbsent: () => 1);
    activeSessions += 1;
    try {
      final List<AndroidSafTreeEntry> entries =
          childrenByUri[uri] ?? const <AndroidSafTreeEntry>[];
      for (int offset = 0; offset < entries.length; offset += chunkSize) {
        yield entries.sublist(
          offset,
          (offset + chunkSize).clamp(0, entries.length),
        );
      }
    } finally {
      activeSessions -= 1;
    }
  }

  @override
  Future<List<AndroidSafPersistedTree>> listPersistedTrees() async {
    return const <AndroidSafPersistedTree>[];
  }

  @override
  Future<AndroidSafTreeToken> pickTree({String? initialUri}) {
    throw UnimplementedError();
  }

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
  }) async {
    return AndroidSafWriteDocumentResult(
      uri: '$treeUri/$displayName',
      displayName: displayName,
    );
  }
}

class _FakeAndroidSafContentPort implements AndroidSafContentPort {
  const _FakeAndroidSafContentPort({required this.bytesByUri});

  final Map<String, Uint8List> bytesByUri;

  @override
  Future<Uint8List> readBytes(String uri, {int? maxBytes}) async {
    final Uint8List? value = bytesByUri[uri];
    if (value == null) {
      throw StateError('missing bytes for $uri');
    }
    if (maxBytes != null && value.length > maxBytes) {
      throw StateError('fake content too large for $uri');
    }
    return value;
  }
}

class _FakeAndroidSafAudioMetadataPort implements AndroidSafAudioMetadataPort {
  _FakeAndroidSafAudioMetadataPort({required this.metadataByUri});

  final Map<String, AndroidSafAudioMetadata> metadataByUri;
  final List<String> readUris = <String>[];

  @override
  Future<AndroidSafAudioMetadata> readMetadata({
    required String uri,
    required String? nameHint,
  }) async {
    readUris.add(uri);
    final AndroidSafAudioMetadata? metadata = metadataByUri[uri];
    if (metadata == null) {
      throw StateError('missing metadata for $uri');
    }
    return metadata;
  }
}
