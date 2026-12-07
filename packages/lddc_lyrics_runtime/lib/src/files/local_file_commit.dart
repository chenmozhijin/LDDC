import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

/// 同目录写临时文件后一次替换目标，避免 copy/截断破坏旧内容。
///
/// 只承诺目标文件系统的 rename 替换语义，不将 flush 宣称为掉电事务。临时目录
/// 用系统唯一创建避免并发重名；所有退出只清理本次暂存区，不读取或备份旧目标。
final class LocalFileCommit {
  LocalFileCommit._();
  static final Map<String, Future<void>> _pendingByTarget = {};

  static Future<String> write(
    String path,
    Future<void> Function(File temporary) writeTemporary, {
    Future<void> Function(File temporary, String target)? commit,
  }) {
    // relative、分隔符及 . / .. 只是路径的不同写法，不能各自获得一把锁。
    // Windows 再折叠大小写；这里只归一化路径拼写，不承诺跨进程或符号链接锁。
    final absolutePath = p.normalize(p.absolute(path));
    final key = Platform.isWindows ? absolutePath.toLowerCase() : absolutePath;
    final previous = _pendingByTarget[key] ?? Future<void>.value();
    // 排队期间调用方可能切换工作目录。锁与真实写入必须使用同一份已固定的路径，
    // 否则相对路径会在获得锁之后指向另一个文件，既误写落点也绕过该文件的锁。
    final result = previous.then(
      (_) => _write(absolutePath, writeTemporary, commit: commit),
    );
    final settled = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    _pendingByTarget[key] = settled;
    // 同目标写入串行；结束后只删除自己仍持有的槽位，不积累每个历史文件的锁。
    unawaited(
      settled.then((_) {
        if (identical(_pendingByTarget[key], settled)) {
          _pendingByTarget.remove(key);
        }
      }),
    );
    return result;
  }

  static Future<String> _write(
    String path,
    Future<void> Function(File temporary) writeTemporary, {
    Future<void> Function(File temporary, String target)? commit,
  }) async {
    final File target = File(path);
    await target.parent.create(recursive: true);
    final Directory staging = await target.parent.createTemp('.lddc-write-');
    final File temporary = File(
      '${staging.path}${Platform.pathSeparator}content',
    );
    try {
      await writeTemporary(temporary);
      // 回调正常返回不等于文件确实存在；空回调或目录/链接不能当作可提交文件。
      if (await FileSystemEntity.type(temporary.path, followLinks: false) !=
          FileSystemEntityType.file) {
        throw FileSystemException('写入器没有生成普通暂存文件', temporary.path);
      }
      if (commit != null) {
        await commit(temporary, target.path);
      } else {
        await temporary.rename(target.path);
      }
    } catch (error, stack) {
      // 写入或提交失败都结束本次暂存文件所有权，不另建恢复副本/异常协议。
      // 编码器可能留下辅助文件或已经删除目录；清理失败不能覆盖原错或触碰旧目标。
      try {
        await staging.delete(recursive: true);
      } on FileSystemException {
        // 文件系统拒绝清理时仍传播原始失败，不虚构后台恢复维护保证。
      }
      Error.throwWithStackTrace(error, stack);
    }
    // 提交已成功，清理本次独占目录及编码辅助文件；清理失败不能谎报保存失败，
    // 否则调用方可能重试已经完成的提交。这里只清理暂存区，不访问已替换的目标。
    try {
      await staging.delete(recursive: true);
    } on FileSystemException {
      // 提交已完成，暂存目录清理失败不能让调用方重复提交。
    }
    return target.path;
  }
}
