import 'package:lddc_lyrics_core/lddc_lyrics_core.dart';
import 'package:lddc_lyrics_runtime/lddc_lyrics_runtime.dart';

import 'local_match_page_state.dart';

/// 生成队列预览所需的不可变配置快照。
final class LocalMatchPreviewOptions {
  LocalMatchPreviewOptions({
    required this.saveMode,
    required this.fileNameMode,
    required this.saveToTagMode,
    required this.lyricsFormat,
    required this.fileNameFormat,
    required List<String> selectedLangs,
    required this.saveRootPath,
    required this.androidSongTreeUri,
    required this.androidSongTreeLabel,
    required this.androidSaveTreeUri,
    required this.androidSaveTreeLabel,
  }) : selectedLangs = List<String>.unmodifiable(selectedLangs);

  final LocalMatchSaveMode saveMode;
  final LocalMatchFileNameMode fileNameMode;
  final LocalMatchSaveToTagMode saveToTagMode;
  final LyricsFormat lyricsFormat;
  final String fileNameFormat;
  final List<String> selectedLangs;
  final String? saveRootPath;

  /// 歌曲所在授权树（Android）。
  final String androidSongTreeUri;
  final String androidSongTreeLabel;

  /// 保存根授权树（Android，仅 mirror/specify 使用）。
  final String? androidSaveTreeUri;
  final String androidSaveTreeLabel;
}

/// 队列预览与保存路径规划协调器，不持有 controller state 或第二份队列。
final class LocalMatchPreviewSaveCoordinator {
  const LocalMatchPreviewSaveCoordinator();

  LocalMatchQueueItem buildDesktopPreview(
    LocalMatchQueueItem item,
    LocalMatchPreviewOptions options,
  ) {
    final bool needsTagWrite =
        !item.songInfo.fromCue &&
        (options.saveToTagMode == LocalMatchSaveToTagMode.onlyTag ||
            options.saveToTagMode == LocalMatchSaveToTagMode.both);
    final bool needsFileWrite =
        item.songInfo.fromCue ||
        options.saveToTagMode != LocalMatchSaveToTagMode.onlyTag;
    if (!needsFileWrite) {
      return item.copyWith(
        savePlan: needsTagWrite
            ? const LocalMatchSavePlan(kind: LocalMatchSavePlanKind.tagOnly)
            : const LocalMatchSavePlan(kind: LocalMatchSavePlanKind.none),
      );
    }
    final LyricsSavePlan plan = LyricsSavePlanner.planLocalMatch(
      directoryMode: options.saveMode,
      fileNameMode: options.fileNameMode,
      localInfo: item.songInfo,
      lyricsFormat: options.lyricsFormat,
      fileNameFormat: options.fileNameFormat,
      lyricLangs: options.selectedLangs,
      saveRootPath: options.saveRootPath,
      lyricsInfo: null,
      allowLyricsPlaceholder: true,
      songRootPath: item.songRootPath,
    );
    final LocalMatchSavePlanKind kind = needsTagWrite
        ? LocalMatchSavePlanKind.fileAndTag
        : LocalMatchSavePlanKind.fileOnly;
    final LocalMatchSavePlan savePlan = plan.isSuccess
        ? LocalMatchSavePlan(kind: kind, targetPath: plan.displayPath)
        : plan.errorCode == LyricsSavePlanErrorCode.missingLyricsInfo
        ? LocalMatchSavePlan(kind: kind, pendingFileNameRootLabel: '')
        : LocalMatchSavePlan(
            kind: kind,
            blocker: savePathBlocker(plan.errorCode),
          );
    return item.copyWith(savePlan: savePlan);
  }

