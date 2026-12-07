import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';

import 'cache_store.dart';
import 'cache_types.dart';
import 'sqlite_exception_classifier.dart';

part 'persistent_cache_limits.dart';

/// 基于 sqlite 的持久缓存实现（drift 作为数据访问层）。
///
/// 目标：
/// - 命名空间隔离
/// - TTL 到期惰性删除
/// - `cacheVersion` 变化事务清理
/// - 统计可观测（命中率、容量、版本重置次数等）
class PersistentCacheStore extends CacheStore {
  PersistentCacheStore({
    QueryExecutor? executor,
    this._executorFactory,
    this._corruptDatabaseRecovery,
    this._limits = const PersistentCacheLimits(),
  }) : _providedExecutor = executor;

  final QueryExecutor? _providedExecutor;
  final Future<QueryExecutor> Function()? _executorFactory;
  final Future<QueryExecutor> Function(Object corruption)?
  _corruptDatabaseRecovery;
  final PersistentCacheLimits _limits;
  int _evictionRevision = 0;

  int get evictionRevision => _evictionRevision;

  _RawCacheDatabase? _db;
  bool _initialized = false;
  bool _disposed = false;
  Future<void>? _initializeFuture;
  Future<void>? _corruptionRecoveryFuture;

  final _statsWatchers = <String?, Set<MultiStreamController<CacheStats>>>{};
  final _pausedStatsDirty = <MultiStreamController<CacheStats>>{};
  final _dirtyStats = <String?>{};
  Timer? _statsTimer;
  Future<void>? _statsFlush;
  Timer? _maintenanceTimer;
  Future<void>? _maintenance;
  bool _incrementalVacuum = false;
  bool _needsVacuum = false;
  final Map<String, _RuntimeCounters> _namespaceCounters =
      <String, _RuntimeCounters>{};
  final _RuntimeCounters _globalCounters = _RuntimeCounters();

  static const String _metaTable = 'cache_meta';
  static const String _entryTable = 'cache_entries';

  @override
  Future<void> initialize() async {
    if (_disposed) {
      throw StateError('PersistentCacheStore 已释放');
    }
    final recovery = _corruptionRecoveryFuture;
    if (recovery != null) {
      await recovery;
    }
    if (_initialized) {
      return;
    }
    final Future<void>? activeInitialize = _initializeFuture;
    if (activeInitialize != null) {
      await activeInitialize;
      return;
    }
    final Future<void> initializeFuture = _initialize();
    _initializeFuture = initializeFuture;
    try {
      await initializeFuture;
    } finally {
      if (!_initialized) {
        _initializeFuture = null;
      }
    }
  }

  Future<bool> recoverIfCorrupt(Object error) async {
    final recoveryCallback = _corruptDatabaseRecovery;
    if (_disposed ||
        recoveryCallback == null ||
        !isCorruptCacheDatabaseError(error)) {
      return false;
    }
    final active = _corruptionRecoveryFuture;
    if (active != null) {
      await active;
      return true;
    }
    final recovery = _recoverCorruptDatabase(error, recoveryCallback);
    _corruptionRecoveryFuture = recovery;
    try {
      await recovery;
      return true;
    } finally {
      if (identical(_corruptionRecoveryFuture, recovery)) {
        _corruptionRecoveryFuture = null;
      }
    }
  }

  Future<void> _recoverCorruptDatabase(
    Object error,
    Future<QueryExecutor> Function(Object) recoveryCallback,
  ) async {
    final database = _db;
    _db = null;
    _initialized = false;
    _initializeFuture = null;
    if (database != null) {
      try {
        await database.close();
      } catch (_) {
        // The corruption cause decides recovery, even if the damaged connection
        // cannot finish its own close handshake.
      }
    }
    final replacement = await recoveryCallback(error);
    await _initializeExecutor(replacement, allowCorruptRecovery: false);
  }

  Future<void> _initialize() async {
    final QueryExecutor? providedExecutor = _providedExecutor;
    final Future<QueryExecutor> Function()? executorFactory = _executorFactory;
    if (providedExecutor == null && executorFactory == null) {
      throw StateError('PersistentCacheStore 必须注入 executor 或 executorFactory');
    }
    final QueryExecutor executor =
        providedExecutor ?? await executorFactory!.call();
    await _initializeExecutor(executor, allowCorruptRecovery: true);
  }

