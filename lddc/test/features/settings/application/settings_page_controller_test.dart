import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lddc_lyrics_runtime/lddc_lyrics_runtime.dart';
import 'package:lddc_desktop_lyrics/lddc_desktop_lyrics.dart';
import 'package:lddc/src/core/capability/capability.dart';
import 'package:lddc/src/core/config/config.dart';
import 'package:lddc/src/features/settings/application/settings_page_controller.dart';
import 'package:lddc/src/features/settings/application/settings_page_dependencies.dart';
import 'package:lddc/src/features/settings/application/settings_page_models.dart';
import 'package:lddc_lyrics_flutter/lddc_lyrics_flutter.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart' show Override;

AndroidSafPersistedTree _permission(String uri) => AndroidSafPersistedTree(
  uri: uri,
  displayName: 'Music',
  persistedTimeMs: 0,
  readable: true,
  writable: true,
);

class _PermissionTreePort extends Fake implements AndroidSafTreePort {
  List<AndroidSafPersistedTree> trees = [];
  Future<List<AndroidSafPersistedTree>> Function()? load;
  Object? releaseError;
  final released = <String>[];

  @override
  Future<List<AndroidSafPersistedTree>> listPersistedTrees() async =>
      load == null ? trees : await load!();

  @override
  Future<void> releaseTreePermission(String uri) async {
    if (releaseError case final Object error) throw error;
    released.add(uri);
    trees = trees.where((tree) => tree.uri != uri).toList();
  }
}