  LocalMatchQueueItem buildAndroidQueueItem(
    LocalMatchSongEntry entry,
    LocalMatchPreviewOptions options,
  ) {
    final LocalMatchQueueItem item = LocalMatchQueueItem(
      id: buildQueueItemId(entry.songInfo, entry.rootPath),
      songInfo: entry.songInfo,
      defaultRootPath: entry.rootPath,
      songRootPath: entry.rootPath,
      savePlan: const LocalMatchSavePlan(kind: LocalMatchSavePlanKind.none),
      lastStatus: null,
      outputPath: null,
      // 扫描阶段算好的可读位置：安卓端 SongInfo.path 是编码 URI，展示层不解析 URI。
      displaySongPath: entry.displayPath,
      safRelativePath: entry.safRelativePath,
    );
    return item.copyWith(
      savePlan: buildAndroidSavePlan(
        item.songInfo,
        options,
        safRelativePath: item.safRelativePath,
      ),
    );
  }

  LocalMatchSavePlan buildAndroidSavePlan(
    SongInfo songInfo,
    LocalMatchPreviewOptions options, {
    String? safRelativePath,
  }) {
    final bool needsTagWrite =
        !songInfo.fromCue &&
        (options.saveToTagMode == LocalMatchSaveToTagMode.onlyTag ||
            options.saveToTagMode == LocalMatchSaveToTagMode.both);
    final bool needsFileWrite =
        songInfo.fromCue ||
        options.saveToTagMode != LocalMatchSaveToTagMode.onlyTag;
    if (needsFileWrite) {
      final LocalMatchSavePlanKind kind = needsTagWrite
          ? LocalMatchSavePlanKind.fileAndTag
          : LocalMatchSavePlanKind.fileOnly;
      // 预览和执行使用唯一规划器；未知云端命名只展示待定目录，不能形成可写目标。
      final plan = LyricsSavePlanner.planLocalMatch(
        directoryMode: options.saveMode,
        fileNameMode: options.fileNameMode,
        localInfo: songInfo,
        lyricsFormat: options.lyricsFormat,
        fileNameFormat: options.fileNameFormat,
        lyricLangs: options.selectedLangs,
        saveRootPath: options.androidSaveTreeUri,
        songRootPath: options.androidSongTreeUri,
        safRelativePath: safRelativePath,
        songTreeLabel: options.androidSongTreeLabel,
        saveTreeLabel: options.androidSaveTreeLabel,
        lyricsInfo: null,
        allowLyricsPlaceholder: true,
      );
      if (!plan.isSuccess || plan.target is LocalFileTarget) {
        return LocalMatchSavePlan(
          kind: kind,
          blocker: savePathBlocker(plan.errorCode),
        );
      }
      if (plan.target == null) {
        final directory = plan.displayPath.substring(
          0,
          plan.displayPath.length - plan.fileName.length,
        );
        return LocalMatchSavePlan(
          kind: kind,
          pendingFileNameRootLabel: directory.endsWith('/')
              ? directory.substring(0, directory.length - 1)
              : directory,
        );
      }
      return LocalMatchSavePlan(kind: kind, targetPath: plan.displayPath);
    }
    return needsTagWrite
        ? const LocalMatchSavePlan(kind: LocalMatchSavePlanKind.tagOnly)
        : const LocalMatchSavePlan(kind: LocalMatchSavePlanKind.none);
  }

  String buildQueueItemId(SongInfo songInfo, String? rootPath) {
    return <String>[
      songInfo.path ?? '',
      rootPath ?? '',
      songInfo.title ?? '',
      songInfo.artistText,
      songInfo.album ?? '',
      songInfo.fromCue ? 'cue' : 'song',
    ].join('|');
  }

  LocalMatchSavePlanBlocker savePathBlocker(LyricsSavePlanErrorCode? code) {
    return switch (code) {
      LyricsSavePlanErrorCode.missingSaveRoot =>
        LocalMatchSavePlanBlocker.needsSaveRoot,
      LyricsSavePlanErrorCode.missingSongRoot =>
        LocalMatchSavePlanBlocker.needsSongRoot,
      _ => LocalMatchSavePlanBlocker.unknown,
    };
  }
}