  Future<void> _initializeExecutor(
    QueryExecutor executor, {
    required bool allowCorruptRecovery,
  }) async {
    final _RawCacheDatabase database = _RawCacheDatabase(executor);
    _db = database;
    try {
      if (_disposed) {
        throw StateError('PersistentCacheStore 已释放');
      }
      await _configureDatabase();
      await _runWithBusyRetry(_createSchema);
      if (_disposed) {
        throw StateError('PersistentCacheStore 已释放');
      }
      _initialized = true;
      _scheduleMaintenance();
    } catch (error, stackTrace) {
      if (identical(_db, database)) {
        _db = null;
      }
      _initialized = false;
      try {
        await database.close();
      } catch (_) {
        // Keep the opening error that determines whether cache recovery is safe.
      }
      final recovery = _corruptDatabaseRecovery;
      if (allowCorruptRecovery &&
          recovery != null &&
          isCorruptCacheDatabaseError(error)) {
        final replacement = await recovery(error);
        await _initializeExecutor(replacement, allowCorruptRecovery: false);
        return;
      }
      Error.throwWithStackTrace(error, stackTrace);
    }
  }

  @override
  Future<void> ensureNamespaceVersion(
    String namespace,
    int cacheVersion,
  ) async {
    await initialize();
    final QueryRow? row = await _db!
        .customSelect(
          '''
SELECT cache_version
FROM $_metaTable
WHERE namespace = ?1
LIMIT 1
''',
          variables: <Variable>[Variable<String>(namespace)],
        )
        .getSingleOrNull();

    final int now = _nowMs();
    if (row == null) {
      await _upsertMeta(
        namespace: namespace,
        cacheVersion: cacheVersion,
        now: now,
      );
      _markStatsDirty(namespace);
      return;
    }

    final int storedVersion = _asInt(row.data['cache_version']) ?? 0;
    if (storedVersion == cacheVersion) {
      await _upsertMeta(
        namespace: namespace,
        cacheVersion: cacheVersion,
        now: now,
      );
      _markStatsDirty(namespace);
      return;
    }

    await _db!.transaction(() async {
      final int removedCount = await _deleteNamespaceRows(namespace);
      final _RuntimeCounters counters = _countersFor(namespace);
      counters.removals += removedCount;
      counters.versionResets += 1;
      _globalCounters.removals += removedCount;
      _globalCounters.versionResets += 1;
      await _upsertMeta(
        namespace: namespace,
        cacheVersion: cacheVersion,
        now: _nowMs(),
      );
    });
    _scheduleMaintenance();
    _markStatsDirty(namespace);
  }

  @override
  Future<CacheStoreEntry?> getEntry(String namespace, String key) async {
    await initialize();
    final String keyHash = _hashKey(key);
    final QueryRow? row = await _db!
        .customSelect(
          '''
SELECT payload_type, payload_blob, payload_json, expires_at_ms
FROM $_entryTable
WHERE namespace = ?1 AND key_hash = ?2 AND key_debug = ?3
LIMIT 1
''',
          variables: <Variable>[
            Variable<String>(namespace),
            Variable<String>(keyHash),
            Variable<String>(key),
          ],
        )
        .getSingleOrNull();

    final _RuntimeCounters counters = _countersFor(namespace);
    if (row == null) {
      counters.misses += 1;
      _globalCounters.misses += 1;
      _markStatsDirty(namespace);
      return null;
    }

    final int now = _nowMs();
    final int? expiresAt = _asInt(row.data['expires_at_ms']);
    if (expiresAt != null && now > expiresAt) {
      final int removed = await _db!.customUpdate(
        '''
DELETE FROM $_entryTable
WHERE namespace = ?1 AND key_hash = ?2 AND key_debug = ?3
''',
        variables: <Variable>[
          Variable<String>(namespace),
          Variable<String>(keyHash),
          Variable<String>(key),
        ],
      );
      if (removed > 0) {
        counters.expired += 1;
        counters.removals += removed;
        _globalCounters.expired += 1;
        _globalCounters.removals += removed;
      }
      counters.misses += 1;
      _globalCounters.misses += 1;
      _markStatsDirty(namespace);
      return null;
    }

    final Object? value;
    try {
      value = _decodePayload(
        payloadType: row.data['payload_type'],
        payloadBlob: row.data['payload_blob'],
        payloadJson: row.data['payload_json'],
      );
    } catch (_) {
      final int removed = await _db!.customUpdate(
        '''
DELETE FROM $_entryTable
WHERE namespace = ?1 AND key_hash = ?2 AND key_debug = ?3
''',
        variables: <Variable>[
          Variable<String>(namespace),
          Variable<String>(keyHash),
          Variable<String>(key),
        ],
      );
      if (removed > 0) {
        counters.removals += removed;
        _globalCounters.removals += removed;
      }
      counters.misses += 1;
      _globalCounters.misses += 1;
      _markStatsDirty(namespace);
      return null;
    }

    await _db!.customUpdate(
      '''
UPDATE $_entryTable
SET accessed_at_ms = ?1
WHERE namespace = ?2 AND key_hash = ?3 AND key_debug = ?4
''',
      variables: <Variable>[
        Variable<int>(now),
        Variable<String>(namespace),
        Variable<String>(keyHash),
        Variable<String>(key),
      ],
    );

    counters.hits += 1;
    _globalCounters.hits += 1;
    _markStatsDirty(namespace);
    return CacheStoreEntry(value: value, expiresAtMs: expiresAt);
  }