void main() {
  group('SettingsPageController', () {
    test('F24系统授权列表不截断，迟到查询不能覆盖最新结果', () async {
      final first = Completer<List<AndroidSafPersistedTree>>();
      final port = _PermissionTreePort();
      port.load = () => first.future;
      final operations = AndroidSafTreeOperations();
      addTearDown(operations.close);
      final repository = _MemoryConfigRepository(ConfigDefaults.current);
      final container = ProviderContainer(
        overrides: _settingsOverrides(
          repository,
          capability: _mobileCapability(),
          treePort: port,
          treeOperations: operations,
        ),
      );
      addTearDown(container.dispose);
      final controller = container.read(
        settingsPageControllerProvider.notifier,
      );
      final old = controller.reloadPersistedTrees();
      port.load = null;
      port.trees = [
        for (var i = 0; i < 150; i++) _permission('content://provider/tree/$i'),
      ];
      await controller.reloadPersistedTrees();
      first.complete([_permission('content://provider/tree/old')]);
      await old;
      final payload = _payloadOf(
        container.read(settingsPageControllerProvider),
      );
      expect(payload.persistedTrees, hasLength(150));
      expect(payload.isLoadingTrees, isFalse);
      expect(payload.hasTreesError, isFalse);
    });

    test('F24设置释放等待作业清理，刷新系统列表并清除失效保存引用', () async {
      const uri = 'content://provider/tree/Music';
      final repository = _MemoryConfigRepository(ConfigDefaults.current);
      await repository.update({ConfigKey.storageDefaultSavePath: uri});
      final port = _PermissionTreePort()..trees = [_permission(uri)];
      final operations = AndroidSafTreeOperations();
      addTearDown(operations.close);
      var cancelled = false;
      final work = operations.register(
        treeUris: [uri],
        cancel: () {
          cancelled = true;
        },
      );
      final container = ProviderContainer(
        overrides: _settingsOverrides(
          repository,
          capability: _mobileCapability(),
          treePort: port,
          treeOperations: operations,
        ),
      );
      addTearDown(container.dispose);
      final controller = container.read(
        settingsPageControllerProvider.notifier,
      );
      await controller.reloadPersistedTrees();
      final releasing = controller.releaseTreePermission(uri);
      expect(cancelled, isTrue);
      expect(port.released, isEmpty);
      expect(
        _payloadOf(
          container.read(settingsPageControllerProvider),
        ).releasingTreeUri,
        uri,
      );
      work.finish();
      await releasing;
      expect(port.released, [uri]);
      expect(repository.current.storage.defaultSavePath, isEmpty);
      final payload = _payloadOf(
        container.read(settingsPageControllerProvider),
      );
      expect(payload.persistedTrees, isEmpty);
      expect(payload.releasingTreeUri, isNull);
      expect(
        container.read(settingsPageControllerProvider).action.message,
        SettingsNoticeCode.safPermissionReleased.name,
      );
    });

    test('F24列表及释放失败可重试，失败不能广播成功或丢失授权行', () async {
      const uri = 'content://provider/tree/Music';
      final port = _PermissionTreePort()..trees = [_permission(uri)];
      final operations = AndroidSafTreeOperations();
      addTearDown(operations.close);
      final events = <String>[];
      operations.revoked.listen(events.add);
      final container = ProviderContainer(
        overrides: _settingsOverrides(
          _MemoryConfigRepository(ConfigDefaults.current),
          capability: _mobileCapability(),
          treePort: port,
          treeOperations: operations,
        ),
      );
      addTearDown(container.dispose);
      final controller = container.read(
        settingsPageControllerProvider.notifier,
      );
      port.load = () async => throw Exception('provider unavailable');
      await controller.reloadPersistedTrees();
      expect(
        _payloadOf(
          container.read(settingsPageControllerProvider),
        ).hasTreesError,
        isTrue,
      );
      port.load = null;
      await controller.reloadPersistedTrees();
      port.releaseError = Exception('release failed');
      await controller.releaseTreePermission(uri);
      expect(events, isEmpty);
      expect(
        _payloadOf(
          container.read(settingsPageControllerProvider),
        ).persistedTrees,
        hasLength(1),
      );
      expect(
        container.read(settingsPageControllerProvider).action.message,
        SettingsNoticeCode.safPermissionReleaseFailed.name,
      );
      port.releaseError = null;
      await controller.releaseTreePermission(uri);
      expect(events, [uri]);
      expect(
        _payloadOf(
          container.read(settingsPageControllerProvider),
        ).persistedTrees,
        isEmpty,
      );
    });
    test('默认分组为保存并按能力决定桌面专属分组可见性', () {
      final _MemoryConfigRepository repository = _MemoryConfigRepository(
        ConfigDefaults.current,
      );
      final ProviderContainer container = ProviderContainer(
        overrides: _settingsOverrides(repository),
      );
      addTearDown(container.dispose);

      final SettingsPagePayload payload = _payloadOf(
        container.read(settingsPageControllerProvider),
      );
      expect(payload.activeSection, SettingsSection.save);
      expect(payload.showDesktopSections, isTrue);
    });

    test('移动能力下桌面专属分组不可见且当前分组回退到保存', () {
      final _MemoryConfigRepository repository = _MemoryConfigRepository(
        ConfigDefaults.current,
      );
      final ProviderContainer container = ProviderContainer(
        overrides: _settingsOverrides(
          repository,
          capability: _mobileCapability(),
        ),
      );
      addTearDown(container.dispose);

      expect(
        _payloadOf(
          container.read(settingsPageControllerProvider),
        ).showDesktopSections,
        isFalse,
      );
      container
          .read(settingsPageControllerProvider.notifier)
          .setActiveSection(SettingsSection.desktopLyrics);
      expect(
        _payloadOf(
          container.read(settingsPageControllerProvider),
        ).activeSection,
        SettingsSection.desktopLyrics,
      );

      // 重建成状态（等价于依赖/能力变化）时必须回退，否则锚点会指向隐藏分区。
      container.invalidate(settingsPageControllerProvider);
      expect(
        _payloadOf(
          container.read(settingsPageControllerProvider),
        ).activeSection,
        SettingsSection.save,
      );
    });

    test('切换分组并写入设置后，状态与配置同步更新', () async {
      final _MemoryConfigRepository repository = _MemoryConfigRepository(
        ConfigDefaults.current,
      );
      final ProviderContainer container = ProviderContainer(
        overrides: _settingsOverrides(repository),
      );
      addTearDown(container.dispose);

      final SettingsPageController controller = container.read(
        settingsPageControllerProvider.notifier,
      );
      controller.setActiveSection(SettingsSection.search);
      await controller.updateSearchSources(<String>['QM', 'NE']);

      final SettingsPagePayload payload = _payloadOf(
        container.read(settingsPageControllerProvider),
      );
      expect(payload.activeSection, SettingsSection.search);
      expect(payload.config.search.sources, <String>['QM', 'NE']);
    });

    test('翻译字段可见性会随翻译源切换', () async {
      final _MemoryConfigRepository repository = _MemoryConfigRepository(
        ConfigDefaults.current,
      );
      final ProviderContainer container = ProviderContainer(
        overrides: _settingsOverrides(repository),
      );
      addTearDown(container.dispose);

      final SettingsPageController controller = container.read(
        settingsPageControllerProvider.notifier,
      );
      await controller.updateTranslateSource(TranslateSource.openai);

      final SettingsPagePayload payload = _payloadOf(
        container.read(settingsPageControllerProvider),
      );
      expect(
        payload.visibleTranslateFields,
        contains(SettingsTranslateField.openAiBaseUrl),
      );
      expect(
        payload.visibleTranslateFields,
        contains(SettingsTranslateField.openAiApiKey),
      );
    });

    test('OpenAI 预设会同步填充官方 Base URL 且不覆盖模型', () async {
      final _MemoryConfigRepository repository = _MemoryConfigRepository(
        _configWithOpenAi(
          profile: OpenAiProfile.custom,
          baseUrl: 'https://custom.example/v1',
          model: 'user-model',
        ),
      );
      final ProviderContainer container = ProviderContainer(
        overrides: _settingsOverrides(repository),
      );
      addTearDown(container.dispose);

      final SettingsPageController controller = container.read(
        settingsPageControllerProvider.notifier,
      );
      await controller.updateOpenAiProfile(OpenAiProfile.deepSeek);
      SettingsPagePayload payload = _payloadOf(
        container.read(settingsPageControllerProvider),
      );
      expect(payload.config.translate.openAi.profile, OpenAiProfile.deepSeek);
      expect(
        payload.config.translate.openAi.baseUrl,
        'https://api.deepseek.com',
      );
      expect(payload.config.translate.openAi.model, 'user-model');

      await controller.updateOpenAiProfile(OpenAiProfile.kimi);
      payload = _payloadOf(container.read(settingsPageControllerProvider));
      expect(payload.config.translate.openAi.profile, OpenAiProfile.kimi);
      expect(
        payload.config.translate.openAi.baseUrl,
        'https://api.moonshot.cn/v1',
      );
      expect(payload.config.translate.openAi.model, 'user-model');

      await controller.updateOpenAiBaseUrl('https://gateway.example/v1');
      await controller.updateOpenAiProfile(OpenAiProfile.custom);
      payload = _payloadOf(container.read(settingsPageControllerProvider));
      expect(payload.config.translate.openAi.profile, OpenAiProfile.custom);
      expect(
        payload.config.translate.openAi.baseUrl,
        'https://gateway.example/v1',
      );
      expect(payload.config.translate.openAi.model, 'user-model');
    });

    test('桌面歌词颜色修改会写入配置', () async {
      final _MemoryConfigRepository repository = _MemoryConfigRepository(
        ConfigDefaults.current,
      );
      final ProviderContainer container = ProviderContainer(
        overrides: _settingsOverrides(repository),
      );
      addTearDown(container.dispose);

      final SettingsPageController controller = container.read(
        settingsPageControllerProvider.notifier,
      );
      await controller.updateDesktopPlayedColors(<List<int>>[
        <int>[1, 2, 3],
        <int>[4, 5, 6],
      ]);
      await controller.updateDesktopUnplayedColors(<List<int>>[
        <int>[7, 8, 9],
      ]);

      final SettingsPagePayload payload = _payloadOf(
        container.read(settingsPageControllerProvider),
      );
      expect(
        payload.config.desktop.playedColors
            .map((RgbColor color) => color.toTuple())
            .toList(growable: false),
        <List<int>>[
          <int>[1, 2, 3],
          <int>[4, 5, 6],
        ],
      );
      expect(
        payload.config.desktop.unplayedColors
            .map((RgbColor color) => color.toTuple())
            .toList(growable: false),
        <List<int>>[
          <int>[7, 8, 9],
        ],
      );
    });

    test('打开歌词关联管理器会调用注入的 app 导航能力', () async {
      final _MemoryConfigRepository repository = _MemoryConfigRepository(
        ConfigDefaults.current,
      );
      bool opened = false;
      final ProviderContainer container = ProviderContainer(
        overrides: _settingsOverrides(
          repository,
          openAssociationManager: () async {
            opened = true;
          },
        ),
      );
      addTearDown(container.dispose);

      await container
          .read(settingsPageControllerProvider.notifier)
          .openAssociationManager();

      expect(opened, isTrue);
      expect(
        container.read(settingsPageControllerProvider).action.message,
        SettingsNoticeCode.associationManagerOpened.name,
      );
    });

    test('界面语言切换后配置同步更新', () async {
      final _MemoryConfigRepository repository = _MemoryConfigRepository(
        ConfigDefaults.current,
      );
      final ProviderContainer container = ProviderContainer(
        overrides: _settingsOverrides(repository),
      );
      addTearDown(container.dispose);

      final SettingsPageController controller = container.read(
        settingsPageControllerProvider.notifier,
      );
      await controller.updateAppLanguage(AppLanguage.en);
      SettingsPagePayload payload = _payloadOf(
        container.read(settingsPageControllerProvider),
      );
      expect(payload.config.app.language, AppLanguage.en);

      await controller.updateAppLanguage(AppLanguage.zhHans);
      payload = _payloadOf(container.read(settingsPageControllerProvider));
      expect(payload.config.app.language, AppLanguage.zhHans);
    });

    test('选择默认保存目录会通过依赖回调写入配置', () async {
      final _MemoryConfigRepository repository = _MemoryConfigRepository(
        ConfigDefaults.current,
      );
      final ProviderContainer container = ProviderContainer(
        overrides: _settingsOverrides(
          repository,
          pickDirectory: ({String? initialDirectory}) async => r'D:\Music',
        ),
      );
      addTearDown(container.dispose);

      await container
          .read(settingsPageControllerProvider.notifier)
          .pickDefaultSavePath();

      final SettingsPagePayload payload = _payloadOf(
        container.read(settingsPageControllerProvider),
      );
      expect(payload.config.storage.defaultSavePath, r'D:\Music');
      expect(
        container.read(settingsPageControllerProvider).action.message,
        SettingsNoticeCode.defaultSavePathUpdated.name,
      );
    });

    test('平台不支持选择目录时给出可解释提示且不写入配置', () async {
      final _MemoryConfigRepository repository = _MemoryConfigRepository(
        ConfigDefaults.current,
      );
      final ProviderContainer container = ProviderContainer(
        overrides: _settingsOverrides(
          repository,
          pickDirectory: ({String? initialDirectory}) async =>
              throw UnsupportedError('当前平台不支持目录选择'),
        ),
      );
      addTearDown(container.dispose);

      await container
          .read(settingsPageControllerProvider.notifier)
          .pickDefaultSavePath();

      // 安卓端 pickDirectory 会抛 UnsupportedError：此前未捕获，用户看到的是
      // "按钮点了没反应"外加一条未处理异常，这里必须转成可解释提示且不改配置。
      expect(
        container.read(settingsPageControllerProvider).action.message,
        SettingsNoticeCode.directoryPickerUnsupported.name,
      );
      final SettingsPagePayload payload = _payloadOf(
        container.read(settingsPageControllerProvider),
      );
      expect(
        payload.config.storage.defaultSavePath,
        ConfigDefaults.current.storage.defaultSavePath,
      );
    });

    test('保存目录选择器失败会显示授权失败提示并记录诊断', () async {
      final _MemoryConfigRepository repository = _MemoryConfigRepository(
        ConfigDefaults.current,
      );
      final diagnostics = <_DiagnosticRecord>[];
      final ProviderContainer container = ProviderContainer(
        overrides: _settingsOverrides(
          repository,
          diagnostics: diagnostics,
          pickDirectory: ({String? initialDirectory}) async {
            throw StateError('bookmark unavailable');
          },
        ),
      );
      addTearDown(container.dispose);

      await container
          .read(settingsPageControllerProvider.notifier)
          .pickDefaultSavePath();

      expect(
        container.read(settingsPageControllerProvider).action.message,
        SettingsNoticeCode.defaultSaveRootAuthorizationFailed.name,
      );
      expect(
        _payloadOf(
          container.read(settingsPageControllerProvider),
        ).config.storage.defaultSavePath,
        ConfigDefaults.current.storage.defaultSavePath,
      );
      expect(repository.updateCount, 0);
      expect(diagnostics, hasLength(1));
      expect(diagnostics.single.action, 'pickDefaultSavePath');
      expect(diagnostics.single.error, isA<StateError>());
    });

    test('连续设置写入会串行执行并以最后一次提交为准', () async {
      final Completer<void> firstWrite = Completer<void>();
      final Completer<void> secondWrite = Completer<void>();
      final _MemoryConfigRepository repository = _MemoryConfigRepository(
        ConfigDefaults.current,
        updateBarriers: <Completer<void>>[firstWrite, secondWrite],
      );
      final ProviderContainer container = ProviderContainer(
        overrides: _settingsOverrides(repository),
      );
      addTearDown(container.dispose);
      final SettingsPageController controller = container.read(
        settingsPageControllerProvider.notifier,
      );

      final Future<void> first = controller.updateDefaultSavePath(r'D:\old');
      await Future<void>.delayed(Duration.zero);
      final Future<void> second = controller.updateDefaultSavePath(r'D:\new');
      await Future<void>.delayed(Duration.zero);

      expect(repository.updateCount, 1);
      firstWrite.complete();
      await Future<void>.delayed(Duration.zero);
      expect(repository.updateCount, 2);
      secondWrite.complete();
      await Future.wait(<Future<void>>[first, second]);

      final SettingsPagePayload payload = _payloadOf(
        container.read(settingsPageControllerProvider),
      );
      expect(payload.config.storage.defaultSavePath, r'D:\new');
      expect(
        container.read(settingsPageControllerProvider).action.message,
        SettingsNoticeCode.defaultSavePathUpdated.name,
      );
    });

    test('恢复单个分组只写回该分组默认值', () async {
      final _MemoryConfigRepository repository = _MemoryConfigRepository(
        _configWithOpenAi(
          profile: OpenAiProfile.deepSeek,
          baseUrl: 'https://api.deepseek.com',
          model: 'user-model',
        ),
      );
      final ProviderContainer container = ProviderContainer(
        overrides: _settingsOverrides(repository),
      );
      addTearDown(container.dispose);

      await container
          .read(settingsPageControllerProvider.notifier)
          .restoreSectionDefaults(SettingsSection.translate);

      final SettingsPagePayload payload = _payloadOf(
        container.read(settingsPageControllerProvider),
      );
      expect(
        payload.config.translate.source,
        ConfigDefaults.current.translate.source,
      );
      expect(
        payload.config.translate.openAi.profile,
        ConfigDefaults.current.translate.openAi.profile,
      );
      expect(payload.config.translate.openAi.model, isNot('user-model'));
      expect(
        payload.config.search.sources,
        ConfigDefaults.current.search.sources,
      );
    });

    test('恢复桌面歌词分组会同步恢复颜色配置', () async {
      final _MemoryConfigRepository repository = _MemoryConfigRepository(
        ConfigDefaults.current,
      );
      final ProviderContainer container = ProviderContainer(
        overrides: _settingsOverrides(repository),
      );
      addTearDown(container.dispose);
      final SettingsPageController controller = container.read(
        settingsPageControllerProvider.notifier,
      );

      await controller.updateDesktopPlayedColors(<List<int>>[
        <int>[1, 2, 3],
      ]);
      await controller.updateDesktopUnplayedColors(<List<int>>[
        <int>[4, 5, 6],
      ]);
      await controller.updateDesktopFontSize(66);
      await controller.restoreSectionDefaults(SettingsSection.desktopLyrics);

      final SettingsPagePayload payload = _payloadOf(
        container.read(settingsPageControllerProvider),
      );
      expect(
        payload.config.desktop.playedColors
            .map((RgbColor color) => color.toTuple())
            .toList(growable: false),
        ConfigDefaults.current.desktop.playedColors
            .map((RgbColor color) => color.toTuple())
            .toList(growable: false),
      );
      expect(
        payload.config.desktop.unplayedColors
            .map((RgbColor color) => color.toTuple())
            .toList(growable: false),
        ConfigDefaults.current.desktop.unplayedColors
            .map((RgbColor color) => color.toTuple())
            .toList(growable: false),
      );
      expect(
        payload.config.desktop.fontSize,
        ConfigDefaults.current.desktop.fontSize,
      );
      expect(
        container.read(settingsPageControllerProvider).action.message,
        SettingsNoticeCode.sectionDefaultsRestored.name,
      );
    });

    test('恢复工具分组不会执行无意义配置写入', () async {
      final _MemoryConfigRepository repository = _MemoryConfigRepository(
        ConfigDefaults.current,
      );
      final ProviderContainer container = ProviderContainer(
        overrides: _settingsOverrides(repository),
      );
      addTearDown(container.dispose);

      await container
          .read(settingsPageControllerProvider.notifier)
          .restoreSectionDefaults(SettingsSection.tools);

      expect(repository.updateCount, 0);
      expect(
        container.read(settingsPageControllerProvider).action.message,
        SettingsNoticeCode.sectionNoRestorableConfig.name,
      );
    });

    test('打开日志目录失败会保留稳定失败提示码', () async {
      final _MemoryConfigRepository repository = _MemoryConfigRepository(
        ConfigDefaults.current,
      );
      final List<_DiagnosticRecord> diagnostics = <_DiagnosticRecord>[];
      final ProviderContainer container = ProviderContainer(
        overrides: _settingsOverrides(
          repository,
          diagnostics: diagnostics,
          openLogDirectory: () async {
            throw StateError('open failed');
          },
        ),
      );
      addTearDown(container.dispose);

      await container
          .read(settingsPageControllerProvider.notifier)
          .openLogDirectory();

      expect(
        container.read(settingsPageControllerProvider).action.message,
        SettingsNoticeCode.logDirectoryOpenFailed.name,
      );
      expect(diagnostics, hasLength(1));
      expect(diagnostics.single.action, 'openLogDirectory');
      expect(diagnostics.single.error, isA<StateError>());
    });

    test('清缓存失败会保留稳定失败提示码', () async {
      final _MemoryConfigRepository repository = _MemoryConfigRepository(
        ConfigDefaults.current,
      );
      final List<_DiagnosticRecord> diagnostics = <_DiagnosticRecord>[];
      final ProviderContainer container = ProviderContainer(
        overrides: _settingsOverrides(
          repository,
          diagnostics: diagnostics,
          clearCache: () async {
            throw StateError('clear failed');
          },
        ),
      );
      addTearDown(container.dispose);

      await container
          .read(settingsPageControllerProvider.notifier)
          .clearCache();

      expect(
        container.read(settingsPageControllerProvider).action.message,
        SettingsNoticeCode.cacheClearFailed.name,
      );
      expect(diagnostics, hasLength(1));
      expect(diagnostics.single.action, 'clearCache');
      expect(diagnostics.single.error, isA<StateError>());
    });

    test('设置写入失败会记录 patch key 诊断并回滚页面状态', () async {
      final _MemoryConfigRepository repository = _MemoryConfigRepository(
        ConfigDefaults.current,
        updateError: StateError('write failed'),
      );
      final List<_DiagnosticRecord> diagnostics = <_DiagnosticRecord>[];
      var cancelCount = 0;
      final ProviderContainer container = ProviderContainer(
        overrides: _settingsOverrides(
          repository,
          diagnostics: diagnostics,
          cancelPreparedSaveRootAccess: () async {
            cancelCount += 1;
          },
        ),
      );
      addTearDown(container.dispose);

      await container
          .read(settingsPageControllerProvider.notifier)
          .updateDefaultSavePath(r'D:\broken');

      final SettingsPagePayload payload = _payloadOf(
        container.read(settingsPageControllerProvider),
      );
      expect(
        container.read(settingsPageControllerProvider).action.message,
        SettingsNoticeCode.configWriteFailed.name,
      );
      expect(
        payload.config.storage.defaultSavePath,
        ConfigDefaults.current.storage.defaultSavePath,
      );
      expect(diagnostics, hasLength(1));
      expect(diagnostics.single.action, 'updateConfig');
      expect(diagnostics.single.fields['patchKeys'], <String>[
        ConfigKey.storageDefaultSavePath,
      ]);
      expect(cancelCount, 1);
    });

    test('默认保存目录授权成功后提交路径并清除重新授权状态', () async {
      final _MemoryConfigRepository repository = _MemoryConfigRepository(
        ConfigDefaults.current,
      );
      String? activatedPath;
      final ProviderContainer container = ProviderContainer(
        overrides: _settingsOverrides(
          repository,
          defaultSaveRootAuthorizationRequired: true,
          activateSaveRootAccess: (String path) async {
            activatedPath = path;
            return true;
          },
        ),
      );
      addTearDown(container.dispose);
      final controller = container.read(
        settingsPageControllerProvider.notifier,
      );

      expect(
        _payloadOf(
          container.read(settingsPageControllerProvider),
        ).defaultSaveRootAuthorizationRequired,
        isTrue,
      );
      await controller.updateDefaultSavePath('/fixtures/Music');

      final state = container.read(settingsPageControllerProvider);
      final payload = _payloadOf(state);
      expect(activatedPath, '/fixtures/Music');
      expect(payload.config.storage.defaultSavePath, '/fixtures/Music');
      expect(payload.defaultSaveRootAuthorizationRequired, isFalse);
      expect(
        state.action.message,
        SettingsNoticeCode.defaultSavePathUpdated.name,
      );
    });

    test('默认保存目录授权失败会撤销暂存授权并回滚配置', () async {
      final _MemoryConfigRepository repository = _MemoryConfigRepository(
        ConfigDefaults.current,
      );
      var cancelCount = 0;
      final ProviderContainer container = ProviderContainer(
        overrides: _settingsOverrides(
          repository,
          activateSaveRootAccess: (_) async => false,
          cancelPreparedSaveRootAccess: () async {
            cancelCount += 1;
          },
        ),
      );
      addTearDown(container.dispose);

      await container
          .read(settingsPageControllerProvider.notifier)
          .updateDefaultSavePath('/fixtures/Unavailable');

      final state = container.read(settingsPageControllerProvider);
      final payload = _payloadOf(state);
      expect(repository.updateCount, 2);
      expect(
        repository.current.storage.defaultSavePath,
        ConfigDefaults.current.storage.defaultSavePath,
      );
      expect(
        payload.config.storage.defaultSavePath,
        ConfigDefaults.current.storage.defaultSavePath,
      );
      expect(cancelCount, 1);
      expect(payload.defaultSaveRootAuthorizationRequired, isTrue);
      expect(
        state.action.message,
        SettingsNoticeCode.defaultSaveRootAuthorizationFailed.name,
      );
    });

    test('默认保存目录选择与配置提交串行，后选授权不覆盖前一提交', () async {
      final Completer<void> firstWrite = Completer<void>();
      final _MemoryConfigRepository repository = _MemoryConfigRepository(
        ConfigDefaults.current,
        updateBarriers: <Completer<void>>[firstWrite],
      );
      var pickerCalls = 0;
      final activatedPaths = <String>[];
      final ProviderContainer container = ProviderContainer(
        overrides: _settingsOverrides(
          repository,
          pickDirectory: ({String? initialDirectory}) async {
            pickerCalls += 1;
            return '/fixtures/second';
          },
          activateSaveRootAccess: (String path) async {
            activatedPaths.add(path);
            return true;
          },
        ),
      );
      addTearDown(container.dispose);
      final controller = container.read(
        settingsPageControllerProvider.notifier,
      );

      final first = controller.updateDefaultSavePath('/fixtures/first');
      await Future<void>.delayed(Duration.zero);
      final second = controller.pickDefaultSavePath();
      await Future<void>.delayed(Duration.zero);
      expect(pickerCalls, 0);

      firstWrite.complete();
      await first;
      await second;

      expect(pickerCalls, 1);
      expect(repository.updateCount, 2);
      expect(activatedPaths, <String>['/fixtures/first', '/fixtures/second']);
      expect(repository.current.storage.defaultSavePath, '/fixtures/second');
    });
  });
}

