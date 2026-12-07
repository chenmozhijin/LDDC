part of 'persistent_cache_store.dart';

/// 有效载荷与 UTF-8 键的逻辑配额。SQLite 页和 WAL 大小另计。
final class PersistentCacheLimits {
  const PersistentCacheLimits({
    this.keyBytes = 8 * 1024,
    this.entryBytes = 512 * 1024,
    this.namespaceEntries = 2048,
    this.namespaceBytes = 32 * 1024 * 1024,
    this.totalEntries = 4096,
    this.totalBytes = 48 * 1024 * 1024,
    this.batch = 32,
  }) : assert(keyBytes > 0 && entryBytes > 0 && batch > 0),
       assert(namespaceEntries > 0 && totalEntries > 0),
       assert(namespaceBytes > 0 && totalBytes > 0);

  final int keyBytes;
  final int entryBytes;
  final int namespaceEntries;
  final int namespaceBytes;
  final int totalEntries;
  final int totalBytes;
  final int batch;
}

extension on PersistentCacheStore {
  static const _entries = PersistentCacheStore._entryTable;
  static const _usage = 'cache_usage';
  static const _rowBytes = 'size_bytes + length(CAST(key_debug AS BLOB))';

  Future<void> _createUsageSchema() => _db!.transaction(() async {
    await _db!.customStatement('''
CREATE TABLE IF NOT EXISTS $_usage (
  is_global INTEGER NOT NULL, namespace TEXT NOT NULL,
  entries INTEGER NOT NULL, bytes INTEGER NOT NULL,
  PRIMARY KEY (is_global, namespace)
)
''');
    // 已存在的缓存仅首次升级时聚合一次，只在 SQLite 内扫描，不搬运歌词内容。
    final initialized = await _db!
        .customSelect(
          "SELECT 1 FROM $_usage WHERE is_global = 1 AND namespace = ''",
        )
        .getSingleOrNull();
    if (initialized == null) {
      await _db!.customStatement('''
INSERT INTO $_usage
SELECT 0, namespace, COUNT(*), SUM($_rowBytes) FROM $_entries GROUP BY namespace
''');
      await _db!.customStatement('''
INSERT INTO $_usage SELECT 1, '', COUNT(*), COALESCE(SUM($_rowBytes), 0) FROM $_entries
''');
    }
    const newBytes = 'NEW.size_bytes + length(CAST(NEW.key_debug AS BLOB))';
    const oldBytes = 'OLD.size_bytes + length(CAST(OLD.key_debug AS BLOB))';
    // 触发器与原记录同事务提交。删除、版本重置和换值都共用同一组计数。
    await _db!.customStatement('''
CREATE TRIGGER IF NOT EXISTS cache_usage_insert AFTER INSERT ON $_entries BEGIN
  INSERT INTO $_usage VALUES (0, NEW.namespace, 1, $newBytes)
    ON CONFLICT(is_global, namespace) DO UPDATE
    SET entries = entries + 1, bytes = bytes + $newBytes;
  UPDATE $_usage SET entries = entries + 1, bytes = bytes + $newBytes WHERE is_global = 1;
END
''');
    await _db!.customStatement('''
CREATE TRIGGER IF NOT EXISTS cache_usage_delete AFTER DELETE ON $_entries BEGIN
  UPDATE $_usage SET entries = entries - 1, bytes = bytes - ($oldBytes)
    WHERE is_global = 1 OR namespace = OLD.namespace;
  DELETE FROM $_usage WHERE is_global = 0 AND namespace = OLD.namespace AND entries = 0;
END
''');
    await _db!.customStatement('''
CREATE TRIGGER IF NOT EXISTS cache_usage_update AFTER UPDATE OF size_bytes, key_debug ON $_entries BEGIN
  UPDATE $_usage SET bytes = bytes + ($newBytes) - ($oldBytes)
    WHERE is_global = 1 OR namespace = NEW.namespace;
END
''');
    await _db!.customStatement('''
CREATE INDEX IF NOT EXISTS idx_cache_entries_expire
ON $_entries (expires_at_ms) WHERE expires_at_ms IS NOT NULL
''');
    await _db!.customStatement('''
CREATE INDEX IF NOT EXISTS idx_cache_entries_accessed ON $_entries (accessed_at_ms)
''');
  });

  List<int> _encodeStorageKey(String key) {
    // UTF-8 字节数不会少于 UTF-16 代码单元数，先用长度挡住过大的键。
    if (key.length > _limits.keyBytes) {
      throw const CacheCapacityExceeded();
    }
    final bytes = utf8.encode(key);
    if (bytes.length > _limits.keyBytes) {
      throw const CacheCapacityExceeded();
    }
    return bytes;
  }

  _EncodedPayload _encodeForStorage(int keySize, Object? value) {
    final entryLimit = math.min(
      _limits.entryBytes,
      math.min(_limits.namespaceBytes, _limits.totalBytes),
    );
    if (keySize > entryLimit) {
      throw const CacheCapacityExceeded();
    }
    return _encodePayload(value, entryLimit - keySize);
  }

