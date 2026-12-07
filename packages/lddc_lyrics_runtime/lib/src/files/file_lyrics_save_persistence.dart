import 'dart:io';
import 'dart:typed_data';
import '../task/file_save_target.dart';
import '../task/lyrics_save_persistence.dart';
import 'background_file_io.dart';

/// 搜索和本地匹配共用本地保存端口，不再各自推导目录或模板。
final class FileLyricsSavePersistence extends LyricsSavePersistencePort
    implements LyricsSaveExistencePort {
  const FileLyricsSavePersistence();

  LocalFileTarget _local(FileSaveTarget target) {
    if (target is! LocalFileTarget) {
      throw ArgumentError.value(target, 'target', '本地保存不能处理 SAF 目标');
    }
    return target;
  }

  @override
  Future<LyricsSaveOutcome> saveBytes({
    required FileSaveTarget target,
    required Uint8List bytes,
  }) async {
    final path = await BackgroundFileIo.writeBytes(
      path: _local(target).path,
      bytes: bytes,
    );
    return LyricsSaveOutcome(path: path, displayPath: path);
  }

  @override
  Future<LyricsSaveOutcome> saveText({
    required FileSaveTarget target,
    required String text,
  }) async {
    // 文本仍通过现有后台编码入口，避免在 UI isolate 创建再复制整份 UTF-8 数据。
    final path = await BackgroundFileIo.writeText(
      path: _local(target).path,
      text: text,
    );
    return LyricsSaveOutcome(path: path, displayPath: path);
  }

  @override
  Future<bool> exists({required FileSaveTarget target}) =>
      File(_local(target).path).exists();
}
