import 'dart:typed_data';

import 'package:path/path.dart' as p;

/// 只有 provider 明确报告目录不存在时，保存预检才可按空目录处理。
/// 权限、损坏响应及其他 IO 错误必须保留为失败，不能隐式允许覆盖。
final class AndroidSafDirectoryNotFoundException implements Exception {
  const AndroidSafDirectoryNotFoundException(this.uri);
  final String uri;
  @override
  String toString() => 'SAF 目录不存在：$uri';
}

/// Android SAF 目录授权令牌。
///
/// SAF 是 Android 的 Storage Access Framework。用户选择目录后，系统会给应用
/// 一个可持久化的 URI，而不是传统文件路径；后续扫描、创建文件都要围绕这个 URI
/// 调用平台能力。
class AndroidSafTreeToken {
  const AndroidSafTreeToken({required this.uri, this.displayName});

  final String uri;
  final String? displayName;
}

/// Android SAF 持久化目录授权信息。
class AndroidSafPersistedTree {
  const AndroidSafPersistedTree({
    required this.uri,
    this.displayName,
    required this.persistedTimeMs,
    required this.readable,
    required this.writable,
  });

  final String uri;
  final String? displayName;
  final int persistedTimeMs;
  final bool readable;
  final bool writable;
}

/// Android SAF 目录子项。
class AndroidSafTreeEntry {
  const AndroidSafTreeEntry({
    required this.uri,
    required this.displayName,
    required this.mimeType,
    required this.isDirectory,
    required this.isFile,
    this.sizeBytes,
    this.lastModifiedMs,
  });

  final String uri;
  final String displayName;
  final String? mimeType;
  final bool isDirectory;
  final bool isFile;
  final int? sizeBytes;
  final int? lastModifiedMs;
}

/// Android SAF 文档写入结果。
class AndroidSafWriteDocumentResult {
  const AndroidSafWriteDocumentResult({
    required this.uri,
    required this.displayName,
  });

  final String uri;
  final String displayName;
}

/// Android SAF 目录能力端口。
///
/// core 层只关心“选择目录、列目录、创建文件”的语义，不直接知道 MethodChannel。
/// 真正调用 Android API 的实现放在 platform 层，测试可以用内存 fake 替换。
abstract interface class AndroidSafTreePort {
  Future<AndroidSafTreeToken> pickTree({String? initialUri});

  Future<void> persistTreePermission(String uri);

  /// 调用方先取消并等待使用该授权的作业清理完成，再释放系统持久授权。
  Future<void> releaseTreePermission(String uri);

  Future<List<AndroidSafPersistedTree>> listPersistedTrees();

  /// 在同一个 provider cursor 上顺序读取有界分块，不向调用方暴露分页偏移。
  /// 正常结束、异常或 await-for 提前退出都关闭本次会话；每块最多512条。
  Stream<List<AndroidSafTreeEntry>> listChildren({
    required String uri,
    int chunkSize = 128,
  });

  /// 写入文档。
  ///
  /// [directorySegments] 是相对 [treeUri] 的目录层级，空列表表示写树根。实现必须
  /// 逐级定位/创建目录后再写入，且不得越出该授权树：song / mirror / specify
  /// 三种保存模式共用这一个写入口，不允许再出现隐式写树根的行为。
  Future<AndroidSafWriteDocumentResult> writeDocument({
    required String treeUri,
    required List<String> directorySegments,
    required String displayName,
    required String mimeType,
    required Uint8List bytes,
  });
}

/// Android SAF 打开的读写文件描述符。
///
/// Android 的 `content://` URI 不能直接交给大多数 native 库读取，所以平台层会先
/// 打开 fd，再由 infra 层把 fd 交给 taglib。fd 必须在使用后关闭，避免系统句柄泄漏。
class AndroidSafOpenedFileDescriptor {
  const AndroidSafOpenedFileDescriptor({
    required this.fileDescriptor,
    this.nameHint,
  });