  Future<({bool stored, List<QueryRow> expired, List<QueryRow> evicted})>
  _writeBounded(
    String namespace,
    String key,
    String keyHash,
    int keySize,
    _EncodedPayload encoded,
    int now,
    int? expiresAt,
  ) async {
    final expired = await _expiredRows(now);
    await _deleteQuotaRows(expired);

    final previous = await _db!
        .customSelect(
          '''
SELECT $_rowBytes AS bytes FROM $_entries WHERE namespace = ?1 AND key_hash = ?2
''',
          variables: [Variable(namespace), Variable(keyHash)],
        )
        .getSingleOrNull();
    final rows = await _db!
        .customSelect(
          '''
SELECT is_global, entries, bytes FROM $_usage
WHERE (is_global = 1 AND namespace = '') OR (is_global = 0 AND namespace = ?1)
''',
          variables: [Variable(namespace)],
        )
        .get();
    final entryDelta = previous == null ? 1 : 0;
    final byteDelta =
        encoded.sizeBytes + keySize - (previous?.read<int>('bytes') ?? 0);
    int scopeCount = entryDelta, scopeBytes = byteDelta;
    int totalCount = entryDelta, totalBytes = byteDelta;
    for (final row in rows) {
      if (row.read<int>('is_global') == 1) {
        totalCount += row.read<int>('entries');
        totalBytes += row.read<int>('bytes');
      } else {
        scopeCount += row.read<int>('entries');
        scopeBytes += row.read<int>('bytes');
      }
    }

    final evicted = <QueryRow>[];
    bool exceedsScope() =>
        scopeCount > _limits.namespaceEntries ||
        scopeBytes > _limits.namespaceBytes;
    bool exceedsTotal() =>
        totalCount > _limits.totalEntries || totalBytes > _limits.totalBytes;
    if (exceedsScope()) {
      final candidates = await _db!
          .customSelect(
            '''
SELECT rowid, namespace, $_rowBytes AS bytes FROM $_entries
WHERE namespace = ?1 AND key_hash != ?2
ORDER BY accessed_at_ms, rowid LIMIT ?3
''',
            variables: [
              Variable(namespace),
              Variable(keyHash),
              Variable(_limits.batch),
            ],
          )
          .get();
      for (final item in candidates) {
        if (!exceedsScope()) break;
        evicted.add(item);
        final bytes = item.read<int>('bytes');
        scopeCount--;
        scopeBytes -= bytes;
        totalCount--;
        totalBytes -= bytes;
      }
      await _deleteQuotaRows(evicted);
    }
    if (!exceedsScope() && exceedsTotal() && evicted.length < _limits.batch) {
      final candidates = await _db!
          .customSelect(
            '''
SELECT rowid, namespace, $_rowBytes AS bytes FROM $_entries
WHERE NOT (namespace = ?1 AND key_hash = ?2)
ORDER BY accessed_at_ms, rowid LIMIT ?3
''',
            variables: [
              Variable(namespace),
              Variable(keyHash),
              Variable(_limits.batch - evicted.length),
            ],
          )
          .get();
      final older = <QueryRow>[];
      for (final item in candidates) {
        if (!exceedsTotal()) break;
        older.add(item);
        totalCount--;
        totalBytes -= item.read<int>('bytes');
      }
      await _deleteQuotaRows(older);
      evicted.addAll(older);
    }
    final stored = !exceedsScope() && !exceedsTotal();
    if (stored) {
      await _upsertEntry(namespace, key, keyHash, encoded, now, expiresAt);
    }
    return (stored: stored, expired: expired, evicted: evicted);
  }

  Future<void> _deleteQuotaRows(List<QueryRow> rows) async {
    if (rows.isEmpty) return;
    final ids = rows.map((row) => row.read<int>('rowid')).join(',');
    await _db!.customUpdate('DELETE FROM $_entries WHERE rowid IN ($ids)');
  }

  void _recordEvictions(
    ({bool stored, List<QueryRow> expired, List<QueryRow> evicted}) result,
  ) {
    if (result.expired.isNotEmpty || result.evicted.isNotEmpty) {
      _evictionRevision++;
      _scheduleMaintenance();
    }
    for (final (rows, expired) in [
      (result.expired, true),
      (result.evicted, false),
    ]) {
      for (final row in rows) {
        final namespace = row.read<String>('namespace');
        final counters = _countersFor(namespace);
        counters.removals++;
        _globalCounters.removals++;
        if (expired) {
          counters.expired++;
          _globalCounters.expired++;
        }
        _markStatsDirty(namespace);
      }
    }
    if (!result.stored) throw const CacheCapacityExceeded();
  }

