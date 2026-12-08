import 'package:lddc_lyrics_runtime/src/cache/cache_executor_stub.dart';
import 'package:lddc_lyrics_runtime/src/cache/sqlite_exception_classifier_stub.dart';
import 'package:test/test.dart';

void main() {
  test('未实现原生缓存的平台明确拒绝创建和恢复操作', () {
    expect(createCacheExecutorImpl, throwsUnsupportedError);
    expect(
      () => replaceCorruptCacheExecutorImpl(databasePath: 'cache.db'),
      throwsUnsupportedError,
    );
  });

  test('非 SQLite 平台不把普通异常归类为 SQLite 故障', () {
    final error = StateError('缓存操作失败');
    expect(isTransientSqliteBusyErrorImpl(error), isFalse);
    expect(isCacheInfrastructureErrorImpl(error), isFalse);
    expect(isCorruptCacheDatabaseErrorImpl(error), isFalse);
  });
}
