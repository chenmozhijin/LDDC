import 'dart:io';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';
import 'local_file_commit.dart';

/// 本地文件后台写入入口。
///
/// 桌面端大文本的编码放到独立 isolate；磁盘IO异步执行，提交所有权保持在调用链。
final class BackgroundFileIo {
  BackgroundFileIo._();

  static const int _backgroundWriteThresholdBytes = 64 * 1024;

  static bool get _shouldUseBackgroundIsolate =>
      Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  static Future<String> writeBytes({
    required String path,
    required Uint8List bytes,
  }) async {
    // 磁盘API本身异步；统一在调用isolate持有提交所有权，避免大/小写入跨isolate绕过锁。
    final Uint8List snapshot = Uint8List.fromList(bytes);
    return LocalFileCommit.write(path, (file) async {
      await file.writeAsBytes(snapshot, flush: true);
    });
  }

  static Future<String> writeText({
    required String path,
    required String text,
  }) async {
    if (!_shouldUseBackgroundIsolate ||
        text.length < _backgroundWriteThresholdBytes) {
      return LocalFileCommit.write(path, (file) async {
        await file.writeAsString(text, flush: true);
      });
    }
    // 仅CPU密集编码放到后台；提交仍由主调用链串行，Transferable避免大结果消息复制。
    return LocalFileCommit.write(path, (file) async {
      final encoded = await Isolate.run(
        () => TransferableTypedData.fromList([utf8.encode(text)]),
      );
      final bytes = encoded.materialize().asUint8List();
      await file.writeAsBytes(bytes, flush: true);
    });
  }
}
