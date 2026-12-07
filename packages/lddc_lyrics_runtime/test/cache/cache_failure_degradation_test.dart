import 'dart:async';
import 'dart:io';
import 'package:drift/drift.dart'
    show ApplyInterceptor, QueryExecutor, QueryInterceptor;
import 'package:drift/isolate.dart';
import 'package:drift/native.dart';
import 'package:lddc_lyrics_runtime/lddc_lyrics_runtime.dart';
import 'package:test/test.dart';

import '../support/internal_runtime_test_api.dart';

void main() {
  for (final stage in ['initialize', 'read', 'write']) {
    test('缓存$stage基础设施故障不阻断loader，并在退避期停止访问坏库', () async {
      final store = _FaultStore(stage);
      final cache = CacheFacade(store: store);
      addTearDown(cache.dispose);
      var calls = 0;
      for (var i = 0; i < 3; i++) {
        final result = await cache.cachedCall<int>(
          functionIdentifier: 'fixture',
          args: [i],
          loader: () {
            calls++;
            return i;
          },
        );
        expect(result, i);
      }
      expect(calls, 3);
      expect(store.failures, 1);
    });
  }
  test('loader自身异常不能被缓存降级吞掉', () async {
    final cache = CacheFacade(store: _FaultStore('read'));
    addTearDown(cache.dispose);
    final error = ArgumentError('loader defect');
    await expectLater(
      cache.cachedCall<int>(
        functionIdentifier: 'fixture',
        loader: () => throw error,
      ),
      throwsA(same(error)),
    );
  });

  test('退避到期只允许一个恢复探测，恢复后重新命中持久缓存', () async {
    var now = 0;
    final store = _FaultStore('read');
    final cache = CacheFacade(store: store, monotonicMilliseconds: () => now);
    addTearDown(cache.dispose);
    Future<CachedCallResult<int>> fetch(int key) => cache.cachedCallWithStatus(
      functionIdentifier: 'fixture',
      args: [key],
      loader: () => key,
    );
    expect((await fetch(0)).cached, isFalse);
    now = 29999;
    await fetch(1);
    expect(store.reads, 1);

    store.stage = '';
    now = 30000;
    store.readStarted = Completer<void>();
    store.readGate = Completer<void>();
    final probe = fetch(2);
    await store.readStarted!.future;
    final duringProbe = await Future.wait([fetch(3), fetch(4)]);
    expect(duringProbe.map((result) => result.value), [3, 4]);
    expect(store.reads, 2);
    expect(store.writes, 0);
    store.readGate!.complete();
    expect((await probe).cached, isFalse);
    expect((await fetch(2)).cached, isTrue);
    expect(store.writes, 1);
  });

  test('并行失败仅记录一次退避，迟到失败不能延长期限', () async {
    var now = 0;
    final slowFailure = Completer<void>();
    final store = _FaultStore('')..readGate = slowFailure;
    final cache = CacheFacade(store: store, monotonicMilliseconds: () => now);
    addTearDown(cache.dispose);
    Future<int> fetch(String key) => cache.cachedCall(
      functionIdentifier: 'fixture',
      args: [key],
      loader: () => key.length,
    );
    store.readStarted = Completer<void>();
    final slow = fetch('slow');
    await store.readStarted!.future;
    store.readGate = null;
    store.stage = 'read';
    await fetch('first');
    now = 10000;
    slowFailure.complete();
    await slow;
    expect(store.failures, 2);

    store.stage = '';
    now = 30000;
    await fetch('recovered');
    expect(store.reads, 3);
    expect(store.writes, 1);
  });

  test('运行中 SQLite 损坏时重建一次，退避结束后恢复缓存命中', () async {
    var opens = 0;
    var recoveries = 0;
    var now = 0;
    final recoveryStarted = Completer<void>();
    final finishRecovery = Completer<void>();
    final interceptor = _CorruptOneRead();
    final store = PersistentCacheStore(
      executorFactory: () async {
        opens++;
        final executor = NativeDatabase.memory();
        return opens == 1 ? executor.interceptWith(interceptor) : executor;
      },
      corruptDatabaseRecovery: (_) async {
        recoveries++;
        recoveryStarted.complete();
        await finishRecovery.future;
        return NativeDatabase.memory();
      },
    );
    final key = CacheFacade.buildCacheKey(
      functionIdentifier: 'fixture',
      args: const [1],
    );
    await store.ensureNamespaceVersion('default', 1);
    await store.set('default', key, 999);
    final cache = CacheFacade(store: store, monotonicMilliseconds: () => now);
    addTearDown(cache.dispose);
    var loaderCalls = 0;

    final pending = cache.cachedCallWithStatus<int>(
      functionIdentifier: 'fixture',
      args: const [1],
      loader: () => ++loaderCalls,
    );
    await recoveryStarted.future;
    final concurrentInitialize = store.initialize();
    await Future<void>.delayed(Duration.zero);
    expect(opens, 1);
    finishRecovery.complete();
    final result = await pending;
    await concurrentInitialize;
    expect(result.value, 1);
    expect(result.cached, isFalse);
    expect(recoveries, 1);
    expect(loaderCalls, 1);

    now = 30000;
    final restored = await cache.cachedCallWithStatus<int>(
      functionIdentifier: 'fixture',
      args: const [1],
      loader: () => ++loaderCalls,
    );
    expect(restored.value, 2);
    expect(restored.cached, isFalse);
    expect(
      (await cache.cachedCallWithStatus<int>(
        functionIdentifier: 'fixture',
        args: const [1],
        loader: () => ++loaderCalls,
      )).cached,
      isTrue,
    );
    expect(recoveries, 1);
    expect(loaderCalls, 2);
  });

  for (final (resultCode, degraded) in [(10, true), (1, false)]) {
    test('Drift 远程 SQLite 错误 $resultCode 保留正确分类', () async {
      final server = DriftIsolate.inCurrent(
        () => NativeDatabase.memory().interceptWith(
          _RemoteSqlFailure(resultCode),
        ),
      );
      addTearDown(server.shutdownAll);
      final connection = await server.connect();
      final cache = CacheFacade(
        store: PersistentCacheStore(executor: connection.executor),
      );
      addTearDown(cache.dispose);
      var calls = 0;
      final result = cache.cachedCall<int>(
        functionIdentifier: 'fixture',
        loader: () => ++calls,
      );
      if (degraded) {
        expect(await result, 1);
        expect(calls, 1);
      } else {
        await expectLater(
          result,
          throwsA(
            isA<DriftRemoteException>().having(
              (error) => error.remoteCause,
              '原始错误',
              isA<SqliteException>().having(
                (error) => error.resultCode,
                'SQLite 结果码',
                resultCode,
              ),
            ),
          ),
        );
        expect(calls, 0);
      }
    });
  }
}

