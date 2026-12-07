import 'dart:io';

import 'package:drift/isolate.dart' show DriftRemoteException;
import 'package:sqlite3/sqlite3.dart' as sqlite3;

/// IO 平台保留 sqlite3 的强类型判断。
///
/// SQLite 的 `SQLITE_BUSY` 和 `SQLITE_LOCKED` 结果码分别是 5 和 6，这类错误通常
/// 来自短时间文件锁竞争；调用方会做有限次数退避重试或跳过缓存写入，不影响业务结果。
bool isTransientSqliteBusyErrorImpl(Object error) {
  error = _cacheFailureCause(error);
  return error is sqlite3.SqliteException &&
      (error.resultCode == 5 || error.resultCode == 6);
}

// 仅降级存储环境类结果码。SQL 语法、绑定参数和约束失败由调用方处理。
bool isCacheInfrastructureErrorImpl(Object error) {
  error = _cacheFailureCause(error);
  return error is FileSystemException ||
      (error is sqlite3.SqliteException &&
          const {
            3,
            5,
            6,
            7,
            8,
            10,
            11,
            13,
            14,
            15,
            23,
            26,
          }.contains(error.resultCode));
}

bool isCorruptCacheDatabaseErrorImpl(Object error) {
  error = _cacheFailureCause(error);
  return error is sqlite3.SqliteException &&
      (error.resultCode == 11 || error.resultCode == 26);
}

Object _cacheFailureCause(Object error) {
  while (error is DriftRemoteException) {
    error = error.remoteCause;
  }
  return error;
}
