import 'dart:async';

/// 同一授权正在释放时拒绝新作业，避免取消与重新打开目录交错。
final class AndroidSafTreeReleasingException implements Exception {
  const AndroidSafTreeReleasingException(this.uri);
  final String uri;
  @override
  String toString() => '目录授权正在释放，请重新选择目录：$uri';
}

/// 只登记当前使用目录授权的作业，不持久化第二份授权列表。
/// 取消只是请求；作业必须在自己的 finally 释放 cursor/fd/索引后调用 finish，
/// 撤权才能继续，因此不会在 provider 尚未返回时误报资源已经释放。
final class AndroidSafTreeOperations {
  final Set<AndroidSafTreeOperation> _active = {};
  final Map<String, Future<void>> _releasing = {};
  final StreamController<String> _revoked = StreamController.broadcast(
    sync: true,
  );
  bool _closing = false;
  Future<void>? _closeFuture;

  Stream<String> get revoked => _revoked.stream;
  int get activeCount => _active.length;

  /// 系统也可能保留单文档授权；树按 authority 与解码后的 tree ID 区分，
  /// 单文档按完整 URI 区分。保留 ID 大小写，不能把 URI 字符串前缀当成父目录。
  static String treeKey(String value) {
    final uri = Uri.parse(value);
    final segments = uri.pathSegments;
    final tree = segments.indexOf('tree');
    if (tree >= 0 && tree + 1 < segments.length) {
      return '${uri.scheme}://${uri.authority}/tree/${Uri.encodeComponent(segments[tree + 1])}';
    }
    return uri.toString();
  }

  AndroidSafTreeOperation register({
    required Iterable<String> treeUris,
    required void Function() cancel,
  }) {
    if (_closing) throw StateError('SAF 作业登记已经关闭');
    final roots = treeUris.where((uri) => uri.isNotEmpty).map(treeKey).toSet();
    for (final root in roots) {
      if (_releasing.containsKey(root)) {
        throw AndroidSafTreeReleasingException(root);
      }
    }
    final operation = AndroidSafTreeOperation._(this, roots, cancel);
    _active.add(operation);
    return operation;
  }

  Future<void> revoke({
    required String treeUri,
    required Future<void> Function() release,
  }) {
    if (_closing) return Future.error(StateError('SAF 作业登记已经关闭'));
    final key = treeKey(treeUri);
    final existing = _releasing[key];
    if (existing != null) return existing;
    final completer = Completer<void>();
    // 必须先关闭入口，再调用 cancel：取消回调可能同步尝试发起另一个作业。
    _releasing[key] = completer.future;
    unawaited(() async {
      try {
        final users = _active.where((op) => op._roots.contains(key)).toList();
        for (final user in users) {
          user._cancel();
        }
        await Future.wait(users.map((op) => op._done.future));
        await release();
        _revoked.add(treeUri);
        completer.complete();
      } catch (error, stack) {
        completer.completeError(error, stack);
      } finally {
        _releasing.remove(key);
      }
    }());
    return completer.future;
  }

  /// 应用退出仍等待作业自己的清理，不提前完成 done 或丢弃在途资源所有权。
  Future<void> close() => _closeFuture ??= _close();

  Future<void> _close() async {
    _closing = true;
    final users = _active.toList();
    for (final user in users) {
      user._cancel();
    }
    await Future.wait(users.map((op) => op._done.future));
    // 撤权失败由原调用方处理；关闭只等待这些调用退出，然后关闭通知流。
    await Future.wait(
      _releasing.values.map((f) => f.catchError((Object _) {})),
    );
    await _revoked.close();
  }
}

final class AndroidSafTreeOperation {
  AndroidSafTreeOperation._(this._owner, this._roots, this._cancel);
  final AndroidSafTreeOperations _owner;
  final Set<String> _roots;
  final void Function() _cancel;
  final Completer<void> _done = Completer<void>();

  void finish() {
    if (_done.isCompleted) return;
    _owner._active.remove(this);
    _done.complete();
  }
}
