import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lddc/src/core/accessibility/app_action_semantics.dart';
import 'package:lddc/src/core/capability/capability.dart';
import 'package:lddc/src/core/config/config.dart';
import 'package:lddc/src/core/i18n/i18n.dart';
import 'package:lddc/src/core/i18n/l10n/app_localizations.dart';
import 'package:lddc/src/features/settings/application/settings_page_dependencies.dart';
import 'package:lddc/src/features/settings/presentation/settings_page.dart';
import 'package:lddc_lyrics_runtime/lddc_lyrics_runtime.dart';

const _uri = 'content://provider/tree/Music';
const _permission = AndroidSafPersistedTree(
  uri: _uri,
  displayName: 'Music',
  persistedTimeMs: 0,
  readable: true,
  writable: true,
);

void main() {
  testWidgets('F24刷新时可释放已显示的授权，并等待作业真实收尾', (tester) async {
    final port = _TreePort()..trees = [_permission];
    final operations = AndroidSafTreeOperations();
    addTearDown(operations.close);
    var cancelled = false;
    final operation = operations.register(
      treeUris: [_uri],
      cancel: () {
        cancelled = true;
      },
    );
    addTearDown(operation.finish);
    final dependencies = _dependencies(port, operations);
    await tester.pumpWidget(_app(dependencies));
    await tester.pumpAndSettle();
    // 切回设置时刷新可能排在扫描读请求之后。已显示的行仍应能提出撤权。
    final staleList = Completer<List<AndroidSafPersistedTree>>();
    port.nextList = staleList;
    final refresh = find.byKey(const ValueKey('settings_saf_refresh'));
    await tester.ensureVisible(refresh);
    await tester.pumpAndSettle();
    await tester.tap(refresh);
    await tester.pump();
    expect(port.lists, 2);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    final release = find.byKey(const ValueKey('settings_saf_release_$_uri'));
    await tester.ensureVisible(release);
    await tester.pump();
    final releaseSemantics = tester.widget<Semantics>(release).properties;
    expect(
      releaseSemantics.identifier,
      AppSemanticsIdentifiers.settingsSafRelease,
    );
    expect(releaseSemantics.onTap, isNotNull);
    await tester.tap(release);
    await tester.pump();
    expect(cancelled, isTrue);
    expect(port.releases, 0);
    expect(tester.widget<Semantics>(release).properties.onTap, isNull);
    expect(
      find.byKey(const ValueKey('settings_saf_releasing')),
      findsOneWidget,
    );
    operation.finish();
    await tester.pumpAndSettle();
    expect(port.releases, 1);
    expect(release, findsNothing);
    expect(find.text('没有持久保存的目录授权。'), findsOneWidget);
    expect(find.byKey(const ValueKey('settings_saf_releasing')), findsNothing);
    // 撤权前开始的刷新迟到，不能把失效授权重新放回页面。
    staleList.complete([_permission]);
    await tester.pumpAndSettle();
    expect(release, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('F24设置隐藏时不查询，进入及应用恢复时重新读取系统授权', (tester) async {
    final port = _TreePort();
    final operations = AndroidSafTreeOperations();
    addTearDown(operations.close);
    final dependencies = _dependencies(port, operations);
    await tester.pumpWidget(_app(dependencies, active: false));
    await tester.pumpAndSettle();
    expect(port.lists, 0);
    port.trees = [_permission];
    await tester.pumpWidget(_app(dependencies));
    await tester.pumpAndSettle();
    expect(port.lists, 1);
    port.trees = [];
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(port.lists, 2);
    expect(
      find.byKey(const ValueKey('settings_saf_release_$_uri')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });
}

Widget _app(SettingsPageDependencies dependencies, {bool active = true}) =>
    ProviderScope(
      overrides: [
        settingsPageDependenciesProvider.overrideWithValue(dependencies),
      ],
      child: MaterialApp(
        locale: const Locale('zh'),
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: SettingsPage(isActive: active)),
      ),
    );

SettingsPageDependencies _dependencies(
  _TreePort port,
  AndroidSafTreeOperations operations,
) => SettingsPageDependencies(
  config: ConfigDefaults.current,
  capability: const AppCapability(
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
  ),
  androidSafTreePort: port,
  androidSafTreeOperations: operations,
  updateConfig: (_) async => ConfigDefaults.current,
  pickDirectory: ({initialDirectory}) async => null,
  openAssociationManager: () async {},
  openLogDirectory: () async {},
  clearCache: () async {},
  logFailure:
      ({
        required action,
        required error,
        required stackTrace,
        required fields,
      }) {},
);

class _TreePort extends Fake implements AndroidSafTreePort {
  List<AndroidSafPersistedTree> trees = [];
  Completer<List<AndroidSafPersistedTree>>? nextList;
  int lists = 0;
  int releases = 0;
  @override
  Future<List<AndroidSafPersistedTree>> listPersistedTrees() async {
    lists++;
    final pending = nextList;
    nextList = null;
    if (pending != null) return pending.future;
    return trees;
  }

  @override
  Future<void> releaseTreePermission(String uri) async {
    releases++;
    trees = trees.where((tree) => tree.uri != uri).toList();
  }
}