  @override
  Future<void> set(
    String namespace,
    String key,
    Object? value, {
    Duration? ttl,
  }) async {
    await initialize();
    if (!isSupportedCacheValue(value)) {
      throw ArgumentError.value(value, 'value', '缓存值类型不受支持');
    }
    final int now = _nowMs();
    final int? expiresAt = ttl == null ? null : now + ttl.inMilliseconds;
    final keyBytes = _encodeStorageKey(key);
    final _EncodedPayload encoded = _encodeForStorage(keyBytes.length, value);
    final String keyHash = sha256.convert(keyBytes).toString();
    final removed = await _runWithBusyRetry(
      () => _db!.transaction(
        () => _writeBounded(
          namespace,
          key,
          keyHash,
          keyBytes.length,
          encoded,
          now,
          expiresAt,
        ),
      ),
    );
    _recordEvictions(removed);
    final _RuntimeCounters counters = _countersFor(namespace);
    counters.writes += 1;
    _globalCounters.writes += 1;
    _markStatsDirty(namespace);
  }

  Future<void> _upsertEntry(
    String namespace,
    String key,
    String keyHash,
    _EncodedPayload encoded,
    int now,
    int? expiresAt,
  ) async {
    await _db!.customInsert(
      '''
INSERT INTO $_entryTable (
  namespace, key_hash, key_debug, payload_type, payload_blob, payload_json,
  expires_at_ms, created_at_ms, updated_at_ms, accessed_at_ms, size_bytes
) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)
ON CONFLICT(namespace, key_hash) DO UPDATE SET
  key_debug = excluded.key_debug,
  payload_type = excluded.payload_type,
  payload_blob = excluded.payload_blob,
  payload_json = excluded.payload_json,
  expires_at_ms = excluded.expires_at_ms,
  updated_at_ms = excluded.updated_at_ms,
  accessed_at_ms = excluded.accessed_at_ms,
  size_bytes = excluded.size_bytes
''',
      variables: <Variable>[
        Variable<String>(namespace),
        Variable<String>(keyHash),
        Variable<String>(key),
        Variable<String>(encoded.payloadType),
        Variable<Uint8List>(encoded.payloadBlob),
        Variable<String>(encoded.payloadJson),
        Variable<int>(expiresAt),
        Variable<int>(now),
        Variable<int>(now),
        Variable<int>(now),
        Variable<int>(encoded.sizeBytes),
      ],
    );
  }

