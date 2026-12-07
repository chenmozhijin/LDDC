import 'lyrics_save_modes.dart';

/// Android SAF 歌词保存目标：写到哪棵树 + 树内哪一级目录。
///
/// 三种保存模式的差异全部收敛为这两个字段，因此用纯函数表达，便于单测穷举组合。
class AndroidSafSaveTarget {
  AndroidSafSaveTarget({
    required this.treeUri,
    required List<String> directorySegments,
    required this.treeLabel,
  }) : directorySegments = List<String>.unmodifiable(directorySegments);

  /// 目标授权树 URI。
  final String treeUri;

  /// 相对授权树的目录层级，空列表表示树根。
  final List<String> directorySegments;

  /// 目标树显示名，仅用于预览文案。
  final String treeLabel;

  /// 目标目录的展示标签，例如 `根目录/Album/Disc 1`。
  String get directoryLabel => <String>[
    if (treeLabel.trim().isNotEmpty) treeLabel.trim(),
    ...directorySegments,
  ].join('/');

  /// 目标文件的展示落点：`展示标签/文件名`（标签为空时只剩文件名）。
  ///
  /// 落点文案只有这一份实现：展示层既不解析 URI 也不拼层级，避免同一位置出现两种写法。
  String displayPathFor(String fileName) {
    final String label = directoryLabel;
    return label.isEmpty ? fileName : '$label/$fileName';
  }
}

/// 保存目标推导失败原因。
///
/// 预览与保存都必须据此给出可解释的结果，不能静默回退到树根。
enum AndroidSafSaveTargetFailure {
  /// 歌曲 URI 不是可解析的 SAF 文档（例如本地文件路径）。
  unknownSongPath,

  /// 歌曲不在所选授权树内，无法推导相对目录。
  songOutsideTree,

  /// mirror / specify 尚未选择保存根树。
  missingSaveTree,
}

/// 推导结果：`target` 与 `failure` 互斥。
typedef AndroidSafSaveTargetResult = ({
  AndroidSafSaveTarget? target,
  AndroidSafSaveTargetFailure? failure,
});

/// 从 SAF 树形 URI 中取出文档 id。
///
/// `content://<authority>/tree/<treeDocId>/document/<docId>` 取第 4 段，
/// 与平台 `DocumentsContract.getDocumentId()` 的 `paths.get(3)` 分支一致；
/// 裸树 URI 取第 2 段（树根文档 id）。`Uri.pathSegments` 已解码，
/// 所以含 `/` 的文档 id（如 `primary:Music/Album/a.mp3`）仍是完整一段。
String? safDocumentIdOf(String? uri) {
  final parsed = _safUriOf(uri);
  return parsed == null ? null : _documentId(parsed);
}

/// 验证枚举返回的文档使用同一授权树。层级由枚举获取，无需比较 provider 的文档 ID 前缀。
bool isSafDocumentInTreeScope({
  required String documentUri,
  required String treeUri,
}) {
  final Uri? document = _safUriOf(documentUri);
  final Uri? tree = _safUriOf(treeUri);
  return document != null &&
      tree != null &&
      document.pathSegments.length == 4 &&
      document.authority == tree.authority &&
      document.pathSegments[1] == tree.pathSegments[1] &&
      _documentId(document) != _documentId(tree);
}

bool isSafDirectorySegment(String segment) => _safeSegment(segment);

/// 由授权树 URI + 树内文档 id 构造文档 URI。
///
/// 用于把"树内相对目录"换算成可枚举的目录 URI（存在性查询用），避免为此新增一次
/// 原生往返。编码方式与平台 `buildDocumentUriUsingTree` 一致（每段独立转义）。
String? safDocumentUri({required String treeUri, required String documentId}) {
  final Uri? tree = _safUriOf(treeUri);
  if (tree == null || documentId.trim().isEmpty) {
    return null;
  }
  // 选择的目录可能是树内 document；授权身份始终来自 tree 段，不能把子目录
  // document id 偷换成一棵未授权的新树。此处对齐 buildDocumentUriUsingTree。
  final String treeDocumentId = tree.pathSegments[1];
  return Uri(
    scheme: tree.scheme,
    host: tree.host,
    userInfo: tree.userInfo,
    port: tree.hasPort ? tree.port : null,
    pathSegments: <String>['tree', treeDocumentId, 'document', documentId],
  ).toString();
}

/// 把"树内相对目录层级"换算成目录 URI；空层级返回树根 URI。
String? safDirectoryUri({
  required String treeUri,
  required List<String> directorySegments,
}) {
  final Uri? tree = _safUriOf(treeUri);
  if (tree == null ||
      directorySegments.any((segment) => !_safeSegment(segment))) {
    return null;
  }
  final String treeDocumentId = _documentId(tree);
  if (directorySegments.isEmpty) {
    return treeUri;
  }
  return safDocumentUri(
    treeUri: treeUri,
    documentId: <String>[treeDocumentId, ...directorySegments].join('/'),
  );
}

