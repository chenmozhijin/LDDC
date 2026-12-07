/// 非 IO 平台不能引用 sqlite3/ffi，因此这里只返回 false。
///
/// 目前 Web/Wasm 不创建原生 SQLite 执行器。
bool isTransientSqliteBusyErrorImpl(Object error) => false;
bool isCacheInfrastructureErrorImpl(Object error) => false;
bool isCorruptCacheDatabaseErrorImpl(Object error) => false;