  @override
  Future<Object?> updateAtomically(
    String namespace,
    String key,
    Object? Function(Object? current) update, {
    Duration? ttl,
  }) async {
    await initialize();
    final keyBytes = _encodeStorageKey(key);
    final String keyHash = sha256.convert(keyBytes).toString();
    Object? updatedValue;
    bool hadValue = false;
    final removed = await _runWithBusyRetry(
      () => _db!.transaction(() async {
        hadValue = false;
        final QueryRow? row = await _db!
            .customSelect(
              '''
SELECT payload_type, payload_blob, payload_json, expires_at_ms
FROM $_entryTable
WHERE namespace = ?1 AND key_hash = ?2 AND key_debug = ?3
LIMIT 1
''',
              variables: <Variable>[
                Variable<String>(namespace),
                Variable<String>(keyHash),
                Variable<String>(key),
              ],
            )
            .getSingleOrNull();
        final int now = _nowMs();
        Object? current;
        if (row != null) {
          final int? expiresAt = _asInt(row.data['expires_at_ms']);
          if (expiresAt == null || now <= expiresAt) {
            try {
              current = _decodePayload(
                payloadType: row.data['payload_type'],
                payloadBlob: row.data['payload_blob'],
                payloadJson: row.data['payload_json'],
              );
              hadValue = true;
            } catch (_) {
              // 损坏值按未命中处理，随后由 update 回调生成合法替代值。
            }
          }
        }
        updatedValue = update(current);
        if (!isSupportedCacheValue(updatedValue)) {
          throw ArgumentError.value(updatedValue, 'updatedValue', '缓存值类型不受支持');
        }
        final _EncodedPayload encoded = _encodeForStorage(
          keyBytes.length,
          updatedValue,
        );
        final int? expiresAt = ttl == null ? null : now + ttl.inMilliseconds;
        return _writeBounded(
          namespace,
          key,
          keyHash,
          keyBytes.length,
          encoded,
          now,
          expiresAt,
        );
      }),
    );
    _recordEvictions(removed);
    final _RuntimeCounters counters = _countersFor(namespace);
    if (hadValue) {
      counters.hits += 1;
      _globalCounters.hits += 1;
    } else {
      counters.misses += 1;
      _globalCounters.misses += 1;
    }
    counters.writes += 1;
    _globalCounters.writes += 1;
    _markStatsDirty(namespace);
    return updatedValue;
  }

  @override
  Future<void> remove(String namespace, String key) async {
    await initialize();
    final String keyHash = _hashKey(key);
    final int removed = await _db!.customUpdate(
      '''
DELETE FROM $_entryTable
WHERE namespace = ?1 AND key_hash = ?2 AND key_debug = ?3
''',
      variables: <Variable>[
        Variable<String>(namespace),
        Variable<String>(keyHash),
        Variable<String>(key),
      ],
    );
    if (removed > 0) {
      final _RuntimeCounters counters = _countersFor(namespace);
      counters.removals += removed;
      _globalCounters.removals += removed;
      _scheduleMaintenance();
    }
    _markStatsDirty(namespace);
  }

  @override
  Future<void> clearNamespace(String namespace) async {
    await initialize();
    final int removed = await _deleteNamespaceRows(namespace);
    if (removed > 0) {
      final _RuntimeCounters counters = _countersFor(namespace);
      counters.removals += removed;
      _globalCounters.removals += removed;
      _scheduleMaintenance();
    }
    _markStatsDirty(namespace);
  }

  @override
  Future<void> clearAll() async {
    await initialize();
    final ({int total, Map<String, int> byNamespace}) removed = await _db!
        .transaction(() async {
          final List<QueryRow> rows = await _db!.customSelect('''
SELECT namespace, COUNT(*) AS entry_count
FROM $_entryTable
GROUP BY namespace
''').get();
          final Map<String, int> byNamespace = <String, int>{};
          int total = 0;
          for (final QueryRow row in rows) {
            final Object? namespaceRaw = row.data['namespace'];
            final int count = _asInt(row.data['entry_count']) ?? 0;
            if (namespaceRaw is String && count > 0) {
              byNamespace[namespaceRaw] = count;
              total += count;
            }
          }
          await _db!.customUpdate('DELETE FROM $_entryTable');
          await _db!.customUpdate('DELETE FROM $_metaTable');
          return (total: total, byNamespace: byNamespace);
        });
    if (removed.total > 0) {
      _globalCounters.removals += removed.total;
      _scheduleMaintenance();
      for (final MapEntry<String, int> entry in removed.byNamespace.entries) {
        _countersFor(entry.key).removals += entry.value;
        _markStatsDirty(entry.key);
      }
    }
    _markStatsDirty(null);
  }

