import 'dart:io';

import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;

import '../audio_tag/audio_file_extensions.dart';
import '../cache/cache_executor.dart';
import 'android_saf_ports.dart';

enum SafIndexedKind { directory, cue, audio }

/// 单行目录元数据；这里只存URI/名字/位置，绝不存歌曲或歌词内容。
final class SafIndexedFile {
  const SafIndexedFile({
    required this.id,
    required this.uri,
    required this.relativePath,
    required this.displayName,
    required this.excluded,
  });
  final int id;
  final String uri;
  final String relativePath;
  final String displayName;
  final bool excluded;
}

/// 作业索引故障必须终止扫描，不能当作空目录继续而静默漏歌。
final class SafScanIndexException implements Exception {
  const SafScanIndexException(this.cause, this.limitBytes);
  final Object cause;
  final int limitBytes;
  @override
  String toString() => '目录临时索引读写失败（空间上限$limitBytes字节）：$cause';
}

/// 复用现有Drift后台执行器；一份作业索引取代整树Set/目录队列和每CUE全树重扫。
final class SafScanIndex {
  SafScanIndex._(this._directory, this._db, this.maxDatabaseBytes);
  static const int batchSize = 128;
  // 测试直接检查生产查询的执行计划，不复制一份SQL而漏掉查询形态变化。
  static const String fileReadSql = '''
SELECT * FROM nodes
WHERE kind=? AND id>? AND id<=?
ORDER BY id LIMIT 128
''';
  // 临时元数据磁盘预算，与SQLite页缓存分开；压力回归核对实际文件大小。
  static const int defaultMaxDatabaseBytes = 256 * 1024 * 1024;
  final Directory _directory;
  final _ScanDatabase _db;
  final int maxDatabaseBytes;
  bool _closed = false;

  String get databasePath => p.join(_directory.path, 'scan.sqlite3');

  static Future<SafScanIndex> create({
    String? temporaryParent,
    int maxDatabaseBytes = defaultMaxDatabaseBytes,
  }) async {
    if (maxDatabaseBytes < 64 * 1024) {
      throw RangeError.value(maxDatabaseBytes, 'maxDatabaseBytes');
    }
    final directory = await Directory(
      temporaryParent ?? Directory.systemTemp.path,
    ).createTemp('lddc-saf-index-');
    _ScanDatabase? db;
    try {
      db = _ScanDatabase(
        await createCacheExecutor(
          databasePath: p.join(directory.path, 'scan.sqlite3'),
        ),
      );
      await db.customStatement('PRAGMA page_size = 4096');
      // 索引是随时可重建的临时元数据，不需要WAL/恢复日志；禁用mmap并限制页缓存。
      await db.customStatement('PRAGMA journal_mode = OFF');
      await db.customStatement('PRAGMA mmap_size = 0');
      await db.customStatement('PRAGMA cache_size = -2048');
      await db.customStatement('PRAGMA temp_store = FILE');
      final pages = maxDatabaseBytes ~/ 4096;
      await db.customStatement('PRAGMA max_page_count = $pages');
      await db.customStatement('''
CREATE TABLE nodes (
  id INTEGER PRIMARY KEY, uri TEXT NOT NULL UNIQUE,
  relative_path TEXT NOT NULL, path_key TEXT NOT NULL,
  name TEXT NOT NULL, name_key TEXT NOT NULL, stem_key TEXT NOT NULL,
  kind INTEGER NOT NULL, scanned INTEGER NOT NULL DEFAULT 0,
  excluded INTEGER NOT NULL DEFAULT 0
)
''');
      // 待扫描目录用部分索引，文件读取用(kind,id)连续范围；不能把scanned夹在中间，
      // 否则每个文件块都可能重新排序整批结果，退化成重复全表工作。
      await db.customStatement(
        'CREATE INDEX nodes_pending ON nodes(id) WHERE kind=0 AND scanned=0',
      );
      await db.customStatement('CREATE INDEX nodes_files ON nodes(kind, id)');
      await db.customStatement(
        'CREATE INDEX nodes_path ON nodes(kind, path_key, uri)',
      );
      await db.customStatement(
        'CREATE INDEX nodes_name ON nodes(kind, name_key, uri)',
      );
      await db.customStatement(
        'CREATE INDEX nodes_stem ON nodes(kind, stem_key, uri)',
      );
      return SafScanIndex._(directory, db, maxDatabaseBytes);
    } catch (_) {
      await db?.close();
      await directory.delete(recursive: true);
      rethrow;
    }
  }

  Future<void> addRoot(String uri) => _db.customStatement(
    "INSERT INTO nodes(uri,relative_path,path_key,name,name_key,stem_key,kind) VALUES(?, '', '', '', '', '', 0)",
    [uri],
  );

  Future<SafIndexedFile?> nextDirectory() async => _fileOrNull(
    await _db
        .customSelect(
          'SELECT * FROM nodes WHERE kind=0 AND scanned=0 ORDER BY id LIMIT 1',
        )
        .getSingleOrNull(),
  );

  Future<void> markDirectoryScanned(int id) =>
      _db.customStatement('UPDATE nodes SET scanned=1 WHERE id=?', [id]);