class _CorruptOneRead extends QueryInterceptor {
  bool corrupt = true;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    if (corrupt && statement.contains('SELECT payload_type')) {
      corrupt = false;
      throw SqliteException(
        extendedResultCode: 26,
        message: 'database disk image is malformed',
      );
    }
    return super.runSelect(executor, statement, args);
  }
}

class _FaultStore implements CacheStore {
  _FaultStore(this.stage);
  String stage;
  var failures = 0;
  var reads = 0;
  var writes = 0;
  Completer<void>? readStarted;
  Completer<void>? readGate;
  void fail(String current) {
    if (stage == current) {
      failures++;
      throw const FileSystemException('fixture infrastructure failure');
    }
  }

  @override
  Future<void> initialize() async => fail('initialize');
  @override
  Future<void> ensureNamespaceVersion(
    String namespace,
    int cacheVersion,
  ) async {}
  @override
  Future<CacheStoreEntry?> getEntry(String namespace, String key) async {
    reads++;
    final started = readStarted;
    if (started != null && !started.isCompleted) {
      started.complete();
    }
    final gate = readGate;
    if (gate != null) {
      await gate.future;
    }
    fail('read');
    return null;
  }

  @override
  Future<void> set(
    String namespace,
    String key,
    Object? value, {
    Duration? ttl,
  }) async {
    fail('write');
    writes++;
  }

  @override
  Future<void> dispose() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RemoteSqlFailure extends QueryInterceptor {
  _RemoteSqlFailure(this.resultCode);
  final int resultCode;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    if (statement.contains('SELECT payload_type')) {
      throw SqliteException(extendedResultCode: resultCode, message: '模拟数据库错误');
    }
    return super.runSelect(executor, statement, args);
  }
}