  @override
  Future<CacheStats> stats({String? namespace}) async {
    await initialize();
    final QueryRow row;
    if (namespace == null) {
      row = await _db!.customSelect('''
SELECT COUNT(*) AS entry_count, COALESCE(SUM(size_bytes), 0) AS size_bytes
FROM $_entryTable
''').getSingle();
    } else {
      row = await _db!
          .customSelect(
            '''
SELECT COUNT(*) AS entry_count, COALESCE(SUM(size_bytes), 0) AS size_bytes
FROM $_entryTable
WHERE namespace = ?1
''',
            variables: <Variable>[Variable<String>(namespace)],
          )
          .getSingle();
    }

    final int entryCount = _asInt(row.data['entry_count']) ?? 0;
    final int sizeBytes = _asInt(row.data['size_bytes']) ?? 0;
    final _RuntimeCounters counters = namespace == null
        ? _globalCounters
        : _countersFor(namespace);
    return CacheStats(
      namespace: namespace,
      entryCount: entryCount,
      sizeBytes: sizeBytes,
      hits: counters.hits,
      misses: counters.misses,
      writes: counters.writes,
      removals: counters.removals,
      expired: counters.expired,
      versionResets: counters.versionResets,
    );
  }

  @override
  Stream<CacheStats> watchStats({String? namespace, bool emitCurrent = true}) =>
      Stream<CacheStats>.multi((controller) {
        if (_disposed) {
          unawaited(controller.close());
          return;
        }
        void attach() {
          _statsWatchers.putIfAbsent(namespace, () => {}).add(controller);
        }

        void detach() {
          final watchers = _statsWatchers[namespace];
          watchers?.remove(controller);
          _pausedStatsDirty.remove(controller);
          if (watchers?.isEmpty ?? false) {
            _statsWatchers.remove(namespace);
            _dirtyStats.remove(namespace);
          }
        }

        controller
          ..onCancel = detach
          ..onResume = () {
            if (_pausedStatsDirty.remove(controller)) {
              _markStatsDirty(namespace, includeGlobal: false);
            }
          };
        attach();
        if (emitCurrent) {
          _markStatsDirty(namespace, includeGlobal: false);
        }
      });