List<Override> _settingsOverrides(
  _MemoryConfigRepository repository, {
  AndroidSafTreePort? treePort,
  AndroidSafTreeOperations? treeOperations,
  AppCapability? capability,
  SettingsDirectoryPicker? pickDirectory,
  bool defaultSaveRootAuthorizationRequired = false,
  SettingsSaveRootAccessActivator? activateSaveRootAccess,
  SettingsSaveRootAccessCanceller? cancelPreparedSaveRootAccess,
  Future<void> Function()? openAssociationManager,
  Future<void> Function()? openLogDirectory,
  Future<void> Function()? clearCache,
  List<_DiagnosticRecord>? diagnostics,
}) {
  return <Override>[
    settingsPageDependenciesProvider.overrideWithValue(
      SettingsPageDependencies(
        androidSafTreePort: treePort,
        androidSafTreeOperations: treeOperations,
        config: repository.current,
        capability: capability ?? _desktopCapability(),
        updateConfig: repository.update,
        pickDirectory:
            pickDirectory ?? ({String? initialDirectory}) async => null,
        defaultSaveRootAuthorizationRequired:
            defaultSaveRootAuthorizationRequired,
        activateSaveRootAccess:
            activateSaveRootAccess ?? (String _) async => true,
        cancelPreparedSaveRootAccess:
            cancelPreparedSaveRootAccess ?? () async {},
        openAssociationManager: openAssociationManager ?? () async {},
        openLogDirectory: openLogDirectory ?? () async {},
        clearCache: clearCache ?? () async {},
        logFailure:
            ({
              required String action,
              required Object error,
              required StackTrace stackTrace,
              required Map<String, Object?> fields,
            }) {
              diagnostics?.add(
                _DiagnosticRecord(
                  action: action,
                  error: error,
                  stackTrace: stackTrace,
                  fields: fields,
                ),
              );
            },
      ),
    ),
  ];
}

