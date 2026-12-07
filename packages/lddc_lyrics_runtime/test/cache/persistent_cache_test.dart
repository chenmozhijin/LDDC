// ignore_for_file: avoid_slow_async_io
// 测试与生产缓存路径保持一致，使用异步文件状态检查覆盖非阻塞 IO 口径。

import 'dart:convert';
import 'dart:io';
import 'dart:async';
import 'dart:typed_data';

import 'package:drift/drift.dart'
    show ApplyInterceptor, QueryExecutor, QueryInterceptor;
import 'package:drift/native.dart';
import 'package:crypto/crypto.dart';
import 'package:test/test.dart';
import 'package:lddc_lyrics_runtime/lddc_lyrics_runtime.dart';
import '../support/internal_runtime_test_api.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite3;

void main() {
  group('PersistentCacheStore', () {
    late Directory tempDir;
    late File dbFile;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('lddc-cache-');
      dbFile = File(p.join(tempDir.path, 'cache.sqlite3'));
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    PersistentCacheStore createStore() {
      return PersistentCacheStore(executor: NativeDatabase(dbFile));
    }

    Future<void> prepareNamespace(
      PersistentCacheStore store, {
      required String namespace,
      required int cacheVersion,
    }) async {
      await store.initialize();
      await store.ensureNamespaceVersion(namespace, cacheVersion);
    }

    test('cacheVersion 变化会清空命名空间缓存', () async {
      final PersistentCacheStore storeV1 = createStore();
      await prepareNamespace(storeV1, namespace: 'lddc.cache', cacheVersion: 1);
      await storeV1.set('lddc.cache', 'a', 1);
      await storeV1.dispose();

      final PersistentCacheStore storeV2 = createStore();
      await prepareNamespace(storeV2, namespace: 'lddc.cache', cacheVersion: 2);
      expect(await storeV2.get('lddc.cache', 'a'), isNull);
      final CacheStats stats = await storeV2.stats(namespace: 'lddc.cache');
      expect(stats.versionResets, 1);
      expect(stats.entryCount, 0);
      await storeV2.dispose();
    });

    test('TTL 到期后自动失效并删除', () async {
      final PersistentCacheStore store = createStore();
      await prepareNamespace(store, namespace: 'ttl.cache', cacheVersion: 1);
      await store.set(
        'ttl.cache',
        'k',
        'v',
        ttl: const Duration(milliseconds: 1),
      );

      await Future<void>.delayed(const Duration(milliseconds: 20));
      final Object? value = await store.get('ttl.cache', 'k');
      final CacheStats stats = await store.stats(namespace: 'ttl.cache');

      expect(value, isNull);
      expect(stats.expired, 1);
      expect(stats.removals, 1);
      expect(stats.misses, 1);

      await store.dispose();
    });

    test('命名空间隔离与 clearNamespace 行为正确', () async {
      final PersistentCacheStore store = createStore();
      await prepareNamespace(store, namespace: 'cache.a', cacheVersion: 1);
      await prepareNamespace(store, namespace: 'cache.b', cacheVersion: 1);

      await store.set('cache.a', 'k1', 1);
      await store.set('cache.b', 'k1', 2);
      await store.clearNamespace('cache.a');

      expect(await store.get('cache.a', 'k1'), isNull);
      expect(await store.get('cache.b', 'k1'), 2);

      await store.dispose();
    });

    test('进程重启后仍可命中持久缓存', () async {
      final PersistentCacheStore store1 = createStore();
      await prepareNamespace(
        store1,
        namespace: 'restart.cache',
        cacheVersion: 1,
      );
      await store1.set('restart.cache', 'song', <String, Object?>{
        'id': 7,
        'name': 'test',
      });
      await store1.dispose();

      final PersistentCacheStore store2 = createStore();
      await prepareNamespace(
        store2,
        namespace: 'restart.cache',
        cacheVersion: 1,
      );
      expect(await store2.get('restart.cache', 'song'), <String, Object?>{
        'id': 7,
        'name': 'test',
      });
      final CacheStats stats = await store2.stats(namespace: 'restart.cache');
      expect(stats.hits, 1);

      await store2.dispose();
    });

    test('损坏 payload 时自动删除且不中断', () async {
      final PersistentCacheStore store1 = createStore();
      await prepareNamespace(
        store1,
        namespace: 'corrupt.cache',
        cacheVersion: 1,
      );
      await store1.set('corrupt.cache', 'broken', <String, Object?>{'x': 1});
      await store1.dispose();

      final sqlite3.Database rawDb = sqlite3.sqlite3.open(dbFile.path);
      rawDb.execute(
        "UPDATE cache_entries SET payload_type = 'json', payload_json = '{broken' WHERE namespace = ?",
        <Object>['corrupt.cache'],
      );
      rawDb.close();

      final PersistentCacheStore store2 = createStore();
      await prepareNamespace(
        store2,
        namespace: 'corrupt.cache',
        cacheVersion: 1,
      );
      expect(await store2.get('corrupt.cache', 'broken'), isNull);
      final CacheStats stats = await store2.stats(namespace: 'corrupt.cache');
      expect(stats.removals, 1);
      expect(stats.misses, 1);

      await store2.dispose();
    });

    test('统计项准确（hitRate/expired/versionResets/sizeBytes）', () async {
      final PersistentCacheStore store = createStore();
      await prepareNamespace(store, namespace: 'stats.cache', cacheVersion: 1);
      await store.set('stats.cache', 'a', 'alpha');
      await store.set(
        'stats.cache',
        'b',
        'beta',
        ttl: const Duration(milliseconds: 1),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(await store.get('stats.cache', 'a'), 'alpha');
      expect(await store.get('stats.cache', 'missing'), isNull);
      expect(await store.get('stats.cache', 'b'), isNull);
      await store.remove('stats.cache', 'a');

      final CacheStats stats = await store.stats(namespace: 'stats.cache');
      expect(stats.hits, 1);
      expect(stats.misses, 2);
      expect(stats.writes, 2);
      expect(stats.expired, 1);
      expect(stats.removals, 2);
      expect(stats.versionResets, 0);
      expect(stats.entryCount, 0);
      expect(stats.sizeBytes, 0);
      expect(stats.hitRate, 1 / 3);

      await store.dispose();
    });

    test('watchStats 默认先发当前快照再发变更', () async {
      final PersistentCacheStore store = createStore();
      await prepareNamespace(store, namespace: 'watch.cache', cacheVersion: 1);

      final events = StreamIterator(store.watchStats(namespace: 'watch.cache'));
      addTearDown(events.cancel);
      expect(await events.moveNext(), isTrue);
      expect(events.current.writes, 0);

      final write = events.moveNext();
      await store.set('watch.cache', 'a', 1);
      expect(await write, isTrue);
      expect(events.current.writes, 1);
      final hit = events.moveNext();
      await store.get('watch.cache', 'a');
      expect(await hit, isTrue);
      expect(events.current.hits, 1);

      await events.cancel();
      await store.dispose();
    });

    test('watchStats 全局订阅会收到所有命名空间变更', () async {
      final PersistentCacheStore store = createStore();
      await prepareNamespace(store, namespace: 'watch.a', cacheVersion: 1);
      await prepareNamespace(store, namespace: 'watch.b', cacheVersion: 1);

      final events = StreamIterator(store.watchStats());
      addTearDown(events.cancel);
      expect(await events.moveNext(), isTrue);
      expect(events.current.writes, 0);

      final first = events.moveNext();
      await store.set('watch.a', 'a', 1);
      expect(await first, isTrue);
      expect(events.current.writes, 1);
      final second = events.moveNext();
      await store.set('watch.b', 'b', 2);
      expect(await second, isTrue);
      expect(events.current.writes, 2);

      await events.cancel();
      await store.dispose();
    });

    test('批量通知只聚合全局与实际订阅的命名空间', () async {
      final trace = _StatsTrace();
      final store = PersistentCacheStore(
        executor: NativeDatabase.memory().interceptWith(trace),
      );
      addTearDown(store.dispose);
      await prepareNamespace(store, namespace: 'watch.a', cacheVersion: 1);
      await prepareNamespace(store, namespace: 'watch.b', cacheVersion: 1);
      await store.set('watch.b', 'early', 0);
      expect(trace.scopes, isEmpty);
      final scoped = <CacheStats>[];
      final global = <CacheStats>[];
      final scopesDone = Completer<void>();
      final globalDone = Completer<void>();
      final a = store
          .watchStats(namespace: 'watch.a', emitCurrent: false)
          .listen((stats) {
            scoped.add(stats);
            if (stats.writes == 8 && !scopesDone.isCompleted) {
              scopesDone.complete();
            }
          });
      final all = store.watchStats(emitCurrent: false).listen((stats) {
        global.add(stats);
        if (stats.writes == 17 && !globalDone.isCompleted) {
          globalDone.complete();
        }
      });
      addTearDown(a.cancel);
      addTearDown(all.cancel);
      await Future<void>.delayed(Duration.zero);

      await Future.wait([
        for (var index = 0; index < 8; index++) ...[
          store.set('watch.a', '$index', index),
          store.set('watch.b', '$index', index),
        ],
      ]);
      await Future.wait([
        scopesDone.future,
        globalDone.future,
      ]).timeout(const Duration(seconds: 3));

      expect(trace.scopes, unorderedEquals(['watch.a', null]));
      expect(scoped.single.entryCount, 8);
      expect(global.single.entryCount, 17);
      expect((await store.stats(namespace: 'watch.b')).entryCount, 9);
    });

    test('清空全部缓存会更新已有命名空间订阅', () async {
      final store = createStore();
      addTearDown(store.dispose);
      await prepareNamespace(store, namespace: 'clear.watch', cacheVersion: 1);
      await store.set('clear.watch', 'a', 1);
      final events = StreamIterator(store.watchStats(namespace: 'clear.watch'));
      addTearDown(events.cancel);
      expect(await events.moveNext(), isTrue);
      expect(events.current.entryCount, 1);

      final changed = events.moveNext();
      await store.clearAll();
      expect(await changed.timeout(const Duration(seconds: 3)), isTrue);
      expect(events.current.entryCount, 0);
      expect(events.current.removals, 1);
    });

    test('统计查询期间的新写入在下一轮送达', () async {
      final trace = _StatsTrace()
        ..queryStarted = Completer<void>()
        ..releaseQuery = Completer<void>();
      addTearDown(() {
        if (!trace.releaseQuery!.isCompleted) trace.releaseQuery!.complete();
      });
      final store = PersistentCacheStore(
        executor: NativeDatabase.memory().interceptWith(trace),
      );
      final events = StreamIterator(
        store.watchStats(namespace: 'watch.overlap', emitCurrent: false),
      );
      addTearDown(() async {
        if (!trace.releaseQuery!.isCompleted) trace.releaseQuery!.complete();
        await events.cancel();
        await store.dispose();
      });
      final first = events.moveNext();
      await store.set('watch.overlap', 'a', 1);
      await trace.queryStarted!.future.timeout(const Duration(seconds: 3));
      await store.set('watch.overlap', 'b', 2);
      expect(trace.scopes, ['watch.overlap']);
      trace.releaseQuery!.complete();
      expect(await first, isTrue);
      expect(
        await events.moveNext().timeout(const Duration(seconds: 3)),
        isTrue,
      );
      expect(events.current.entryCount, 2);
      expect(trace.scopes, ['watch.overlap', 'watch.overlap']);
    });

    test('暂停订阅只在恢复时查询最新值，释放无需等待恢复', () async {
      final trace = _StatsTrace();
      final store = PersistentCacheStore(
        executor: NativeDatabase.memory().interceptWith(trace),
      );
      addTearDown(store.dispose);
      final resumed = Completer<CacheStats>();
      final done = Completer<void>();
      final subscription = store
          .watchStats(emitCurrent: false)
          .listen(resumed.complete, onDone: done.complete);
      addTearDown(subscription.cancel);
      subscription.pause();
      await store.set('paused', 'a', 1);
      await store.set('paused', 'b', 2);
      expect(trace.scopes, isEmpty);
      subscription.resume();
      expect(
        (await resumed.future.timeout(const Duration(seconds: 3))).entryCount,
        2,
      );
      expect(trace.scopes, [null]);

      subscription.pause();
      await store.set('paused', 'c', 3);
      await store.dispose().timeout(const Duration(seconds: 3));
      subscription.resume();
      await done.future.timeout(const Duration(seconds: 3));
      expect(trace.scopes, [null]);
    });

    test('clearAll 按命名空间记录实际删除数', () async {
      final PersistentCacheStore store = createStore();
      await prepareNamespace(store, namespace: 'clear.a', cacheVersion: 1);
      await prepareNamespace(store, namespace: 'clear.b', cacheVersion: 1);
      await store.set('clear.a', 'a1', 1);
      await store.set('clear.a', 'a2', 2);
      await store.set('clear.b', 'b1', 3);

      await store.clearAll();

      expect((await store.stats(namespace: 'clear.a')).removals, 2);
      expect((await store.stats(namespace: 'clear.b')).removals, 1);
      expect((await store.stats()).removals, 3);
      await store.dispose();
    });

    test('逻辑配额按 UTF-8 键计费，超限结果不进入 L1 或 L2', () async {
      final store = PersistentCacheStore(
        executor: NativeDatabase.memory(),
        limits: const PersistentCacheLimits(keyBytes: 4, entryBytes: 8),
      );
      final facade = CacheFacade(store: store);
      addTearDown(facade.dispose);
      await store.set('scope', '词', Uint8List(5));
      await expectLater(
        store.set('scope', '词', Uint8List(6)),
        throwsA(isA<CacheCapacityExceeded>()),
      );
      await expectLater(
        store.set('scope', '歌词', 1),
        throwsA(isA<CacheCapacityExceeded>()),
      );
      expect(await store.get('scope', '词'), hasLength(5));
      var calls = 0;
      for (var run = 0; run < 2; run++) {
        expect(
          await facade.cachedCall(
            functionIdentifier: 'search',
            loader: () => ++calls,
          ),
          run + 1,
        );
      }
      expect(facade.memoryStats.size, 0);
      expect((await store.stats()).entryCount, 1);
    });

    test('命名空间和全局淘汰都从最久未访问项开始', () async {
      final store = PersistentCacheStore(
        executor: NativeDatabase.memory(),
        limits: const PersistentCacheLimits(
          namespaceEntries: 2,
          totalEntries: 3,
        ),
      );
      final facade = CacheFacade(store: store);
      addTearDown(facade.dispose);
      await facade.set('a', 'old', 1);
      await facade.set('a', 'new', 2);
      await facade.set('a', 'next', 3);
      expect(await facade.get('a', 'old'), isNull);
      await facade.set('b', 'old', 4);
      await facade.set('b', 'new', 5);
      expect(await facade.get('a', 'new'), isNull);
      expect(await facade.get('a', 'next'), 3);
      expect((await store.stats()).entryCount, 3);
      expect((await store.stats(namespace: 'a')).removals, 2);
    });

    test('并行写入、替换、冷过期及版本重置维持额度一致', () async {
      final store = PersistentCacheStore(
        executor: NativeDatabase.memory(),
        limits: const PersistentCacheLimits(
          namespaceEntries: 4,
          namespaceBytes: 32,
          totalEntries: 4,
          totalBytes: 32,
        ),
      );
      addTearDown(store.dispose);
      await store.ensureNamespaceVersion('a', 1);
      await store.set('a', 'cold', 1, ttl: const Duration(seconds: -1));
      await Future.wait([
        for (var i = 0; i < 8; i++) store.set('a', '$i', Uint8List(7)),
      ]);
      expect((await store.stats()).expired, 1);
      expect((await store.stats()).entryCount, 4);
      await store.set('a', '7', Uint8List(6));
      expect((await store.stats()).entryCount, 4);
      await store.ensureNamespaceVersion('a', 2);
      expect((await store.stats()).entryCount, 0);
      await store.set('b', 'large', Uint8List(27));
      expect((await store.stats()).entryCount, 1);
    });

    test('反复淘汰时复用 SQLite 页，主库及 WAL 大小收敛', () async {
      const limits = PersistentCacheLimits(
        totalEntries: 16,
        totalBytes: 256 * 1024,
      );
      var store = PersistentCacheStore(
        executor: NativeDatabase(dbFile),
        limits: limits,
      );
      addTearDown(() => store.dispose());
      final payload = Uint8List(16 * 1024 - 16);
      final wal = File('${dbFile.path}-wal');
      final phases = <(int, int)>[];
      for (var phase = 0; phase < 4; phase++) {
        for (var i = 0; i < 80; i++) {
          await store.set('lyrics', '$phase/$i', payload);
        }
        final stats = await store.stats();
        expect(stats.entryCount, 16);
        expect(stats.sizeBytes, lessThan(limits.totalBytes));
        phases.add((
          await dbFile.length(),
          await wal.exists() ? await wal.length() : 0,
        ));
      }
      print('SQLite 主库/WAL 字节数 $phases');
      expect(
        phases.map((sizes) => sizes.$1),
        everyElement(lessThan(512 * 1024)),
      );
      expect(
        phases.map((sizes) => sizes.$2),
        everyElement(lessThan(2 * 1024 * 1024)),
      );

      await store.dispose();
      expect(await wal.exists(), isFalse);
      store = PersistentCacheStore(
        executor: NativeDatabase(dbFile),
        limits: limits,
      );
      expect((await store.stats()).entryCount, 16);
      expect(await store.get('lyrics', '3/79'), hasLength(payload.length));
      expect(await store.get('lyrics', '0/0'), isNull);
    });

    test('关闭取消空闲页维护，不留下延迟数据库调用', () async {
      final trace = _StatsTrace();
      final store = PersistentCacheStore(
        executor: NativeDatabase(dbFile).interceptWith(trace),
        limits: const PersistentCacheLimits(totalEntries: 1),
      );
      addTearDown(store.dispose);
      await store.set('lyrics', 'a', 1);
      await store.set('lyrics', 'b', 2);
      await store.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 240));
      expect(trace.maintenanceQueries, 0);
    });

    test('仅 SQLite 确认损坏时重建缓存库并可继续读写', () async {
      final corrupt = await dbFile.writeAsBytes(<int>[
        ...List.filled(48, 0x43),
        ...List.filled(16, 0x00),
      ]);
      final facade = CacheFacade(
        store: createDefaultCacheStore(
          databasePathResolver: () async => corrupt.path,
        ),
      );
      addTearDown(facade.dispose);

      await facade.initialize();
      await facade.set('lyrics', 'fresh', <String, Object?>{'ok': true});
      expect(await facade.get('lyrics', 'fresh'), <String, Object?>{
        'ok': true,
      });
      expect(await corrupt.length(), greaterThan(64));
      expect((await facade.stats()).entryCount, 1);
    });

    test('一般文件系统打开错误不会触发损坏库删除回调', () async {
      var recoveryCalls = 0;
      final missingParent = File('${tempDir.path}/absent/cache.sqlite3');
      final store = PersistentCacheStore(
        executorFactory: () async =>
            throw const FileSystemException('测试一般文件系统错误'),
        corruptDatabaseRecovery: (_) async {
          recoveryCalls++;
          return NativeDatabase(missingParent);
        },
      );
      addTearDown(store.dispose);

      await expectLater(
        store.initialize(),
        throwsA(isA<FileSystemException>()),
      );
      expect(recoveryCalls, 0);
      expect(await File(missingParent.path).parent.exists(), isFalse);
    });

    test('已存在的超配额库在启动后按小批次收敛', () async {
      final old = createStore();
      for (var i = 0; i < 6; i++) {
        await old.set('lyrics', '$i', i);
      }
      await old.set('lyrics', 'expired', 1, ttl: const Duration(hours: 1));
      await old.dispose();
      final database = sqlite3.sqlite3.open(dbFile.path);
      try {
        database.execute(
          "UPDATE cache_entries SET expires_at_ms = 0 WHERE key_debug = 'expired'",
        );
        // 模拟没有使用量统计表的旧库，启动时应从既有记录建立计数。
        database.execute(
          'DROP TRIGGER cache_usage_insert; DROP TRIGGER cache_usage_update; DROP TRIGGER cache_usage_delete; DROP TABLE cache_usage;',
        );
      } finally {
        database.close();
      }
      final store = PersistentCacheStore(
        executor: NativeDatabase(dbFile),
        limits: const PersistentCacheLimits(totalEntries: 2, batch: 2),
      );
      addTearDown(store.dispose);
      final reachedQuota = store
          .watchStats()
          .firstWhere((stats) => stats.entryCount == 2)
          .timeout(const Duration(seconds: 4));
      final result = await reachedQuota;
      expect(result.expired, 1);
      expect(result.removals, 5);
      expect(await store.get('lyrics', '5'), 5);
    });

    test('旧版普通 SQLite 库在分批裁剪后转换并压缩', () async {
      final oldDb = sqlite3.sqlite3.open(dbFile.path);
      final payload = jsonEncode({'lyrics': '字' * (80 * 1024)});
      oldDb.execute('''
CREATE TABLE cache_meta (
  namespace TEXT NOT NULL PRIMARY KEY,
  cache_version INTEGER NOT NULL,
  updated_at_ms INTEGER NOT NULL
)
''');
      oldDb.execute('''
CREATE TABLE cache_entries (
  namespace TEXT NOT NULL, key_hash TEXT NOT NULL, key_debug TEXT NOT NULL,
  payload_type TEXT NOT NULL, payload_blob BLOB, payload_json TEXT,
  expires_at_ms INTEGER, created_at_ms INTEGER NOT NULL, updated_at_ms INTEGER NOT NULL,
  accessed_at_ms INTEGER NOT NULL, size_bytes INTEGER NOT NULL,
  PRIMARY KEY (namespace, key_hash)
)
''');
      oldDb.execute(
        'CREATE INDEX idx_cache_entries_namespace_expire ON cache_entries(namespace, expires_at_ms)',
      );
      oldDb.execute(
        'CREATE INDEX idx_cache_entries_namespace_accessed ON cache_entries(namespace, accessed_at_ms)',
      );
      for (var i = 0; i < 24; i++) {
        oldDb.execute(
          '''
INSERT INTO cache_entries VALUES (?, ?, ?, 'json', NULL, ?, NULL, ?, ?, ?, ?)
''',
          [
            'legacy',
            sha256.convert(utf8.encode('old/$i')).toString(),
            'old/$i',
            payload,
            i,
            i,
            i,
            utf8.encode(payload).length,
          ],
        );
      }
      oldDb.close();
      final before = await dbFile.length();
      expect(before, greaterThan(1024 * 1024));

      final store = PersistentCacheStore(
        executor: NativeDatabase(dbFile),
        limits: const PersistentCacheLimits(
          namespaceEntries: 4,
          namespaceBytes: 512 * 1024,
          totalEntries: 4,
          totalBytes: 512 * 1024,
          batch: 2,
        ),
      );
      final statsReady = store
          .watchStats(namespace: 'legacy')
          .firstWhere(
            (stats) => stats.entryCount <= 2 && stats.sizeBytes <= 512 * 1024,
          );
      await statsReady.timeout(const Duration(seconds: 6));
      // 最后一批删除后还需一个维护间隔执行旧库 VACUUM 转换。
      await Future<void>.delayed(const Duration(milliseconds: 500));
      await store.dispose();

      final after = await dbFile.length();
      print('旧库压缩前后字节数 $before -> $after');
      expect(after, lessThan(768 * 1024));
      final reopened = PersistentCacheStore(
        executor: NativeDatabase(dbFile),
        limits: const PersistentCacheLimits(
          namespaceEntries: 4,
          namespaceBytes: 512 * 1024,
          totalEntries: 4,
          totalBytes: 512 * 1024,
          batch: 2,
        ),
      );
      addTearDown(reopened.dispose);
      expect((await reopened.stats()).entryCount, 2);
      expect(await reopened.get('legacy', 'old/23'), isNotNull);
      expect(await reopened.get('legacy', 'old/0'), isNull);
    });

    test('超过一次淘汰批次时跳过持久写入并清理有限旧记录', () async {
      final store = PersistentCacheStore(
        executor: NativeDatabase.memory(),
        limits: const PersistentCacheLimits(totalBytes: 20, batch: 1),
      );
      addTearDown(store.dispose);
      await store.set('lyrics', 'a', Uint8List(6));
      await store.set('lyrics', 'b', Uint8List(6));
      await expectLater(
        store.set('lyrics', 'c', Uint8List(19)),
        throwsA(isA<CacheCapacityExceeded>()),
      );
      expect((await store.stats()).entryCount, 1);
      expect(await store.get('lyrics', 'b'), hasLength(6));
      expect(await store.get('lyrics', 'c'), isNull);
    });

    test('JSON 配额按编码字节拒绝，保留原值', () async {
      final store = PersistentCacheStore(
        executor: NativeDatabase.memory(),
        limits: const PersistentCacheLimits(entryBytes: 16),
      );
      addTearDown(store.dispose);
      await store.set('lyrics', 'x', '字字字字');
      expect(await store.get('lyrics', 'x'), '字字字字');
      await expectLater(
        store.set('lyrics', 'x', '字字字字字'),
        throwsA(isA<CacheCapacityExceeded>()),
      );
      expect(await store.get('lyrics', 'x'), '字字字字');
      await expectLater(
        store.set('lyrics', 'x', '字' * 4096),
        throwsA(isA<CacheCapacityExceeded>()),
      );
      expect((await store.stats()).writes, 1);
    });

    test('dispose 会等待进行中的初始化并阻止已释放实例重新打开', () async {
      final Completer<QueryExecutor> executorCompleter =
          Completer<QueryExecutor>();
      final PersistentCacheStore store = PersistentCacheStore(
        executorFactory: () => executorCompleter.future,
      );

      final Future<void> initialize = store.initialize();
      await Future<void>.delayed(Duration.zero);
      final Future<void> dispose = store.dispose();
      executorCompleter.complete(NativeDatabase.memory());

      await expectLater(initialize, throwsStateError);
      await dispose;
      await expectLater(store.initialize(), throwsStateError);
    });
  });
}

class _StatsTrace extends QueryInterceptor {
  final scopes = <Object?>[];
  int maintenanceQueries = 0;
  Completer<void>? queryStarted;
  Completer<void>? releaseQuery;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    if (statement.startsWith('PRAGMA freelist_count')) {
      maintenanceQueries++;
    }
    if (statement.contains('COALESCE(SUM(size_bytes), 0)')) {
      scopes.add(args.isEmpty ? null : args.single);
      if (scopes.length == 1 && queryStarted != null) {
        final rows = await super.runSelect(executor, statement, args);
        queryStarted!.complete();
        await releaseQuery!.future;
        return rows;
      }
    }
    return super.runSelect(executor, statement, args);
  }
}
