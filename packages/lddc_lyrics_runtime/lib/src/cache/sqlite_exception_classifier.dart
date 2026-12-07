import 'sqlite_exception_classifier_stub.dart'
    if (dart.library.io) 'sqlite_exception_classifier_io.dart';

/// 判断错误是否为 SQLite 的 busy/locked 瞬时写入失败。
///
/// 这里刻意不直接导入 `package:sqlite3`：Flutter Web/Wasm 的 dry-run 会静态扫描
/// 生产库，只要公共缓存层碰到 sqlite3/ffi，就可能把 IO-only 依赖带进 Web 检查。
/// 条件导入让真实类型判断只存在于 dart:io 平台，非 IO 平台由 stub 返回 false，
/// IO 实现先取出 Drift 跨隔离区包装的原异常。
bool isTransientSqliteBusyError(Object error) {
  return isTransientSqliteBusyErrorImpl(error);
}

/// 仅分类存储基础设施故障，参数/序列化编程错误不能被无缓存降级隐藏。
bool isCacheInfrastructureError(Object error) =>
    isCacheInfrastructureErrorImpl(error);

bool isCorruptCacheDatabaseError(Object error) =>
    isCorruptCacheDatabaseErrorImpl(error);
