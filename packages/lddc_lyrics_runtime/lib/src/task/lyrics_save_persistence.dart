import 'dart:convert';
import 'dart:typed_data';

import 'file_save_target.dart';

/// 歌词写入结果。
///
/// [path] 是真实写入位置（安卓端为 SAF `content://` URI），供读写、去重与打开文件使用；
/// [displayPath] 是可直接展示给用户的文本，安卓端由授权树显示名与已知相对层级拼出，
/// 不含任何编码 URI；桌面端两者相同。
class LyricsSaveOutcome {
  const LyricsSaveOutcome({required this.path, required this.displayPath});

  final String path;
  final String displayPath;
}

/// 歌词写入端口。
///
/// 由规划器决定“写到哪里”，端口只执行结果，不能再次格式化模板。
abstract class LyricsSavePersistencePort {
  const LyricsSavePersistencePort();

  Future<LyricsSaveOutcome> saveBytes({
    required FileSaveTarget target,
    required Uint8List bytes,
  });

  Future<LyricsSaveOutcome> saveText({
    required FileSaveTarget target,
    required String text,
  }) async {
    return saveBytes(
      target: target,
      bytes: Uint8List.fromList(utf8.encode(text)),
    );
  }
}

/// 可选的“目标是否已存在”查询端口。
///
/// 仅在上层需要复用统一保存策略做“跳过已存在歌词”判定时使用。
abstract interface class LyricsSaveExistencePort {
  Future<bool> exists({required FileSaveTarget target});
}