  final int fileDescriptor;
  final String? nameHint;
}

/// Android SAF 文件描述符能力端口。
abstract interface class AndroidSafFdPort {
  Future<AndroidSafOpenedFileDescriptor> openReadOnlyFd(String uri);

  Future<AndroidSafOpenedFileDescriptor> openReadWriteFd(String uri);

  Future<void> closeFd(int fileDescriptor);
}

/// Android SAF 文档内容读写能力端口。
///
/// 该端口只负责已经拿到 URI 的文档内容流；目录授权、枚举和创建目标文件仍由
/// `AndroidSafTreePort` 承担，避免一个平台适配器同时承担树语义和整文件 IO。
abstract interface class AndroidSafContentPort {
  Future<Uint8List> readBytes(String uri, {int? maxBytes});
}

/// Android SAF 音频元数据。
///
/// 这是 core 层需要的最小字段集合。taglib 的会话、属性表、fd 打开关闭等细节
/// 全部留在 infra/platform 实现里，避免领域用例依赖第三方库对象。
class AndroidSafAudioMetadata {
  const AndroidSafAudioMetadata({
    required this.nameHint,
    required this.title,
    required this.artist,
    required this.album,
    required this.durationMs,
    required this.trackNumber,
    required this.cuesheet,
  });

  final String nameHint;
  final String? title;
  final String? artist;
  final String? album;
  final int? durationMs;
  final int? trackNumber;
  final String? cuesheet;
}

/// Android SAF 音频元数据读取端口。
///
/// 实现者负责处理 fd/session 的生命周期；调用方只拿到纯数据对象，不需要也不能关闭
/// native 资源。
abstract interface class AndroidSafAudioMetadataPort {
  Future<AndroidSafAudioMetadata> readMetadata({
    required String uri,
    required String? nameHint,
  });
}

/// 把"树内相对路径"归一成 `a/b/c` 形式。
///
/// SAF 直接子项名一般不含分隔符，但 provider 可能返回带反斜杠或 `./` 前缀的名字；
/// 展示文本与相对路径拼接都必须先归一，避免同一位置在界面上出现两种写法。
String normalizeAndroidSafRelativePath(String value) {
  String normalized = value.replaceAll('\\', '/').trim();
  if (normalized.isEmpty) {
    return '';
  }
  while (normalized.startsWith('./')) {
    normalized = normalized.substring(2);
  }
  if (normalized.startsWith('/')) {
    normalized = normalized.substring(1);
  }
  return p.posix.normalize(normalized);
}

/// 拼接"父目录相对路径 + 子项名"，得到新的树内相对路径。
///
/// 本地匹配与批量转换都要按目录层级累加相对路径，规则必须只有这一份实现。
String joinAndroidSafRelativePath(String parent, String child) {
  final String normalizedChild = child.replaceAll('\\', '/').trim();
  if (parent.isEmpty) {
    return p.posix.normalize(normalizedChild);
  }
  return p.posix.normalize('$parent/$normalizedChild');
}

/// 用"授权树显示名 + 树内相对路径"拼出可读位置。
///
/// 安卓端文档位置是 `content://…%2F…` 编码 URI，展示层不允许再解析 URI，
/// 因此可读文本必须在信息最全的扫描阶段就算好并随结果返回。
///
/// 只有"树显示名"与"树内相对路径"之间用 ` / ` 连接，路径内部保持 `a/b` 形态：
/// 这样按 `/` 切最后一段就能直接取出文件名，展示层不必再解析路径。
String buildAndroidSafDisplayPath({
  required String treeLabel,
  required String relativePath,
}) {
  final String label = treeLabel.trim();
  final String relative = normalizeAndroidSafRelativePath(relativePath);
  if (label.isEmpty) {
    return relative;
  }
  return relative.isEmpty ? label : '$label/$relative';
}
