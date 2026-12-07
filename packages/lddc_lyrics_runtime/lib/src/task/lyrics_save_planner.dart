import 'package:path/path.dart' as p;
import 'package:lddc_lyrics_core/lddc_lyrics_core.dart';
import 'android_saf_save_paths.dart';
import 'file_save_target.dart';
import 'lyrics_path_template_formatter.dart';
import 'lyrics_save_modes.dart';

enum LyricsSavePlanErrorCode {
  missingSaveRoot,
  missingSongRoot,
  missingSongPath,
  missingLyricsInfo,
  songOutsideRoot,
}

/// 未取得远端命名信息时 target 为空，只有明确的预览占位，不能用于存在检查或写入。
final class LyricsSavePlan {
  const LyricsSavePlan._({
    required this.lyricsFormat,
    required this.fileName,
    required this.displayPath,
    this.target,
    this.errorCode,
  });
  factory LyricsSavePlan.error(LyricsSavePlanErrorCode code) =>
      LyricsSavePlan._(
        lyricsFormat: LyricsFormat.lineByLineLrc,
        fileName: '',
        displayPath: '',
        errorCode: code,
      );
  final LyricsFormat lyricsFormat;
  final String fileName;
  final String displayPath;
  final FileSaveTarget? target;
  final LyricsSavePlanErrorCode? errorCode;
  bool get isSuccess => errorCode == null;
}

/// 唯一保存规划入口：只处理当前歌曲的小型元数据，不读取文件或保留作业内容。
final class LyricsSavePlanner {
  const LyricsSavePlanner._();

  static LyricsSavePlan planSearch({
    required String folder,
    required String fileNameFormat,
    required SongInfo songInfo,
    required List<String> lyricLangs,
    required LyricsFormat lyricsFormat,
    String? treeLabel,
  }) {
    if (_isSaf(folder)) {
      if (safDirectoryUri(treeUri: folder, directorySegments: const []) ==
          null) {
        return LyricsSavePlan.error(LyricsSavePlanErrorCode.missingSaveRoot);
      }
      final fileName = LyricsPathTemplateFormatter.buildFileName(
        fileNameFormat: '$fileNameFormat${lyricsFormat.ext}',
        songInfo: songInfo,
        lyricLangs: lyricLangs,
      );
      final target = SafDocumentTarget(
        target: AndroidSafSaveTarget(
          treeUri: folder,
          directorySegments: const [],
          treeLabel: treeLabel ?? '',
        ),
        fileName: fileName,
      );
      return _resolved(lyricsFormat, fileName, target);
    }
    final target = LocalFileTarget(
      LyricsPathTemplateFormatter.buildPath(
        folder: folder,
        fileNameFormat: '$fileNameFormat${lyricsFormat.ext}',
        songInfo: songInfo,
        lyricLangs: lyricLangs,
      ),
    );
    return _resolved(lyricsFormat, target.fileName, target);
  }

