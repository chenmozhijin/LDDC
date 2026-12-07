import 'package:path/path.dart' as p;
import 'android_saf_ports.dart';
import 'android_saf_save_paths.dart';

/// 歌词保存共用的不可变写目标；查询和写入直接消费规划结果。
sealed class FileSaveTarget {
  const FileSaveTarget();
  String get fileName;
  String get displayPath;
}

/// 规划时固定绝对路径，异步排队时工作目录变化不能改变真实落点。
final class LocalFileTarget extends FileSaveTarget {
  LocalFileTarget(String path) : path = _normalize(path);
  final String path;
  @override
  String get fileName => p.basename(path);
  @override
  String get displayPath => path;

  static String _normalize(String path) {
    if (path.contains('://')) {
      throw ArgumentError.value(path, 'path', '本地保存目标不能使用 URI');
    }
    return p.normalize(p.absolute(path));
  }
}

/// SAF 目标保留授权树、目录快照及最终文件名，不能交给 dart:io。
final class SafDocumentTarget extends FileSaveTarget {
  const SafDocumentTarget({required this.target, required this.fileName});
  final AndroidSafSaveTarget target;
  @override
  final String fileName;
  @override
  String get displayPath => target.displayPathFor(fileName);

  /// 逐级查找 provider 实际返回的目录 URI。每次只消费一个目录会话，
  /// 完成后才进入下一级，避免由显示名拼出不存在的文档 ID。
  Future<bool> existsIn(AndroidSafTreePort treePort) async {
    if (safDocumentIdOf(target.treeUri) == null ||
        !target.directorySegments.every(isSafDirectorySegment)) {
      throw ArgumentError.value(this, 'target', 'SAF 保存需要有效授权树目标');
    }
    var directoryUri = target.treeUri;
    try {
      for (final segment in target.directorySegments) {
        String? nextUri;
        await for (final entries in treePort.listChildren(uri: directoryUri)) {
          for (final entry in entries) {
            if (entry.displayName != segment) continue;
            if (!entry.isDirectory || nextUri != null) {
              throw StateError('SAF 无法唯一定位目标目录：$segment');
            }
            nextUri = entry.uri;
          }
        }
        if (nextUri == null) return false;
        directoryUri = nextUri;
      }
      await for (final entries in treePort.listChildren(uri: directoryUri)) {
        // 同名目录也要报冲突，原生写入不能把它当成文件覆盖。
        if (entries.any((entry) => entry.displayName == fileName)) return true;
      }
    } on AndroidSafDirectoryNotFoundException {
      return false;
    }
    return false;
  }
}
