import '../../../core/config/config.dart';

import 'package:lddc_lyrics_runtime/lddc_lyrics_runtime.dart';

/// 设置页分组：对齐Python版 `setting.py` 的配置分区语义。
enum SettingsSection {
  save,
  search,
  desktopLyrics,
  lyrics,
  translate,
  app,
  tools,
}

/// 翻译配置区的条件字段。
enum SettingsTranslateField {
  openAiProfile,
  openAiBaseUrl,
  openAiApiKey,
  openAiModel,
}

/// 设置页一次性提示码。
///
/// Controller 只保存稳定 code，具体中文/英文文案由 UI 层根据当前语言渲染。
/// 这样运行时切换语言后不会把旧中文提示继续带到 Snackbar 中，也避免业务层散落可见文案。
enum SettingsNoticeCode {
  safPermissionReleased,
  safPermissionReleaseFailed,
  defaultSavePathUpdated,
  defaultSavePathRestored,
  defaultSaveRootAuthorizationFailed,
  directoryPickerUnsupported,
  lyricsFileNameFormatUpdated,
  id3VersionUpdated,
  lyricsLangOrderEmpty,
  lyricsLangOrderUpdated,
  skipInstUpdated,
  autoSelectUpdated,
  addEndTimestampUpdated,
  msDigitsUpdated,
  lastRefStyleUpdated,
  tagInfoSourceUpdated,
  desktopSourcesEmpty,
  desktopSourcesUpdated,
  desktopDefaultLangsEmpty,
  desktopLangsUpdated,
  desktopFontFamilyUpdated,
  desktopRefreshRateUpdated,
  desktopPlayedColorsUpdated,
  desktopUnplayedColorsUpdated,
  desktopFontSizeUpdated,
  desktopPanelFontSizeUpdated,
  desktopShowFuriganaUpdated,
  translateSourceUpdated,
  translateTargetLangUpdated,
  openAiProfileUpdated,
  openAiBaseUrlUpdated,
  openAiApiKeyUpdated,
  openAiModelUpdated,
  searchSourcesEmpty,
  searchSourcesUpdated,
  appLanguageUpdated,
  appColorSchemeUpdated,
  appLogLevelUpdated,
  autoCheckUpdateUpdated,
  sectionNoRestorableConfig,
  sectionDefaultsRestored,
  allDefaultsRestored,
  associationManagerOpened,
  logDirectoryOpened,
  logDirectoryOpenFailed,
  cacheCleared,
  cacheClearFailed,
  configWriteFailed,
}

/// 排序/勾选复合项：用于承载Python版顺序列表与来源列表的结构化语义。
class SettingsOrderedToggleItem {
  const SettingsOrderedToggleItem({
    required this.value,
    required this.label,
    required this.selected,
  });

  final String value;
  final String label;
  final bool selected;

  SettingsOrderedToggleItem copyWith({
    String? value,
    String? label,
    bool? selected,
  }) {
    return SettingsOrderedToggleItem(
      value: value ?? this.value,
      label: label ?? this.label,
      selected: selected ?? this.selected,
    );
  }
}

/// 设置页载荷：承载当前配置快照与锚点状态。
class SettingsPagePayload {
  const SettingsPagePayload({
    required this.config,
    required this.activeSection,
    required this.showDesktopSections,
    required this.visibleTranslateFields,
    this.showSafPermissions = false,
    this.defaultSaveRootAuthorizationRequired = false,
    this.persistedTrees = const [],
    this.isLoadingTrees = false,
    this.hasTreesError = false,
    this.releasingTreeUri,
  });

  final AppConfig config;
  final SettingsSection activeSection;

  /// 是否展示桌面专属分区（桌面歌词、工具）。
  ///
  /// 这两个分区的全部字段只被 Windows 桌面歌词窗口与桌面工具消费，移动端和 Web
  /// 没有对应能力；继续展示会让用户在设置里找不存在的功能，因此统一由能力开关控制。
  final bool showDesktopSections;
  final Set<SettingsTranslateField> visibleTranslateFields;
  final bool showSafPermissions;
  final bool defaultSaveRootAuthorizationRequired;
  final List<AndroidSafPersistedTree> persistedTrees;
  final bool isLoadingTrees;
  final bool hasTreesError;
  final String? releasingTreeUri;

  SettingsPagePayload copyWith({
    AppConfig? config,
    SettingsSection? activeSection,
    bool? showDesktopSections,
    Set<SettingsTranslateField>? visibleTranslateFields,
  }) {
    return SettingsPagePayload(
      config: config ?? this.config,
      activeSection: activeSection ?? this.activeSection,
      showDesktopSections: showDesktopSections ?? this.showDesktopSections,
      visibleTranslateFields:
          visibleTranslateFields ?? this.visibleTranslateFields,
      showSafPermissions: showSafPermissions,
      defaultSaveRootAuthorizationRequired:
          defaultSaveRootAuthorizationRequired,
      persistedTrees: persistedTrees,
      isLoadingTrees: isLoadingTrees,
      hasTreesError: hasTreesError,
      releasingTreeUri: releasingTreeUri,
    );
  }
}