/// 推导歌词写入目标。
///
/// - `song`：写到歌曲所在目录（歌曲树 + 歌曲相对树根的目录层级）
/// - `mirror`：写到保存根树 + 歌曲相对歌曲树的目录层级（保存根就是歌曲树时与 song 等价）
/// - `specify`：写到保存根树的根目录（扁平）
AndroidSafSaveTargetResult resolveAndroidSafSaveTarget({
  required LocalMatchSaveMode saveMode,
  required String? songPath,
  required String songTreeUri,
  required String? songRelativePath,
  required String? saveTreeUri,
  String? songTreeLabel,
  String? saveTreeLabel,
}) {
  final List<String>? segments = songRelativePath?.split('/');
  final List<String>? songSegments =
      songPath != null &&
          isSafDocumentInTreeScope(
            documentUri: songPath,
            treeUri: songTreeUri,
          ) &&
          segments != null &&
          segments.every(isSafDirectorySegment)
      ? (segments..removeLast())
      : null;
  switch (saveMode) {
    case LocalMatchSaveMode.song:
      if (songSegments == null) {
        return (
          target: null,
          failure: _songTreeFailure(
            songPath: songPath,
            songTreeUri: songTreeUri,
          ),
        );
      }
      return (
        target: AndroidSafSaveTarget(
          treeUri: songTreeUri,
          directorySegments: songSegments,
          treeLabel: songTreeLabel ?? '',
        ),
        failure: null,
      );
    case LocalMatchSaveMode.mirror:
      final String? saveTree = _saveTreeOrNull(saveTreeUri);
      if (saveTree == null) {
        return (
          target: null,
          failure: AndroidSafSaveTargetFailure.missingSaveTree,
        );
      }
      if (songSegments == null) {
        return (
          target: null,
          failure: _songTreeFailure(
            songPath: songPath,
            songTreeUri: songTreeUri,
          ),
        );
      }
      return (
        target: AndroidSafSaveTarget(
          treeUri: saveTree,
          directorySegments: songSegments,
          treeLabel: saveTreeLabel ?? '',
        ),
        failure: null,
      );
    case LocalMatchSaveMode.specify:
      final String? saveTree = _saveTreeOrNull(saveTreeUri);
      if (saveTree == null) {
        return (
          target: null,
          failure: AndroidSafSaveTargetFailure.missingSaveTree,
        );
      }
      if (songSegments == null) {
        return (
          target: null,
          failure: _songTreeFailure(
            songPath: songPath,
            songTreeUri: songTreeUri,
          ),
        );
      }
      return (
        target: AndroidSafSaveTarget(
          treeUri: saveTree,
          directorySegments: const <String>[],
          treeLabel: saveTreeLabel ?? '',
        ),
        failure: null,
      );
  }
}

AndroidSafSaveTargetFailure _songTreeFailure({
  required String? songPath,
  required String songTreeUri,
}) {
  // 歌曲本身可解析但不在该树内 → 树外；否则是路径形态不认识（例如本地路径）。
  if (safDocumentIdOf(songPath) == null) {
    return AndroidSafSaveTargetFailure.unknownSongPath;
  }
  if (safDocumentIdOf(songTreeUri) == null) {
    return AndroidSafSaveTargetFailure.unknownSongPath;
  }
  return AndroidSafSaveTargetFailure.songOutsideTree;
}

String? _saveTreeOrNull(String? value) {
  final String text = value?.trim() ?? '';
  return _safUriOf(text) == null ? null : text;
}

/// 所有保存路径入口使用同一 URI 合同；异常输入按不可推导处理，不进入原生写入。
Uri? _safUriOf(String? value) {
  try {
    final Uri? uri = Uri.tryParse(value?.trim() ?? '');
    if (uri == null || uri.scheme != 'content' || uri.authority.isEmpty) {
      return null;
    }
    final segments = uri.pathSegments;
    if ((segments.length != 2 && segments.length != 4) ||
        segments[0] != 'tree' ||
        segments[1].isEmpty) {
      return null;
    }
    if (segments.length == 4 &&
        (segments[2] != 'document' || segments[3].isEmpty)) {
      return null;
    }
    return uri;
  } on FormatException {
    return null;
  }
}

String _documentId(Uri uri) {
  final segments = uri.pathSegments;
  return segments.length == 4 ? segments[3] : segments[1];
}

bool _safeSegment(String segment) {
  final name = segment.trim();
  return name.isNotEmpty &&
      name != '.' &&
      name != '..' &&
      !name.contains('/') &&
      !name.contains(r'\') &&
      !name.contains('\u0000');
}
