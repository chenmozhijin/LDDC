import 'package:drift/drift.dart';

Future<QueryExecutor> createCacheExecutorImpl({String? databasePath}) {
  throw UnsupportedError('当前平台未实现默认缓存数据库执行器');
}

Future<QueryExecutor> replaceCorruptCacheExecutorImpl({
  required String databasePath,
}) => throw UnsupportedError('当前平台未实现缓存数据库恢复');