  @override
  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _maintenanceTimer?.cancel();
    _maintenanceTimer = null;
    _statsTimer?.cancel();
    _statsTimer = null;
    _dirtyStats.clear();
    _pausedStatsDirty.clear();
    final watchers = _statsWatchers.values.expand((items) => items).toList();
    _statsWatchers.clear();
    for (final controller in watchers) {
      unawaited(controller.close());
    }
    final Future<void>? activeInitialize = _initializeFuture;
    if (activeInitialize != null) {
      try {
        await activeInitialize;
      } catch (_) {
        // 初始化失败路径已经负责关闭自己创建的数据库执行器。
      }
    }
    await _statsFlush;
    await _maintenance;
    await _db?.close();
    _db = null;
    _initialized = false;
    _initializeFuture = null;
    _namespaceCounters.clear();
  }

  Future<void> _configureDatabase() async {
    await _runWithBusyRetry(
      () => _db!.customStatement('PRAGMA busy_timeout = 5000'),
    );
    // 新库启用增量回收。既有库的模式由 SQLite 保留，避免启动时重写整个库。
    final vacuumMode = await _db!
        .customSelect('PRAGMA auto_vacuum')
        .getSingle();
    final autoVacuum = vacuumMode.data.values.single;
    if (autoVacuum == 0) {
      await _db!.customStatement('PRAGMA auto_vacuum = INCREMENTAL');
      final mode = await _db!.customSelect('PRAGMA auto_vacuum').getSingle();
      _incrementalVacuum = mode.data.values.single == 2;
      _needsVacuum = !_incrementalVacuum;
    } else {
      _incrementalVacuum = autoVacuum == 2;
    }
    await _runWithBusyRetry(
      () => _db!.customStatement('PRAGMA journal_mode = WAL'),
    );
    await _runWithBusyRetry(
      () => _db!.customStatement('PRAGMA synchronous = NORMAL'),
    );
    // 自动检查点按 256 页触发，回收后 WAL 的保留目标为 2 MiB。
    // 被其他读取连接固定住的 WAL 可以暂时超过该目标。
    await _db!.customStatement('PRAGMA wal_autocheckpoint = 256');
    await _db!.customStatement('PRAGMA journal_size_limit = 2097152');
  }

  Future<void> _createSchema() async {
    await _db!.customStatement('''
CREATE TABLE IF NOT EXISTS $_metaTable (
  namespace TEXT NOT NULL PRIMARY KEY,
  cache_version INTEGER NOT NULL,
  updated_at_ms INTEGER NOT NULL
)
''');
    await _db!.customStatement('''
CREATE TABLE IF NOT EXISTS $_entryTable (
  namespace TEXT NOT NULL,
  key_hash TEXT NOT NULL,
  key_debug TEXT NOT NULL,
  payload_type TEXT NOT NULL,
  payload_blob BLOB,
  payload_json TEXT,
  expires_at_ms INTEGER,
  created_at_ms INTEGER NOT NULL,
  updated_at_ms INTEGER NOT NULL,
  accessed_at_ms INTEGER NOT NULL,
  size_bytes INTEGER NOT NULL,
  PRIMARY KEY (namespace, key_hash)
)
''');
    await _db!.customStatement('''
CREATE INDEX IF NOT EXISTS idx_cache_entries_namespace_expire
ON $_entryTable (namespace, expires_at_ms)
''');
    await _db!.customStatement('''
CREATE INDEX IF NOT EXISTS idx_cache_entries_namespace_accessed
ON $_entryTable (namespace, accessed_at_ms)
''');
    await _createUsageSchema();
  }

  Future<void> _upsertMeta({
    required String namespace,
    required int cacheVersion,
    required int now,
  }) {
    return _db!.customInsert(
      '''
INSERT INTO $_metaTable (namespace, cache_version, updated_at_ms)
VALUES (?1, ?2, ?3)
ON CONFLICT(namespace) DO UPDATE SET
  cache_version = excluded.cache_version,
  updated_at_ms = excluded.updated_at_ms
''',
      variables: <Variable>[
        Variable<String>(namespace),
        Variable<int>(cacheVersion),
        Variable<int>(now),
      ],
    );
  }

  Future<int> _deleteNamespaceRows(String namespace) {
    return _db!.customUpdate(
      '''
DELETE FROM $_entryTable
WHERE namespace = ?1
''',
      variables: <Variable>[Variable<String>(namespace)],
    );
  }

  void _markStatsDirty(String? namespace, {bool includeGlobal = true}) {
    if (_disposed || _statsWatchers.isEmpty) {
      return;
    }
    _markStatsScope(namespace);
    if (includeGlobal && namespace != null) {
      _markStatsScope(null);
    }
    _scheduleStatsFlush();
  }

  void _markStatsScope(String? namespace) {
    final watchers = _statsWatchers[namespace];
    if (watchers == null) {
      return;
    }
    for (final controller in watchers) {
      if (controller.isPaused) {
        // 暂停时只记一次失效，恢复时取最新快照，避免积压每次统计。
        _pausedStatsDirty.add(controller);
      } else {
        _dirtyStats.add(namespace);
      }
    }
  }

  void _scheduleStatsFlush() {
    if (_disposed ||
        _statsTimer != null ||
        _statsFlush != null ||
        _dirtyStats.isEmpty) {
      return;
    }
    // 合并已提交的变更。统计走单独的一次性任务，缓存读写不等待 COUNT/SUM。
    _statsTimer = Timer(const Duration(milliseconds: 16), () {
      _statsTimer = null;
      _statsFlush = _flushStats().whenComplete(() {
        _statsFlush = null;
        _scheduleStatsFlush();
      });
    });
  }

  Future<void> _flushStats() async {
    final scopes = _dirtyStats.toList(growable: false);
    _dirtyStats.clear();
    for (final namespace in scopes) {
      if (_disposed) {
        return;
      }
      final watchers = _statsWatchers[namespace];
      if (watchers == null) {
        continue;
      }
      try {
        final snapshot = await stats(namespace: namespace);
        if (!_disposed && identical(_statsWatchers[namespace], watchers)) {
          for (final controller in watchers) {
            if (controller.isPaused) {
              _pausedStatsDirty.add(controller);
            } else {
              controller.add(snapshot);
            }
          }
        }
      } catch (error, stackTrace) {
        if (!_disposed && identical(_statsWatchers[namespace], watchers)) {
          for (final controller in watchers) {
            if (controller.isPaused) {
              _pausedStatsDirty.add(controller);
            } else {
              controller.addError(error, stackTrace);
            }
          }
        }
      }
    }
  }

  _RuntimeCounters _countersFor(String namespace) {
    return _namespaceCounters.putIfAbsent(namespace, _RuntimeCounters.new);
  }

  _EncodedPayload _encodePayload(Object? value, int byteLimit) {
    if (value is Uint8List) {
      if (value.length > byteLimit) {
        throw const CacheCapacityExceeded();
      }
      return _EncodedPayload(
        payloadType: 'bytes',
        // 缓存写入必须隔离调用方持有的 Uint8List；否则调用方在 await 后复用/修改原数组，
        // 可能让已经提交给数据库的缓存内容跟着变化，排查起来会非常困难。
        payloadBlob: Uint8List.fromList(value),
        payloadJson: null,
        sizeBytes: value.length,
      );
    }
    // 编码器每次输出一个有界字节块，超额时直接停止，避免先生成完整 JSON。
    final output = _CacheJsonSink(byteLimit);
    JsonUtf8Encoder().startChunkedConversion(output)
      ..add(value)
      ..close();
    return _EncodedPayload(
      payloadType: 'json',
      payloadBlob: null,
      payloadJson: utf8.decode(output.bytes.takeBytes()),
      sizeBytes: output.length,
    );
  }

  Object? _decodePayload({
    required Object? payloadType,
    required Object? payloadBlob,
    required Object? payloadJson,
  }) {
    final String type = payloadType is String ? payloadType : '';
    if (type == 'bytes') {
      if (payloadBlob is Uint8List) {
        return payloadBlob;
      }
      if (payloadBlob is List<int>) {
        // sqlite/web 后端有时以普通 List<int> 返回 BLOB，这里只做类型收敛。
        return Uint8List.fromList(payloadBlob);
      }
      throw const FormatException('invalid bytes payload');
    }
    if (type == 'json') {
      if (payloadJson is! String) {
        throw const FormatException('invalid json payload');
      }
      return jsonDecode(payloadJson);
    }
    throw const FormatException('unsupported payload type');
  }

  String _hashKey(String key) {
    return sha256.convert(utf8.encode(key)).toString();
  }

  int _nowMs() => DateTime.now().toUtc().millisecondsSinceEpoch;

  int? _asInt(Object? raw) {
    if (raw is int) {
      return raw;
    }
    if (raw is BigInt) {
      return raw.toInt();
    }
    if (raw is double && raw.isFinite) {
      return raw.toInt();
    }
    if (raw is String) {
      return int.tryParse(raw);
    }
    return null;
  }

  Future<T> _runWithBusyRetry<T>(Future<T> Function() operation) async {
    const List<Duration> delays = <Duration>[
      Duration(milliseconds: 20),
      Duration(milliseconds: 80),
      Duration(milliseconds: 200),
    ];
    for (int attempt = 0; ; attempt += 1) {
      try {
        return await operation();
      } on Object catch (error) {
        if (!isTransientSqliteBusyError(error) || attempt >= delays.length) {
          rethrow;
        }
        await Future<void>.delayed(delays[attempt]);
      }
    }
  }
}

final class _EncodedPayload {
  const _EncodedPayload({
    required this.payloadType,
    required this.payloadBlob,
    required this.payloadJson,
    required this.sizeBytes,
  });

  final String payloadType;
  final Uint8List? payloadBlob;
  final String? payloadJson;
  final int sizeBytes;
}

final class _RuntimeCounters {
  int hits = 0;
  int misses = 0;
  int writes = 0;
  int removals = 0;
  int expired = 0;
  int versionResets = 0;
}

/// 手写 Drift runtime 适配器，不是 `.g.dart` 生成文件。
///
/// 这里用 `customSelect/customInsert/customUpdate` 自己维护 SQL schema，只借用
/// Drift 的 executor、事务和关闭生命周期；`allTables` 为空是有意为之。
final class _RawCacheDatabase extends GeneratedDatabase {
  _RawCacheDatabase(super.executor);

  @override
  int get schemaVersion => 1;

  @override
  Iterable<TableInfo<Table, dynamic>> get allTables =>
      const <TableInfo<Table, dynamic>>[];
}
