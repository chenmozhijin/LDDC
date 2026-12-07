import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lddc/src/platform/android/saf/android_saf_tree_adapter.dart';
import 'package:lddc_lyrics_runtime/lddc_lyrics_runtime.dart'
    show AndroidSafDirectoryNotFoundException;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const MethodChannel channel = MethodChannel('lddc/android_saf_tree');
  const contentChannel = MethodChannel('lddc/android_saf_content');

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(contentChannel, null);
  });

  group('AndroidSafTreeAdapter', () {
    test('F24释放持久授权只发送原始URI，原生失败保留错误码', () async {
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return null;
          });
      const adapter = AndroidSafTreeAdapter();
      await adapter.releaseTreePermission('content://provider/tree/root');
      expect(calls.single.method, 'releaseTreePermission');
      expect(calls.single.arguments, {'uri': 'content://provider/tree/root'});
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (_) async {
            throw PlatformException(code: 'release_permission_failed');
          });
      await expectLater(
        adapter.releaseTreePermission('content://provider/tree/root'),
        throwsA(
          isA<PlatformException>().having(
            (e) => e.code,
            'code',
            'release_permission_failed',
          ),
        ),
      );
    });
    test('目录不存在转换为领域异常，权限故障保留原分类', () async {
      for (final code in [
        'file_not_found',
        'permission_denied',
        'list_children_failed',
      ]) {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              channel,
              (_) async => throw PlatformException(code: code),
            );
        await expectLater(
          const AndroidSafTreeAdapter()
              .listChildren(uri: 'content://provider/tree/root')
              .drain<void>(),
          code == 'file_not_found'
              ? throwsA(isA<AndroidSafDirectoryNotFoundException>())
              : throwsA(
                  isA<PlatformException>().having((e) => e.code, 'code', code),
                ),
        );
      }
    });
    test('pickTree 返回 token', () async {
      MethodCall? receivedCall;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
            receivedCall = call;
            return <String, Object?>{'uri': 'content://tree/primary%3AMusic'};
          });
      MethodCall? metadataCall;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(contentChannel, (call) async {
            metadataCall = call;
            return 'Music';
          });
      const AndroidSafTreeAdapter adapter = AndroidSafTreeAdapter();

      final AndroidSafTreeToken token = await adapter.pickTree(
        initialUri: 'content://tree/primary%3ADownload',
      );

      expect(receivedCall?.method, 'pickTree');
      expect(receivedCall?.arguments, <String, Object?>{
        'initialUri': 'content://tree/primary%3ADownload',
      });
      expect(token.uri, 'content://tree/primary%3AMusic');
      expect(token.displayName, 'Music');
      expect(metadataCall?.method, 'queryDisplayName');
      expect(metadataCall?.arguments, {
        'uri': 'content://tree/primary%3AMusic',
        'tree': true,
      });
    });

    test('pickTree 返回空结果时抛出异常', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async => null);
      const AndroidSafTreeAdapter adapter = AndroidSafTreeAdapter();

      await expectLater(adapter.pickTree(), throwsA(isA<StateError>()));
    });

    test('persistTreePermission 透传 uri', () async {
      MethodCall? receivedCall;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
            receivedCall = call;
            return null;
          });
      const AndroidSafTreeAdapter adapter = AndroidSafTreeAdapter();

      await adapter.persistTreePermission('content://tree/primary%3AMusic');

      expect(receivedCall?.method, 'persistTreePermission');
      expect(receivedCall?.arguments, <String, Object?>{
        'uri': 'content://tree/primary%3AMusic',
      });
    });

    test('listPersistedTrees 解析列表', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
            return <Object?>[
              <String, Object?>{
                'uri': 'content://tree/primary%3AMusic',
                'displayName': 'Music',
                'persistedTimeMs': 100,
                'readable': true,
                'writable': false,
              },
            ];
          });
      const AndroidSafTreeAdapter adapter = AndroidSafTreeAdapter();

      final List<AndroidSafPersistedTree> trees = await adapter
          .listPersistedTrees();

      expect(trees, hasLength(1));
      expect(trees.single.uri, 'content://tree/primary%3AMusic');
      expect(trees.single.displayName, 'Music');
      expect(trees.single.persistedTimeMs, 100);
      expect(trees.single.readable, isTrue);
      expect(trees.single.writable, isFalse);
    });

    test('同一目录会话自动拉取有界块，结束后关闭', () async {
      final calls = <MethodCall>[];
      var reads = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
            calls.add(call);
            if (call.method == 'openDirectory') return 7;
            if (call.method == 'closeDirectory') return null;
            reads += 1;
            if (reads > 2) return null;
            return <Object?>[
              <String, Object?>{
                'uri': 'content://doc/audio1',
                'displayName': 'a.mp3',
                'mimeType': 'audio/mpeg',
                'isDirectory': false,
                'isFile': true,
                'sizeBytes': 1024,
                'lastModifiedMs': 99,
              },
            ];
          });
      const AndroidSafTreeAdapter adapter = AndroidSafTreeAdapter();

      final chunks = await adapter
          .listChildren(uri: 'content://tree/primary%3AMusic', chunkSize: 2)
          .toList();
      expect(calls.map((call) => call.method), [
        'openDirectory',
        'nextDirectoryChunk',
        'nextDirectoryChunk',
        'nextDirectoryChunk',
        'closeDirectory',
      ]);
      expect(calls.first.arguments, <String, Object?>{
        'uri': 'content://tree/primary%3AMusic',
      });
      expect(calls[1].arguments, {'session': 7, 'limit': 2});
      expect(calls.last.arguments, {'session': 7});
      expect(chunks.length, 2);
      final entries = chunks.first;
      expect(entries, hasLength(1));
      expect(entries.single.uri, 'content://doc/audio1');
      expect(entries.single.displayName, 'a.mp3');
      expect(entries.single.isFile, isTrue);
      expect(entries.single.isDirectory, isFalse);
      expect(entries.single.sizeBytes, 1024);
      expect(entries.single.lastModifiedMs, 99);
    });

    for (final mode in ['break', 'readError', 'malformed']) {
      test('目录会话在$mode时关闭并保留主错误', () async {
        final calls = <String>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              calls.add(call.method);
              if (call.method == 'openDirectory') return 8;
              if (call.method == 'closeDirectory') {
                if (mode != 'break') {
                  throw PlatformException(code: 'cleanup_error');
                }
                return null;
              }
              if (mode == 'readError') {
                throw PlatformException(code: 'read_error');
              }
              if (mode == 'malformed') return [null];
              return <Object?>[];
            });
        Future<void> consume() async {
          await for (final _ in const AndroidSafTreeAdapter().listChildren(
            uri: 'content://tree/root',
          )) {
            break;
          }
        }

        if (mode == 'break') {
          await consume();
        } else {
          await expectLater(
            consume(),
            mode == 'readError'
                ? throwsA(
                    isA<PlatformException>().having(
                      (error) => error.code,
                      'code',
                      'read_error',
                    ),
                  )
                : throwsA(isA<StateError>()),
          );
        }
        expect(calls, [
          'openDirectory',
          'nextDirectoryChunk',
          'closeDirectory',
        ]);
      });
    }

    test('无效分块上限在打开原生会话前拒绝', () async {
      var count = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (_) async {
            count += 1;
            return null;
          });
      await expectLater(
        const AndroidSafTreeAdapter()
            .listChildren(uri: 'content://tree/root', chunkSize: 513)
            .drain<void>(),
        throwsRangeError,
      );
      expect(count, 0);
    });

    test('writeDocument 一次性透传定位、创建和写入参数', () async {
      MethodCall? receivedCall;
      const AndroidSafTreeAdapter adapter = AndroidSafTreeAdapter();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
            receivedCall = call;
            return <String, Object?>{
              'uri': 'content://doc/song-1.lrc',
              'displayName': 'song-1.lrc',
            };
          });

      final AndroidSafWriteDocumentResult result = await adapter.writeDocument(
        treeUri: 'content://tree/primary%3AMusic',
        directorySegments: const <String>['Album', 'Disc 1'],
        displayName: 'song-1.lrc',
        mimeType: 'text/plain',
        bytes: Uint8List.fromList(<int>[1, 2, 3]),
      );

      expect(result.uri, 'content://doc/song-1.lrc');
      expect(result.displayName, 'song-1.lrc');
      expect(receivedCall?.method, 'writeDocument');
      final Map<Object?, Object?> arguments =
          receivedCall?.arguments as Map<Object?, Object?>;
      expect(arguments['treeUri'], 'content://tree/primary%3AMusic');
      // 目录层级必须与写入参数一起透传：原生据此逐级定位/创建目录。
      expect(arguments['directorySegments'], <String>['Album', 'Disc 1']);
      expect(arguments['displayName'], 'song-1.lrc');
      expect(arguments['mimeType'], 'text/plain');
      expect(arguments.containsKey('overwritePolicy'), isFalse);
      expect(arguments['bytes'], isA<Uint8List>());
    });

    test('F23 目录写入空间不足保留原生错误码和详情', () async {
      const message = '写入文件失败: write failed: ENOSPC (No space left on device)';
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            expect(call.method, 'writeDocument');
            throw PlatformException(code: 'write_failed', message: message);
          });

      await expectLater(
        const AndroidSafTreeAdapter().writeDocument(
          treeUri: 'content://provider/tree/root',
          directorySegments: const <String>[],
          displayName: 'song.lrc',
          mimeType: 'application/x-lrc',
          bytes: Uint8List.fromList(<int>[1]),
        ),
        throwsA(
          isA<PlatformException>()
              .having((error) => error.code, 'code', 'write_failed')
              .having((error) => error.message, 'message', message),
        ),
      );
    });
  });
}