  Future<List<QueryRow>> _expiredRows(int now) => _db!
      .customSelect(
        '''
SELECT rowid, namespace FROM $_entries
WHERE expires_at_ms < ?1 ORDER BY expires_at_ms, rowid LIMIT ?2
''',
        variables: [Variable(now), Variable(_limits.batch)],
      )
      .get();

  void _scheduleMaintenance() {
    if (_disposed || _maintenance != null) return;
    _maintenanceTimer?.cancel();
    // 启动及删除后等一小段空闲时间，再分批清理旧缓存与空闲页。
    // 每轮事务只处理一个批次，避免启动时持续占有写锁。
    _maintenanceTimer = Timer(const Duration(milliseconds: 200), () {
      _maintenanceTimer = null;
      _maintenance = _runMaintenance();
    });
  }

  Future<void> _runMaintenance() async {
    var more = false;
    try {
      final removed = await _db!.transaction(() async {
        final expired = await _expiredRows(_nowMs());
        if (expired.isNotEmpty) {
          await _deleteQuotaRows(expired);
          return (stored: true, expired: expired, evicted: <QueryRow>[]);
        }
        final overQuota = await _db!
            .customSelect(
              '''
SELECT is_global, namespace, entries, bytes FROM $_usage
WHERE (is_global = 0 AND (entries > ?1 OR bytes > ?2))
   OR (is_global = 1 AND (entries > ?3 OR bytes > ?4))
ORDER BY is_global LIMIT 1
''',
              variables: [
                Variable(_limits.namespaceEntries),
                Variable(_limits.namespaceBytes),
                Variable(_limits.totalEntries),
                Variable(_limits.totalBytes),
              ],
            )
            .getSingleOrNull();
        if (overQuota == null) {
          return (stored: true, expired: <QueryRow>[], evicted: <QueryRow>[]);
        }
        final global = overQuota.read<int>('is_global') == 1;
        final candidates = await _db!
            .customSelect(
              '''
SELECT rowid, namespace, $_rowBytes AS bytes FROM $_entries
${global ? '' : 'WHERE namespace = ?1'}
ORDER BY accessed_at_ms, rowid LIMIT ${global ? '?1' : '?2'}
''',
              variables: [
                if (!global) Variable(overQuota.read<String>('namespace')),
                Variable(_limits.batch),
              ],
            )
            .get();
        var count = overQuota.read<int>('entries');
        var bytes = overQuota.read<int>('bytes');
        final countLimit = global
            ? _limits.totalEntries
            : _limits.namespaceEntries;
        final byteLimit = global ? _limits.totalBytes : _limits.namespaceBytes;
        final evicted = <QueryRow>[];
        for (final row in candidates) {
          if (count <= countLimit && bytes <= byteLimit) break;
          evicted.add(row);
          count--;
          bytes -= row.read<int>('bytes');
        }
        await _deleteQuotaRows(evicted);
        return (stored: true, expired: <QueryRow>[], evicted: evicted);
      });
      _recordEvictions(removed);
      more = removed.expired.isNotEmpty || removed.evicted.isNotEmpty;
      if (!more && _needsVacuum) {
        // SQLite 仅在 VACUUM 时把旧库转换为 incremental auto-vacuum。
        // 先按单批规则裁至逻辑预算，再异步压缩，避免同步卡住调用方。
        await _db!.customStatement('VACUUM');
        final mode = await _db!.customSelect('PRAGMA auto_vacuum').getSingle();
        _incrementalVacuum = mode.data.values.single == 2;
        _needsVacuum = false;
      }
      if (!_disposed && _incrementalVacuum) {
        final pages = await _db!
            .customSelect('PRAGMA freelist_count')
            .getSingle();
        if (pages.data.values.single as int > 0) {
          await _db!.customSelect('PRAGMA incremental_vacuum(64)').get();
          await _db!.customSelect('PRAGMA wal_checkpoint(PASSIVE)').get();
          more = (pages.data.values.single as int) > 64;
        }
      }
    } on Object catch (error, stackTrace) {
      // 维护可在下次写入继续，意外的编程错误交给现有异步错误边界。
      if (!isCacheInfrastructureError(error)) {
        Zone.current.handleUncaughtError(error, stackTrace);
      }
    } finally {
      _maintenance = null;
      if (more) _scheduleMaintenance();
    }
  }
}

final class _CacheJsonSink extends ByteConversionSink {
  _CacheJsonSink(this.limit);

  final int limit;
  final bytes = BytesBuilder();
  int length = 0;

  @override
  void add(List<int> chunk) => addSlice(chunk, 0, chunk.length, false);

  @override
  void addSlice(List<int> chunk, int start, int end, bool isLast) {
    final count = end - start;
    if (count > limit - length) {
      throw const CacheCapacityExceeded();
    }
    length += count;
    bytes.add(
      chunk is Uint8List
          ? Uint8List.sublistView(chunk, start, end)
          : chunk.sublist(start, end),
    );
  }

  @override
  void close() {}
}