  static LyricsSavePlan planLocalMatch({
    required LocalMatchSaveMode directoryMode,
    required LocalMatchFileNameMode fileNameMode,
    required SongInfo localInfo,
    required LyricsFormat lyricsFormat,
    required String fileNameFormat,
    required List<String> lyricLangs,
    required String? saveRootPath,
    required SongInfo? lyricsInfo,
    required bool allowLyricsPlaceholder,
    required String? songRootPath,
    String? safRelativePath,
    String? songTreeLabel,
    String? saveTreeLabel,
  }) {
    final sourcePath = localInfo.path;
    if (sourcePath == null || sourcePath.trim().isEmpty) {
      return LyricsSavePlan.error(LyricsSavePlanErrorCode.missingSongPath);
    }
    final saf = _isSaf(sourcePath);
    // 文档 ID 由 provider 分配。原名和层级都从扫描记录读取。
    final sourceDocument = saf ? safRelativePath : sourcePath;
    if (sourceDocument == null || sourceDocument.isEmpty) {
      return LyricsSavePlan.error(LyricsSavePlanErrorCode.missingSongPath);
    }
    final sourceStem = (saf ? p.posix : p.context).basenameWithoutExtension(
      sourceDocument,
    );
    String? folder;
    AndroidSafSaveTarget? safDirectory;
    if (saf) {
      final resolved = resolveAndroidSafSaveTarget(
        saveMode: directoryMode,
        songPath: sourcePath,
        songTreeUri: songRootPath ?? '',
        songRelativePath: sourceDocument,
        saveTreeUri: saveRootPath,
        songTreeLabel: songTreeLabel,
        saveTreeLabel: saveTreeLabel,
      );
      safDirectory = resolved.target;
      if (safDirectory == null) {
        return LyricsSavePlan.error(switch (resolved.failure) {
          AndroidSafSaveTargetFailure.missingSaveTree =>
            LyricsSavePlanErrorCode.missingSaveRoot,
          AndroidSafSaveTargetFailure.songOutsideTree =>
            LyricsSavePlanErrorCode.songOutsideRoot,
          _ => LyricsSavePlanErrorCode.missingSongRoot,
        });
      }
    } else {
      switch (directoryMode) {
        case LocalMatchSaveMode.mirror:
          if (saveRootPath == null || saveRootPath.trim().isEmpty) {
            return LyricsSavePlan.error(
              LyricsSavePlanErrorCode.missingSaveRoot,
            );
          }
          if (songRootPath == null || songRootPath.trim().isEmpty) {
            return LyricsSavePlan.error(
              LyricsSavePlanErrorCode.missingSongRoot,
            );
          }
          if (!p.isWithin(
            p.normalize(p.absolute(songRootPath)),
            p.normalize(p.absolute(sourcePath)),
          )) {
            return LyricsSavePlan.error(
              LyricsSavePlanErrorCode.songOutsideRoot,
            );
          }
          folder = p.join(
            saveRootPath,
            p.dirname(p.relative(sourcePath, from: songRootPath)),
          );
        case LocalMatchSaveMode.song:
          folder = p.dirname(sourcePath);
        case LocalMatchSaveMode.specify:
          if (saveRootPath == null || saveRootPath.trim().isEmpty) {
            return LyricsSavePlan.error(
              LyricsSavePlanErrorCode.missingSaveRoot,
            );
          }
          folder = saveRootPath;
      }
    }

    final needsLyrics =
        fileNameMode == LocalMatchFileNameMode.formatByLyrics ||
        (fileNameMode == LocalMatchFileNameMode.song && localInfo.fromCue);
    final pending = needsLyrics && lyricsInfo == null;
    if (pending && !allowLyricsPlaceholder) {
      return LyricsSavePlan.error(LyricsSavePlanErrorCode.missingLyricsInfo);
    }
    final fileName = pending
        ? '$fileNameFormat${lyricsFormat.ext}'
        : (fileNameMode == LocalMatchFileNameMode.song && !localInfo.fromCue ||
              fileNameMode == LocalMatchFileNameMode.formatBySong &&
                  !localInfo.fromCue &&
                  (localInfo.title == null || localInfo.title!.isEmpty))
        ? LyricsPathTemplateFormatter.sanitizeFileName(
            '$sourceStem${lyricsFormat.ext}',
          )
        : LyricsPathTemplateFormatter.buildFileName(
            fileNameFormat: '$fileNameFormat${lyricsFormat.ext}',
            songInfo: fileNameMode == LocalMatchFileNameMode.formatByLyrics
                ? lyricsInfo!
                : localInfo,
            lyricLangs: lyricLangs,
          );

    if (fileNameMode == LocalMatchFileNameMode.song && localInfo.fromCue) {
      final disc = LyricsPathTemplateFormatter.sanitizeFileName(sourceStem);
      if (safDirectory != null) {
        safDirectory = AndroidSafSaveTarget(
          treeUri: safDirectory.treeUri,
          directorySegments: [...safDirectory.directorySegments, disc],
          treeLabel: safDirectory.treeLabel,
        );
      } else {
        folder = p.join(folder!, disc);
      }
    }
    if (safDirectory != null) {
      final target = SafDocumentTarget(
        target: safDirectory,
        fileName: fileName,
      );
      return LyricsSavePlan._(
        lyricsFormat: lyricsFormat,
        fileName: fileName,
        displayPath: target.displayPath,
        target: pending ? null : target,
      );
    }
    final target = LocalFileTarget(
      p.join(LyricsPathTemplateFormatter.sanitizePath(folder!), fileName),
    );
    return LyricsSavePlan._(
      lyricsFormat: lyricsFormat,
      fileName: fileName,
      displayPath: target.displayPath,
      target: pending ? null : target,
    );
  }

  static LyricsSavePlan _resolved(
    LyricsFormat format,
    String name,
    FileSaveTarget target,
  ) => LyricsSavePlan._(
    lyricsFormat: format,
    fileName: name,
    displayPath: target.displayPath,
    target: target,
  );
  static bool _isSaf(String path) => Uri.tryParse(path)?.scheme == 'content';
}
