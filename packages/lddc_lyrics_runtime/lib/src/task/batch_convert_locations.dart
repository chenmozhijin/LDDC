import 'package:path/path.dart' as p;

/// 批量转换的**读源**：本地文件路径，或 Android SAF 授权树内的文档。
///
/// 安卓端"从 SAF 目录树导入"之后，源不再是文件系统路径而是 `content://` 文档 URI；读取必须由
/// 平台层走 `AndroidSafContentPort`，因此这里把两类源做成显式类型，禁止把 URI 交给 `dart:io`。
sealed class BatchConvertSource {
  const BatchConvertSource();

  /// 进度提示与日志用的可读名（不含编码 URI）。
  String get displayName;

  /// 交给解析器做扩展名路由的路径提示。
  ///
  /// SAF 文档没有文件系统路径，用可读名（含扩展名）即可让同一套解析入口继续工作。
  String get parserPath;
}

/// 本地文件系统上的源（桌面端；安卓端未选树时导入的插件缓存副本）。
final class LocalFileSource extends BatchConvertSource {
  const LocalFileSource(this.path);

  final String path;

  @override
  String get displayName => p.basename(path);

  @override
  String get parserPath => path;

  @override
  bool operator ==(Object other) =>
      other is LocalFileSource && other.path == path;

  @override
  int get hashCode => Object.hash('local', path);
}

/// SAF 授权树内的文档源。
///
/// 扫描时按实际父子关系记录目录层级。文档 ID 只用于定位文档，不提供路径信息。
final class SafDocumentSource extends BatchConvertSource {
  const SafDocumentSource({
    required this.documentUri,
    required this.treeUri,
    required this.treeLabel,
    required this.displayPath,
    required this.relativeDirectorySegments,
  });

  /// 文档 URI（读取内容用）。
  final String documentUri;

  /// 枚举到该文档的授权树 URI，用于核对来源和管理授权。
  final String treeUri;

  /// 扫描器为同目录文档共享的不可变层级，空列表表示授权树根。
  final List<String> relativeDirectorySegments;

  /// 树显示名，可读落点的第一段。
  final String treeLabel;

  /// 扫描阶段算好的可读落点，例如 `内部存储/Album/a.lrc`。
  final String displayPath;

  @override
  String get displayName {
    // displayPath 是"树名/层级/文件名"（posix 分隔符），不能用 `p.basename` 取：
    // `p` 按**运行平台**选分隔符，Windows 上 `p.basename('内部存储/a.lrc')` 会把整串
    // 当成名字返回。这里固定按 `/` 切段并取最后一段非空值，结果与平台无关。
    // 目标文件名与队列行都用这个值，必须只留文件名。
    final List<String> segments = displayPath
        .split('/')
        .map((String segment) => segment.trim())
        .toList(growable: false);
    for (int index = segments.length - 1; index >= 0; index -= 1) {
      if (segments[index].isNotEmpty) {
        return segments[index];
      }
    }
    return '';
  }

  @override
  String get parserPath => displayName;

  @override
  bool operator ==(Object other) =>
      other is SafDocumentSource && other.documentUri == documentUri;

  @override
  int get hashCode => Object.hash('saf', documentUri);
}