SettingsPagePayload _payloadOf(PageViewState<SettingsPagePayload> state) {
  final Object view = state.view;
  if (view is AsyncSuccess<SettingsPagePayload>) {
    return view.data;
  }
  if (view is AsyncPartial<SettingsPagePayload>) {
    return view.data;
  }
  throw StateError('unexpected view state: $view');
}

class _MemoryConfigRepository implements ConfigRepository {
  _MemoryConfigRepository(
    this._current, {
    List<Completer<void>>? updateBarriers,
    this.updateError,
  }) : _updateBarriers = updateBarriers ?? <Completer<void>>[];

  final StreamController<AppConfig> _controller =
      StreamController<AppConfig>.broadcast();
  AppConfig _current;
  int updateCount = 0;
  final List<Completer<void>> _updateBarriers;
  final Object? updateError;

  @override
  AppConfig get current => _current;

  @override
  Future<AppConfig> load() async => _current;

  @override
  Future<AppConfig> refreshFromStorage() async => _current;

  @override
  Future<AppConfig> update(Map<String, Object?> patch) async {
    updateCount += 1;
    if (_updateBarriers.isNotEmpty) {
      await _updateBarriers.removeAt(0).future;
    }
    final Object? error = updateError;
    if (error != null) {
      throw error;
    }
    final DefaultConfigRepository repository = DefaultConfigRepository(
      storage: InMemoryConfigStorage(ConfigDefaults.flattenRequired(_current)),
    );
    await repository.load();
    _current = await repository.update(patch);
    _controller.add(_current);
    return _current;
  }

