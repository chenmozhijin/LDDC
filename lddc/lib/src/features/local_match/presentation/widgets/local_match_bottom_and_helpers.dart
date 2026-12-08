import 'package:material_ui/material_ui.dart';

import '../../../../core/i18n/i18n.dart';
import '../../../../core/accessibility/app_action_semantics.dart';

import 'package:lddc_lyrics_core/lddc_lyrics_core.dart';
import 'package:lddc_lyrics_runtime/lddc_lyrics_runtime.dart';

import '../../application/local_match_page_controller.dart';
import '../../application/local_match_page_state.dart';
import '../../application/local_match_run_validator.dart';
import '../local_match_notice_text.dart';
import 'local_match_issues_sheet.dart';

class LocalMatchBottomActionBar extends StatelessWidget {
  const LocalMatchBottomActionBar({
    super.key,
    required this.state,
    required this.controller,
  });

  final LocalMatchPageState state;
  final LocalMatchPageController controller;

  @override
  Widget build(BuildContext context) {
    final List<String> validationMessages = localMatchInlineValidationMessages(
      context,
      state,
    );
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final bool isBusy = state.isBusy;
    final String primaryText = isBusy
        ? localMatchProgressMessageText(context, state)
        : validationMessages.isEmpty
        ? context.l10n.localMatchReadyToStart
        : validationMessages.first;
    // 底栏一行放不下全部问题，除首条外用徽标提示剩余条数，点按弹出完整清单。
    final int hiddenIssueCount = validationMessages.length - 1;
    return SafeArea(
      top: false,
      child: Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: <Widget>[
              Expanded(
                child: isBusy || validationMessages.isEmpty
                    ? Text(
                        primaryText,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      )
                    // 启动被阻止的原因必须在不展开「匹配规则」卡片的前提下可见：
                    // 首条问题直接写在常驻底栏，其余条数用徽标提示并可点开完整清单。
                    : InkWell(
                        key: const ValueKey<String>(
                          'local_match_validation_details',
                        ),
                        onTap: () => showLocalMatchIssuesSheet(
                          context: context,
                          messages: validationMessages,
                        ),
                        borderRadius: BorderRadius.circular(8),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Row(
                            children: <Widget>[
                              Icon(
                                Icons.error_outline,
                                size: 18,
                                color: colorScheme.error,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  primaryText,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              if (hiddenIssueCount > 0) ...<Widget>[
                                const SizedBox(width: 8),
                                Semantics(
                                  label: context.l10n
                                      .localMatchValidationMoreIssues(
                                        hiddenIssueCount,
                                      ),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 1,
                                    ),
                                    decoration: BoxDecoration(
                                      color: colorScheme.errorContainer,
                                      borderRadius: BorderRadius.circular(999),
                                    ),
                                    child: Text(
                                      '+$hiddenIssueCount',
                                      style: Theme.of(context)
                                          .textTheme
                                          .labelSmall
                                          ?.copyWith(
                                            color: colorScheme.onErrorContainer,
                                            fontFeatures: const <FontFeature>[
                                              FontFeature.tabularFigures(),
                                            ],
                                          ),
                                    ),
                                  ),
                                ),
                              ],
                              Icon(
                                Icons.chevron_right,
                                size: 18,
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ],
                          ),
                        ),
                      ),
              ),
              const SizedBox(width: 12),
              AppActionSemantics(
                identifier: AppSemanticsIdentifiers.localMatchStart,
                label: state.isBusy
                    ? context.l10n.actionCancel
                    : context.l10n.localMatchActionStart,
                onTap: localMatchResolveStartAction(state)
                    ? controller.startOrCancel
                    : null,
                child: FilledButton.icon(
                  key: const ValueKey<String>('local_match_start_or_cancel'),
                  onPressed: localMatchResolveStartAction(state)
                      ? controller.startOrCancel
                      : null,
                  icon: Icon(
                    state.isBusy
                        ? Icons.stop_circle_outlined
                        : Icons.play_arrow_outlined,
                  ),
                  label: Text(
                    state.isBusy
                        ? context.l10n.actionCancel
                        : context.l10n.localMatchActionStart,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

bool localMatchResolveStartAction(LocalMatchPageState state) {
  if (state.isBusy) {
    return true;
  }
  return state.canStart && validateLocalMatchRun(state).isEmpty;
}

/// 队列为空时的统一说明文案。
///
/// 三种成因必须区分：扫描完成但零命中、安卓目录树尚未选择、桌面端尚未导入。
/// 安卓端没有"添加文件/文件夹"入口，继续显示桌面文案会让用户去找不存在的导入按钮。
/// 队列卡副标题与空态提示共用本函数，避免同一句话两处维护、两边漂移。
String localMatchEmptyQueueHint(
  BuildContext context, {
  required bool scanCompletedWithoutMatch,
  required bool isAndroidMode,
}) {
  if (scanCompletedWithoutMatch) {
    return context.l10n.localMatchScanNoMatch;
  }
  return isAndroidMode
      ? context.l10n.localMatchAndroidQueueEmptyHint
      : context.l10n.localMatchQueueEmptyHint;
}

List<String> localMatchInlineValidationMessages(
  BuildContext context,
  LocalMatchPageState state,
) {
  final List<String> messages = validateLocalMatchRun(state)
      .map(
        (LocalMatchRunValidationIssue issue) => localMatchValidationIssueText(
          context,
          issue,
          androidTreeMode: state.isAndroidMode,
        ),
      )
      .toList(growable: false);
  // 不同的校验码可能落到同一句话：安卓未选目录树时"未选目录树"和"队列为空"都是
  // 「请先选择目录树」。同一句话重复展示会让用户以为有两件事要处理，这里按文案
  // 去重并保留首次出现顺序（集合字面量本身是有序的 LinkedHashSet）。
  return List<String>.unmodifiable(<String>{...messages});
}

List<String> localMatchVisualValidationMessages(
  BuildContext context,
  LocalMatchPageState state,
) {
  const Set<LocalMatchRunValidationCode> inlineOnlyCodes =
      <LocalMatchRunValidationCode>{
        LocalMatchRunValidationCode.emptyLangs,
        LocalMatchRunValidationCode.emptySources,
        LocalMatchRunValidationCode.emptyQueue,
      };
  // 这些基础缺口已经由底部启动栏直接提示；这里必须按结构化 code 过滤，
  // 不能按中文文案比较，否则文案本地化或重写后 UI 与 controller 会再次漂移。
  return validateLocalMatchRun(state)
      .where(
        (LocalMatchRunValidationIssue issue) =>
            !inlineOnlyCodes.contains(issue.code),
      )
      .map(
        (LocalMatchRunValidationIssue issue) => localMatchValidationIssueText(
          context,
          issue,
          androidTreeMode: state.isAndroidMode,
        ),
      )
      .toList(growable: false);
}

String? localMatchSkipExistingHint(
  BuildContext context,
  LocalMatchPageState state,
) {
  if (localMatchSkipExistingConfigBlocked(state)) {
    return context.l10n.localMatchSkipExistingConflictHint;
  }
  return null;
}

String localMatchPhaseLabel(BuildContext context, LocalMatchTaskPhase phase) {
  return switch (phase) {
    LocalMatchTaskPhase.idle => context.l10n.localMatchPhaseIdle,
    LocalMatchTaskPhase.scanning => context.l10n.localMatchPhaseScanning,
    LocalMatchTaskPhase.matching => context.l10n.localMatchPhaseMatching,
    LocalMatchTaskPhase.writing => context.l10n.localMatchPhaseWriting,
    LocalMatchTaskPhase.completed => context.l10n.localMatchPhaseCompleted,
  };
}

String localMatchPhaseHint(BuildContext context, LocalMatchTaskPhase phase) {
  return switch (phase) {
    LocalMatchTaskPhase.idle => context.l10n.localMatchPhaseHintIdle,
    LocalMatchTaskPhase.scanning => context.l10n.localMatchPhaseHintScanning,
    LocalMatchTaskPhase.matching => context.l10n.localMatchPhaseHintMatching,
    LocalMatchTaskPhase.writing => context.l10n.localMatchPhaseHintWriting,
    LocalMatchTaskPhase.completed => context.l10n.localMatchPhaseHintCompleted,
  };
}

String localMatchProgressMessageText(
  BuildContext context,
  LocalMatchPageState state,
) {
  final LocalMatchProgressMessage message = state.progressMessage;
  if (message.code == LocalMatchProgressMessageCode.external) {
    final String detail = message.detail?.trim() ?? '';
    return detail.isEmpty
        ? localMatchPhaseHint(context, state.taskPhase)
        : detail;
  }
  return switch (message.code) {
    LocalMatchProgressMessageCode.none => localMatchPhaseHint(
      context,
      state.taskPhase,
    ),
    LocalMatchProgressMessageCode.importCompleted =>
      context.l10n.localMatchProgressImportCompleted,
    LocalMatchProgressMessageCode.cancelling =>
      context.l10n.localMatchNoticeCancelling,
    LocalMatchProgressMessageCode.scanningFiles =>
      context.l10n.localMatchIteratingFiles,
    LocalMatchProgressMessageCode.scanCancelled =>
      context.l10n.localMatchNoticeScanCancelled,
    LocalMatchProgressMessageCode.scanCompleted =>
      context.l10n.localMatchProgressScanCompleted,
    LocalMatchProgressMessageCode.scanFailed =>
      context.l10n.localMatchProgressScanFailed,
    LocalMatchProgressMessageCode.matchingCancelled =>
      context.l10n.localMatchNoticeMatchCancelled,
    LocalMatchProgressMessageCode.matchingCompleted =>
      context.l10n.localMatchProgressMatchCompleted,
    LocalMatchProgressMessageCode.matchingFailed =>
      context.l10n.localMatchProgressMatchFailed,
    LocalMatchProgressMessageCode.preparingMatch =>
      context.l10n.localMatchProgressPreparingMatch,
    LocalMatchProgressMessageCode.external => localMatchPhaseHint(
      context,
      state.taskPhase,
    ),
  };
}

String localMatchPhasePipelineLabel(
  BuildContext context,
  LocalMatchTaskPhase phase,
) {
  return switch (phase) {
    LocalMatchTaskPhase.idle => context.l10n.localMatchPipelineIdle,
    LocalMatchTaskPhase.scanning => context.l10n.localMatchPipelineScanning,
    LocalMatchTaskPhase.matching => context.l10n.localMatchPipelineMatching,
    LocalMatchTaskPhase.writing => context.l10n.localMatchPipelineWriting,
    LocalMatchTaskPhase.completed => context.l10n.localMatchPipelineCompleted,
  };
}

String localMatchSongTitle(BuildContext context, LocalMatchQueueItem item) {
  final String title = item.songInfo.title?.trim() ?? '';
  return title.isNotEmpty ? title : context.l10n.localMatchUnknownSong;
}

String localMatchArtistLabel(SongInfo songInfo) {
  final String? artist = songInfo.artist?.join();
  if (artist == null || artist.trim().isEmpty) {
    return '-';
  }
  return artist;
}

String localMatchArtistAlbumSubtitle(LocalMatchQueueItem item) {
  final List<String> fragments = <String>[
    localMatchArtistLabel(item.songInfo),
    if ((item.songInfo.album ?? '').trim().isNotEmpty) item.songInfo.album!,
  ];
  return fragments.join(' · ');
}

String localMatchDurationLabel(BuildContext context, SongInfo songInfo) {
  return songInfo.formattedDuration.isNotEmpty
      ? songInfo.formattedDuration
      : context.l10n.localMatchUnknownDuration;
}

class LocalMatchRowAction {
  const LocalMatchRowAction({
    required this.value,
    required this.label,
    required this.icon,
  });

  final String value;
  final String label;
  final IconData icon;
}

List<LocalMatchRowAction> localMatchRowActions(
  BuildContext context,
  LocalMatchQueueItem item,
  bool isSelectionMode,
) {
  final List<LocalMatchRowAction> actions = <LocalMatchRowAction>[
    LocalMatchRowAction(
      value: 'search',
      label: context.l10n.localMatchRowActionOpenInSearch,
      icon: Icons.search_outlined,
    ),
    if (!isSelectionMode)
      LocalMatchRowAction(
        value: 'selectMode',
        label: context.l10n.localMatchRowActionEnterSelection,
        icon: Icons.checklist_outlined,
      ),
  ];
  final String songPath = item.songInfo.path?.trim() ?? '';
  final String outputPath = item.outputPath?.trim() ?? '';
  final bool canOpenSongDirectory =
      songPath.isNotEmpty && !songPath.startsWith('content://');
  final bool canOpenOutputDirectory =
      outputPath.isNotEmpty && !outputPath.startsWith('content://');
  if (canOpenSongDirectory) {
    actions.add(
      LocalMatchRowAction(
        value: 'songDir',
        label: context.l10n.localMatchRowActionOpenSongDirectory,
        icon: Icons.folder_open_outlined,
      ),
    );
  }
  if (canOpenOutputDirectory) {
    actions.add(
      LocalMatchRowAction(
        value: 'saveDir',
        label: context.l10n.localMatchRowActionOpenSaveDirectory,
        icon: Icons.drive_folder_upload_outlined,
      ),
    );
    actions.add(
      LocalMatchRowAction(
        value: 'lyricsFile',
        label: context.l10n.localMatchRowActionOpenLyrics,
        icon: Icons.lyrics_outlined,
      ),
    );
  }
  return actions;
}

List<Source> localMatchAvailableSources(BuildContext context) {
  return const <Source>[Source.qm, Source.kg, Source.ne, Source.lrclib];
}

String localMatchSourceLabel(BuildContext context, Source source) {
  return switch (source) {
    Source.qm => context.l10n.sourceQQMusic,
    Source.kg => context.l10n.sourceKugou,
    Source.ne => context.l10n.sourceNetease,
    Source.lrclib => context.l10n.sourceLrclib,
    _ => source.value,
  };
}

String localMatchSaveModeLabel(BuildContext context, LocalMatchSaveMode value) {
  return switch (value) {
    LocalMatchSaveMode.song => context.l10n.localMatchSaveModeSong,
    LocalMatchSaveMode.mirror => context.l10n.localMatchSaveModeMirror,
    LocalMatchSaveMode.specify => context.l10n.localMatchSaveModeSpecify,
  };
}

String localMatchFileNameModeLabel(
  BuildContext context,
  LocalMatchFileNameMode value,
) {
  return switch (value) {
    LocalMatchFileNameMode.song => context.l10n.localMatchFileNameModeSong,
    LocalMatchFileNameMode.formatBySong =>
      context.l10n.localMatchFileNameModeFormatBySong,
    LocalMatchFileNameMode.formatByLyrics =>
      context.l10n.localMatchFileNameModeFormatByLyrics,
  };
}

String localMatchFileNameModeHint(
  BuildContext context,
  LocalMatchFileNameMode value,
) {
  return switch (value) {
    LocalMatchFileNameMode.song => context.l10n.localMatchFileNameHintSong,
    LocalMatchFileNameMode.formatBySong =>
      context.l10n.localMatchFileNameHintFormatBySong,
    LocalMatchFileNameMode.formatByLyrics =>
      context.l10n.localMatchFileNameHintFormatByLyrics,
  };
}

String localMatchSaveToTagModeLabel(
  BuildContext context,
  LocalMatchSaveToTagMode value,
) {
  return switch (value) {
    LocalMatchSaveToTagMode.onlyFile =>
      context.l10n.localMatchSaveToTagOnlyFile,
    LocalMatchSaveToTagMode.onlyTag => context.l10n.localMatchSaveToTagOnlyTag,
    LocalMatchSaveToTagMode.both => context.l10n.localMatchSaveToTagBoth,
  };
}

String localMatchSavePlanBlockingText(
  BuildContext context,
  LocalMatchSavePlanBlocker blocker,
) {
  return switch (blocker) {
    LocalMatchSavePlanBlocker.needsSaveRoot =>
      context.l10n.localMatchValidationNeedsSaveRoot,
    LocalMatchSavePlanBlocker.needsSongRoot =>
      context.l10n.localMatchValidationNeedsSongRoot,
    LocalMatchSavePlanBlocker.unknown =>
      context.l10n.localMatchValidationUnknownSavePath,
    LocalMatchSavePlanBlocker.none => '',
  };
}

String localMatchPendingLyricsPathText(
  BuildContext context,
  LocalMatchSavePlan plan,
) {
  final String rootLabel = plan.pendingFileNameRootLabel?.trim() ?? '';
  if (rootLabel.isEmpty) {
    return context.l10n.localMatchPendingLyricsFileName;
  }
  return context.l10n.localMatchPendingLyricsFileNameAt(rootLabel);
}

String localMatchSavePlanPreviewText(
  BuildContext context,
  LocalMatchSavePlan plan,
) {
  if (plan.hasBlockingError) {
    return localMatchSavePlanBlockingText(context, plan.blocker);
  }
  final List<String> fragments = <String>[
    if (plan.kind == LocalMatchSavePlanKind.tagOnly)
      context.l10n.localMatchPreviewTagOnly,
    if (plan.kind == LocalMatchSavePlanKind.fileAndTag)
      context.l10n.localMatchPreviewWriteTag,
    if ((plan.targetPath ?? '').trim().isNotEmpty) plan.targetPath!.trim(),
    if ((plan.targetPath ?? '').trim().isEmpty && plan.waitsForLyricsFileName)
      localMatchPendingLyricsPathText(context, plan),
  ];
  return fragments.isEmpty
      ? context.l10n.localMatchPreviewNoOutput
      : fragments.join(' + ');
}

String localMatchQueueItemDisplayLyricsPath(
  BuildContext context,
  LocalMatchQueueItem item,
) {
  // 写入完成后优先用保存实现给出的可读落点（授权树显示名 + 相对层级），
  // 而不是 outputPath 里那条对用户无意义的编码 URI；拿不到可读落点时才退回它，
  // 保证任何情况下都有内容可显示。
  final String writtenDisplayPath = item.lastStatus?.displayPath?.trim() ?? '';
  if (writtenDisplayPath.isNotEmpty) {
    return writtenDisplayPath;
  }
  final String resolvedOutputPath = item.outputPath?.trim() ?? '';
  if (resolvedOutputPath.isNotEmpty) {
    return resolvedOutputPath;
  }
  if (item.savePlan.kind == LocalMatchSavePlanKind.tagOnly) {
    return context.l10n.localMatchPreviewSongTagOnly;
  }
  if (item.savePlan.waitsForLyricsFileName) {
    return localMatchPendingLyricsPathText(context, item.savePlan);
  }
  return localMatchSavePlanPreviewText(context, item.savePlan);
}

String? localMatchQueueItemFailureSummary(
  BuildContext context,
  LocalMatchQueueItem item,
) {
  if (item.savePlan.hasBlockingError) {
    final String message = localMatchSavePlanBlockingText(
      context,
      item.savePlan.blocker,
    );
    return message.isEmpty
        ? context.l10n.localMatchCalcSavePathFailed
        : message;
  }
  final String text = item.lastStatus?.text.trim() ?? '';
  if (text.isEmpty || !item.hasFailed) {
    return null;
  }
  return text;
}