  Future<void> addChildren(
    String parentPath,
    List<AndroidSafTreeEntry> entries,
  ) async {
    try {
      // 每批固定上限，SQLite事务/后台消息不随整树条目数增长。
      for (int start = 0; start < entries.length; start += batchSize) {
        final end = (start + batchSize).clamp(0, entries.length);
        await _db.batch((batch) {
          for (int i = start; i < end; i += 1) {
            final entry = entries[i];
            final extension = p.posix
                .extension(entry.displayName)
                .toLowerCase();
            final kind = entry.isDirectory
                ? SafIndexedKind.directory
                : !entry.isFile
                ? null
                : extension == '.cue'
                ? SafIndexedKind.cue
                : audioFileExtensionSet.contains(
                    extension.replaceFirst('.', ''),
                  )
                ? SafIndexedKind.audio
                : null;
            if (kind == null) continue;
            // 保存使用原名。CUE 查找仍使用归一化键，兼容清单里的路径分隔符。
            final path = parentPath.isEmpty
                ? entry.displayName
                : '$parentPath/${entry.displayName}';
            batch.customStatement(
              '''
INSERT OR IGNORE INTO nodes(uri,relative_path,path_key,name,name_key,stem_key,kind)
VALUES(?,?,?,?,?,?,?)
''',
              [
                entry.uri,
                path,
                normalizeAndroidSafRelativePath(path).toLowerCase(),
                entry.displayName,
                entry.displayName.toLowerCase(),
                p.posix
                    .basenameWithoutExtension(entry.displayName)
                    .toLowerCase(),
                kind.index,
              ],
            );
          }
        });
      }
    } on Exception catch (error, stack) {
      Error.throwWithStackTrace(
        SafScanIndexException(error, maxDatabaseBytes),
        stack,
      );
    }
  }

  Future<int> count(SafIndexedKind kind) async =>
      (await _db
              .customSelect(
                'SELECT COUNT(*) AS total FROM nodes WHERE kind=?',
                variables: [Variable<int>(kind.index)],
              )
              .getSingle())
          .read<int>('total');

  Stream<List<SafIndexedFile>> files(
    SafIndexedKind kind, {
    int afterId = 0,
    int? throughId,
  }) async* {
    var position = afterId;
    while (true) {
      final rows = await _db
          .customSelect(
            fileReadSql,
            variables: [
              Variable<int>(kind.index),
              Variable<int>(position),
              Variable<int>(throughId ?? 0x1fffffffffffff),
            ],
          )
          .get();
      if (rows.isEmpty) return;
      final files = rows
          .map((row) => _fileOrNull(row)!)
          .toList(growable: false);
      position = files.last.id;
      yield files;
    }
  }

  Future<SafIndexedFile?> resolveAudio(
    String cueRelativePath,
    String reference,
  ) async {
    final normalized = normalizeAndroidSafRelativePath(reference);
    if (normalized.isEmpty) return null;
    final directory = p.posix.dirname(cueRelativePath);
    final candidate = normalizeAndroidSafRelativePath(
      directory == '.' ? normalized : '$directory/$normalized',
    );
    if (candidate != '..' && !candidate.startsWith('../')) {
      final exact = await _lookup('path_key', candidate.toLowerCase());
      if (exact != null) return exact;
    }
    return await _lookup(
          'name_key',
          p.posix.basename(normalized).toLowerCase(),
        ) ??
        await _lookup(
          'stem_key',
          p.posix.basenameWithoutExtension(normalized).toLowerCase(),
        );
  }

  Future<SafIndexedFile?> _lookup(String column, String key) async {
    try {
      return _fileOrNull(
        await _db
            .customSelect(
              'SELECT * FROM nodes WHERE kind=2 AND $column=? ORDER BY uri LIMIT 1',
              variables: [Variable<String>(key)],
            )
            .getSingleOrNull(),
      );
    } on Exception catch (error, stack) {
      // 存储读取故障也必须结束作业，不能在逐CUE错误隔离中被当成歌词格式问题。
      Error.throwWithStackTrace(
        SafScanIndexException(error, maxDatabaseBytes),
        stack,
      );
    }
  }

  Future<void> excludeAudio(Iterable<String> uris) async {
    final pending = <String>[];
    Future<void> flush() async {
      try {
        await _db.batch((batch) {
          for (final uri in pending) {
            batch.customStatement(
              'UPDATE nodes SET excluded=1 WHERE uri=? AND kind=2',
              [uri],
            );
          }
        });
      } on Exception catch (error, stack) {
        Error.throwWithStackTrace(
          SafScanIndexException(error, maxDatabaseBytes),
          stack,
        );
      }
      pending.clear();
    }

    for (final uri in uris) {
      pending.add(uri);
      if (pending.length == batchSize) await flush();
    }
    if (pending.isNotEmpty) await flush();
  }

  Future<int> physicalBytes() => File(databasePath).length();

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    try {
      await _db.close();
    } finally {
      await _directory.delete(recursive: true);
    }
  }

  static SafIndexedFile? _fileOrNull(QueryRow? row) => row == null
      ? null
      : SafIndexedFile(
          id: row.read<int>('id'),
          uri: row.read<String>('uri'),
          relativePath: row.read<String>('relative_path'),
          displayName: row.read<String>('name'),
          excluded: row.read<int>('excluded') != 0,
        );
}

/// 只借用Drift执行器、事务和关闭生命周期，不引入生成代码或另一套SQLite库。
final class _ScanDatabase extends GeneratedDatabase {
  _ScanDatabase(super.executor);
  @override
  int get schemaVersion => 1;
  @override
  Iterable<TableInfo<Table, dynamic>> get allTables => const [];
}