  @override
  Stream<AppConfig> watch({bool emitCurrent = true}) async* {
    if (emitCurrent) {
      yield _current;
    }
    yield* _controller.stream;
  }
}

class _DiagnosticRecord {
  const _DiagnosticRecord({
    required this.action,
    required this.error,
    required this.stackTrace,
    required this.fields,
  });

  final String action;
  final Object error;
  final StackTrace stackTrace;
  final Map<String, Object?> fields;
}

AppCapability _desktopCapability() {
  return const AppCapability(
    multiWindow: true,
    desktopPanelDetached: true,
    desktopPanelEmbedded: true,
    systemTray: true,
    globalHotkey: true,
    audioTagWrite: true,
    directoryRecursiveScan: true,
    androidSafTreeAccess: false,
    androidCueTrackResolve: false,
    webFileSystemAccess: false,
    webTaglibWasmReady: false,
  );
}

AppCapability _mobileCapability() {
  return const AppCapability(
    multiWindow: false,
    desktopPanelDetached: false,
    desktopPanelEmbedded: false,
    systemTray: false,
    globalHotkey: false,
    audioTagWrite: true,
    directoryRecursiveScan: true,
    androidSafTreeAccess: true,
    androidCueTrackResolve: true,
    webFileSystemAccess: false,
    webTaglibWasmReady: false,
  );
}

AppConfig _configWithOpenAi({
  required OpenAiProfile profile,
  required String baseUrl,
  required String model,
}) {
  final AppConfig base = ConfigDefaults.current;
  return AppConfig(
    schemaVersion: base.schemaVersion,
    search: base.search,
    lyrics: base.lyrics,
    match: base.match,
    translate: TranslateConfig(
      source: TranslateSource.openai,
      targetLang: base.translate.targetLang,
      openAi: OpenAiConfig(
        profile: profile,
        baseUrl: baseUrl,
        apiKey: 'sk-test',
        model: model,
      ),
    ),
    desktop: base.desktop,
    app: base.app,
    storage: base.storage,
    legacyExtras: base.legacyExtras,
  );
}
