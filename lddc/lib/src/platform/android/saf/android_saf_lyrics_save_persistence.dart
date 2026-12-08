import 'dart:typed_data';

import 'package:lddc_lyrics_runtime/lddc_lyrics_runtime.dart';

/// SAF 持久化仅执行规划完成的树、层级和文件名，预检与保存不再重复命名。
final class AndroidSafLyricsSavePersistence extends LyricsSavePersistencePort
    implements LyricsSaveExistencePort {
  const AndroidSafLyricsSavePersistence({required AndroidSafTreePort treePort})
    : _treePort = treePort;
  final AndroidSafTreePort _treePort;

  SafDocumentTarget _saf(FileSaveTarget target) {
    if (target is! SafDocumentTarget ||
        safDocumentIdOf(target.target.treeUri) == null ||
        !target.target.directorySegments.every(isSafDirectorySegment)) {
      throw ArgumentError.value(target, 'target', 'SAF 保存需要有效授权树目标');
    }
    return target;
  }

  @override
  Future<LyricsSaveOutcome> saveBytes({
    required FileSaveTarget target,
    required Uint8List bytes,
  }) async {
    final destination = _saf(target);
    final result = await _treePort.writeDocument(
      treeUri: destination.target.treeUri,
      directorySegments: destination.target.directorySegments,
      displayName: destination.fileName,
      mimeType: lyricsMimeTypeForName(destination.fileName),
      bytes: bytes,
    );
    return LyricsSaveOutcome(
      path: result.uri,
      // provider 可能调整实际文件名，结果必须反映真实输出，不能沿用建议名称。
      displayPath: destination.target.displayPathFor(result.displayName),
    );
  }

  @override
  Future<bool> exists({required FileSaveTarget target}) =>
      _saf(target).existsIn(_treePort);
}
