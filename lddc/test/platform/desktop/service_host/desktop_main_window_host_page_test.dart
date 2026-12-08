// ignore_for_file: deprecated_member_use

import 'dart:async';
import 'dart:ui' show AppExitResponse, AppExitType;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lddc_lyrics_core/lddc_lyrics_core.dart';
import 'package:lddc/src/core/i18n/i18n.dart';
import 'package:lddc/src/core/i18n/l10n/app_localizations.dart';
import 'package:lddc/src/platform/desktop/service_host/desktop_exit_guard.dart';
import 'package:lddc/src/platform/desktop/service_host/desktop_floating_effect_executor.dart';
import 'package:lddc/src/platform/desktop/service_host/desktop_main_window_host_page.dart';
import 'package:lddc/src/platform/desktop/service_host/desktop_panel_effect_executor.dart';
import 'package:lddc/src/platform/desktop/service_host/desktop_selector_effect_executor.dart';
import 'package:lddc/src/platform/desktop/service_host/desktop_service_bootstrap.dart';
import 'package:lddc/src/platform/desktop/service_host/desktop_service_coordinator.dart';
import 'package:lddc/src/platform/desktop/service_host/desktop_session_reducer.dart';
import 'package:lddc/src/platform/desktop/service_host/desktop_session_state.dart';
import 'package:lddc/src/platform/desktop/service_host/desktop_tray_port.dart';
import 'package:lddc_desktop_lyrics/lddc_desktop_lyrics.dart';
import 'package:lddc/src/platform/desktop/window/desktop_window_providers.dart';
import 'package:window_manager/window_manager.dart'
    show
        EventRequest,
        ListenerId,
        Window,
        WindowCloseRequestedEvent,
        WindowEvent;

import '../../../support/desktop_service_test_support.dart';

void main() {
  final _ExitRecordingTestBinding binding = _ExitRecordingTestBinding();

  group('DesktopMainWindowHostPage', () {
    tearDown(() async {
      await windowManager.setPreventClose(false);
      windowManager.debugBindWindow(null);
    });

    testWidgets('关闭主窗口时若仍有实例则只隐藏不退出', (WidgetTester tester) async {
      final List<String> calls = _bindFakeWindow().calls;
      final DesktopExitGuardController exitGuard = DesktopExitGuardController();
      final DesktopServiceCoordinator coordinator = _buildCoordinator(
        exitGuard: exitGuard,
      );
      coordinator.upsertSession(_session(instanceId: 1));
      final _FakeBootstrap bootstrap = _FakeBootstrap();
      final _FakeTrayPortFactory trayFactory = _FakeTrayPortFactory();
      addTearDown(coordinator.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            desktopExitGuardProvider.overrideWithValue(exitGuard),
            desktopServiceCoordinatorProvider.overrideWithValue(coordinator),
            desktopServiceBootstrapProvider.overrideWithValue(bootstrap),
            desktopTrayPortFactoryProvider.overrideWithValue(trayFactory.call),
          ],
          child: _localizedHostApp(),
        ),
      );
      await tester.pump();
      await tester.pump();

      final dynamic state = tester.state(
        find.byType(DesktopMainWindowHostPage),
      );
      await state.onWindowClose();
      await tester.pump();

      expect(calls, contains('hide'));
      expect(calls, isNot(contains('close')));
      expect(trayFactory.createdPorts, hasLength(1));
      expect(trayFactory.lastPort.initializeCalls, 1);
    });

    testWidgets('主窗口已隐藏时，最后一个实例退出会触发整程序退出', (WidgetTester tester) async {
      final List<String> calls = _bindFakeWindow().calls;
      final DesktopExitGuardController exitGuard = DesktopExitGuardController();
      final DesktopServiceCoordinator coordinator = _buildCoordinator(
        exitGuard: exitGuard,
      );
      coordinator.upsertSession(_session(instanceId: 2));
      final _FakeBootstrap bootstrap = _FakeBootstrap();
      final _FakeTrayPortFactory trayFactory = _FakeTrayPortFactory();
      addTearDown(coordinator.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            desktopExitGuardProvider.overrideWithValue(exitGuard),
            desktopServiceCoordinatorProvider.overrideWithValue(coordinator),
            desktopServiceBootstrapProvider.overrideWithValue(bootstrap),
            desktopTrayPortFactoryProvider.overrideWithValue(trayFactory.call),
          ],
          child: _localizedHostApp(),
        ),
      );
      await tester.pump();
      await tester.pump();

      final dynamic state = tester.state(
        find.byType(DesktopMainWindowHostPage),
      );
      await state.onWindowClose();
      await tester.pump();
      calls.clear();

      await coordinator.removeSession(2);
      await tester.pump();
      await tester.pump();

      expect(await windowManager.isPreventClose(), isFalse);
      expect(bootstrap.disposeCalls, 1);
      expect(calls, contains('close'));
      expect(trayFactory.createdPorts, hasLength(1));
      expect(trayFactory.lastPort.initializeCalls, 1);
      expect(trayFactory.lastPort.disposeCalls, 1);
    });

    testWidgets('macOS 最后一个实例退出时，先释放 IPC 再请求系统结束进程', (
      WidgetTester tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final List<String> calls = _bindFakeWindow().calls;
      final DesktopExitGuardController exitGuard = DesktopExitGuardController();
      final DesktopServiceCoordinator coordinator = _buildCoordinator(
        exitGuard: exitGuard,
      );
      coordinator.upsertSession(_session(instanceId: 2));
      final _FakeBootstrap bootstrap = _FakeBootstrap(shouldStartHidden: true);
      final _FakeTrayPortFactory trayFactory = _FakeTrayPortFactory();
      final List<AppExitType> exitRequests = <AppExitType>[];
      binding.recordExitRequest = (AppExitType type) {
        expect(bootstrap.disposeCalls, 1);
        exitRequests.add(type);
      };
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        binding.recordExitRequest = null;
      });
      addTearDown(coordinator.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            desktopExitGuardProvider.overrideWithValue(exitGuard),
            desktopServiceCoordinatorProvider.overrideWithValue(coordinator),
            desktopServiceBootstrapProvider.overrideWithValue(bootstrap),
            desktopTrayPortFactoryProvider.overrideWithValue(trayFactory.call),
          ],
          child: _localizedHostApp(),
        ),
      );
      await tester.pump();
      await coordinator.removeSession(2);
      await tester.pump();

      expect(exitRequests, <AppExitType>[AppExitType.required]);
      expect(calls, isNot(contains('close')));
    });

    testWidgets('最后一个实例退出时会等待浮窗销毁完成后再关闭主窗口', (WidgetTester tester) async {
      final List<String> calls = _bindFakeWindow().calls;
      final DesktopExitGuardController exitGuard = DesktopExitGuardController();
      final _DelayedDestroyFloatingHost floatingHost =
          _DelayedDestroyFloatingHost();
      final DesktopServiceCoordinator coordinator = _buildCoordinator(
        exitGuard: exitGuard,
        backend: DesktopWindowBackendPorts(
          floatingHost: floatingHost,
          selectorHost: const DesktopNoopSelectorWindowHost(),
          panelHost: const DesktopNoopPanelWindowHost(),
        ),
      );
      coordinator.upsertSession(_session(instanceId: 5));
      final _FakeBootstrap bootstrap = _FakeBootstrap();
      final _FakeTrayPortFactory trayFactory = _FakeTrayPortFactory();
      addTearDown(coordinator.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            desktopExitGuardProvider.overrideWithValue(exitGuard),
            desktopServiceCoordinatorProvider.overrideWithValue(coordinator),
            desktopServiceBootstrapProvider.overrideWithValue(bootstrap),
            desktopTrayPortFactoryProvider.overrideWithValue(trayFactory.call),
          ],
          child: _localizedHostApp(),
        ),
      );
      await tester.pump();
      await tester.pump();

      final dynamic state = tester.state(
        find.byType(DesktopMainWindowHostPage),
      );
      await state.onWindowClose();
      await tester.pump();
      calls.clear();

      bool removeFinished = false;
      final Future<void> removeFuture = coordinator.removeSession(5).then((_) {
        removeFinished = true;
      });

      await tester.pump();
      await waitForCondition(() => floatingHost.destroyCalls.contains(5));
      await tester.pump();

      expect(removeFinished, isFalse);
      expect(calls, isNot(contains('close')));

      floatingHost.completeDestroy(instanceId: 5);
      await removeFuture;
      await tester.pump();
      await tester.pump();

      expect(removeFinished, isTrue);
      expect(bootstrap.disposeCalls, 1);
      expect(calls, contains('close'));
      expect(trayFactory.lastPort.disposeCalls, 1);
    });

    testWidgets('无实例启动时不会初始化 tray，收到首个实例后才创建', (WidgetTester tester) async {
      _bindFakeWindow();
      final DesktopExitGuardController exitGuard = DesktopExitGuardController();
      final DesktopServiceCoordinator coordinator = _buildCoordinator(
        exitGuard: exitGuard,
      );
      final _FakeBootstrap bootstrap = _FakeBootstrap();
      final _FakeTrayPortFactory trayFactory = _FakeTrayPortFactory();
      addTearDown(coordinator.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            desktopExitGuardProvider.overrideWithValue(exitGuard),
            desktopServiceCoordinatorProvider.overrideWithValue(coordinator),
            desktopServiceBootstrapProvider.overrideWithValue(bootstrap),
            desktopTrayPortFactoryProvider.overrideWithValue(trayFactory.call),
          ],
          child: _localizedHostApp(),
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(trayFactory.createdPorts, isEmpty);

      coordinator.upsertSession(_session(instanceId: 3));
      await tester.pump();
      await tester.pump();

      expect(trayFactory.createdPorts, hasLength(1));
      expect(trayFactory.lastPort.initializeCalls, 1);

      await coordinator.removeSession(3);
      await tester.pump();
      await tester.pump();

      expect(trayFactory.lastPort.disposeCalls, 1);
    });

    testWidgets('非 primary 主窗口不会创建 tray', (WidgetTester tester) async {
      _bindFakeWindow();
      final DesktopExitGuardController exitGuard = DesktopExitGuardController();
      final DesktopServiceCoordinator coordinator = _buildCoordinator(
        exitGuard: exitGuard,
      );
      coordinator.upsertSession(_session(instanceId: 4));
      final _FakeBootstrap bootstrap = _FakeBootstrap(isPrimaryInstance: false);
      final _FakeTrayPortFactory trayFactory = _FakeTrayPortFactory();
      addTearDown(coordinator.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            desktopExitGuardProvider.overrideWithValue(exitGuard),
            desktopServiceCoordinatorProvider.overrideWithValue(coordinator),
            desktopServiceBootstrapProvider.overrideWithValue(bootstrap),
            desktopTrayPortFactoryProvider.overrideWithValue(trayFactory.call),
          ],
          child: _localizedHostApp(),
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(trayFactory.createdPorts, isEmpty);
    });

    testWidgets('页面在注册 show handler 期间销毁后会清理 handler 且不启动 tray', (
      WidgetTester tester,
    ) async {
      _bindFakeWindow();
      final Completer<void> attachShowHandlerGate = Completer<void>();
      final DesktopExitGuardController exitGuard = DesktopExitGuardController();
      final DesktopServiceCoordinator coordinator = _buildCoordinator(
        exitGuard: exitGuard,
      )..upsertSession(_session(instanceId: 8));
      final _FakeBootstrap bootstrap = _FakeBootstrap(
        attachShowHandlerGate: attachShowHandlerGate.future,
      );
      final _FakeTrayPortFactory trayFactory = _FakeTrayPortFactory();
      addTearDown(coordinator.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            desktopExitGuardProvider.overrideWithValue(exitGuard),
            desktopServiceCoordinatorProvider.overrideWithValue(coordinator),
            desktopServiceBootstrapProvider.overrideWithValue(bootstrap),
            desktopTrayPortFactoryProvider.overrideWithValue(trayFactory.call),
          ],
          child: _localizedHostApp(),
        ),
      );
      await tester.pump();
      expect(bootstrap.attachShowHandlerCalls, 1);

      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      attachShowHandlerGate.complete();
      await tester.pump();
      await tester.pump();

      expect(bootstrap.attachedShowHandler, isNull);
      expect(trayFactory.createdPorts, isEmpty);
    });

    testWidgets('Windows 隐藏启动只同步隐藏状态，不额外调用 hide', (WidgetTester tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
      });
      final List<String> calls = _bindFakeWindow().calls;
      final DesktopWindowLifecycleRegistryController lifecycleRegistry =
          DesktopWindowLifecycleRegistryController.instance;
      lifecycleRegistry.debugResetForTests();
      final DesktopExitGuardController exitGuard = DesktopExitGuardController(
        lifecycleRegistry: lifecycleRegistry,
      );
      final DesktopServiceCoordinator coordinator = _buildCoordinator(
        exitGuard: exitGuard,
      );
      final _FakeBootstrap bootstrap = _FakeBootstrap(shouldStartHidden: true);
      final _FakeTrayPortFactory trayFactory = _FakeTrayPortFactory();
      addTearDown(coordinator.dispose);
      addTearDown(() {
        lifecycleRegistry.debugResetForTests();
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            desktopExitGuardProvider.overrideWithValue(exitGuard),
            desktopServiceCoordinatorProvider.overrideWithValue(coordinator),
            desktopServiceBootstrapProvider.overrideWithValue(bootstrap),
            desktopTrayPortFactoryProvider.overrideWithValue(trayFactory.call),
            desktopWindowLifecycleRegistryProvider.overrideWithValue(
              lifecycleRegistry,
            ),
          ],
          child: _localizedHostApp(),
        ),
      );
      await tester.pump();
      await tester.pump();

      final DesktopWindowRef mainRef = lifecycleRegistry.ensureMainWindow();
      final DesktopWindowLifecycleSnapshot? snapshot = lifecycleRegistry
          .snapshotForRef(mainRef);
      expect(snapshot?.observedState, DesktopWindowObservedState.ready);
      expect(snapshot?.desiredState, DesktopWindowDesiredState.hidden);
      expect(calls, isNot(contains('hide')));
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('macOS 和 Linux 隐藏启动会同步隐藏原生主窗口', (WidgetTester tester) async {
      for (final TargetPlatform platform in <TargetPlatform>[
        TargetPlatform.macOS,
        TargetPlatform.linux,
      ]) {
        debugDefaultTargetPlatformOverride = platform;
        final List<String> calls = _bindFakeWindow().calls;
        final DesktopWindowLifecycleRegistryController lifecycleRegistry =
            DesktopWindowLifecycleRegistryController.instance;
        lifecycleRegistry.debugResetForTests();
        final DesktopExitGuardController exitGuard = DesktopExitGuardController(
          lifecycleRegistry: lifecycleRegistry,
        );
        final DesktopServiceCoordinator coordinator = _buildCoordinator(
          exitGuard: exitGuard,
        );
        final _FakeBootstrap bootstrap = _FakeBootstrap(
          shouldStartHidden: true,
        );
        final _FakeTrayPortFactory trayFactory = _FakeTrayPortFactory();

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              desktopExitGuardProvider.overrideWithValue(exitGuard),
              desktopServiceCoordinatorProvider.overrideWithValue(coordinator),
              desktopServiceBootstrapProvider.overrideWithValue(bootstrap),
              desktopTrayPortFactoryProvider.overrideWithValue(
                trayFactory.call,
              ),
              desktopWindowLifecycleRegistryProvider.overrideWithValue(
                lifecycleRegistry,
              ),
            ],
            child: _localizedHostApp(),
          ),
        );
        await tester.pump();
        await tester.pump();

        expect(calls, contains('hide'), reason: '${platform.name} 必须隐藏原生窗口');
        final DesktopWindowRef mainRef = lifecycleRegistry.ensureMainWindow();
        final DesktopWindowLifecycleSnapshot? snapshot = lifecycleRegistry
            .snapshotForRef(mainRef);
        expect(snapshot?.desiredState, DesktopWindowDesiredState.hidden);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        await coordinator.dispose();
        lifecycleRegistry.debugResetForTests();
      }
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('show handler 中 window_manager 失败不会冒泡', (
      WidgetTester tester,
    ) async {
      final List<String> calls = _bindFakeWindow(failOnShow: true).calls;
      final DesktopExitGuardController exitGuard = DesktopExitGuardController();
      final DesktopServiceCoordinator coordinator = _buildCoordinator(
        exitGuard: exitGuard,
      );
      final _FakeBootstrap bootstrap = _FakeBootstrap();
      final _FakeTrayPortFactory trayFactory = _FakeTrayPortFactory();
      addTearDown(coordinator.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            desktopExitGuardProvider.overrideWithValue(exitGuard),
            desktopServiceCoordinatorProvider.overrideWithValue(coordinator),
            desktopServiceBootstrapProvider.overrideWithValue(bootstrap),
            desktopTrayPortFactoryProvider.overrideWithValue(trayFactory.call),
          ],
          child: _localizedHostApp(),
        ),
      );
      await tester.pump();
      await tester.pump();

      await bootstrap.attachedShowHandler?.call();
      await tester.pump();

      expect(calls, contains('show'));
      expect(calls, isNot(contains('focus')));
      expect(tester.takeException(), isNull);
    });
  });
}

Widget _localizedHostApp() {
  return MaterialApp(
    localizationsDelegates: appLocalizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: const DesktopMainWindowHostPage(child: SizedBox.shrink()),
  );
}

DesktopServiceCoordinator _buildCoordinator({
  required DesktopExitGuardPort exitGuard,
  DesktopWindowBackend? backend,
}) {
  final DesktopWindowBackend resolvedBackend =
      backend ??
      const DesktopWindowBackendPorts(
        floatingHost: DesktopNoopFloatingWindowHost(),
        selectorHost: DesktopNoopSelectorWindowHost(),
        panelHost: DesktopNoopPanelWindowHost(),
      );
  return DesktopServiceCoordinator(
    reducer: DesktopSessionReducer(),
    sceneStore: DesktopInMemorySceneStore(),
    floatingEffectExecutor: DesktopFloatingEffectExecutor(
      windowBackend: resolvedBackend,
    ),
    panelEffectExecutor: DesktopPanelEffectExecutor(
      windowBackend: resolvedBackend,
    ),
    selectorEffectExecutor: DesktopSelectorEffectExecutor(
      windowBackend: resolvedBackend,
    ),
    exitGuard: exitGuard,
  );
}

DesktopSessionState _session({required int instanceId}) {
  return DesktopSessionState.initial().copyWith(
    instanceId: instanceId,
    lyricsRuntime: DesktopLyricsRuntimeState(
      song: SongInfo(
        source: Source.local,
        title: 'Song',
        artist: SongArtist(<String>['Artist']),
        album: 'Album',
        durationMs: 180000,
        id: '$instanceId',
      ),
    ),
  );
}

_FakeMainWindow _bindFakeWindow({bool failOnShow = false}) {
  final _FakeMainWindow window = _FakeMainWindow(failOnShow: failOnShow);
  windowManager.debugBindWindow(window);
  return window;
}

// 新版插件的窗口操作直接通过原生对象执行，测试在这个边界替换真实 HWND。
class _FakeMainWindow implements Window {
  _FakeMainWindow({required this.failOnShow});

  final bool failOnShow;
  final List<String> calls = <String>[];
  FutureOr<void> Function(WindowEvent)? _listener;

  @override
  int get id => 4242;

  @override
  bool isVisible = false;

  @override
  bool get isMinimized => false;

  @override
  bool get isMaximized => false;

  @override
  bool get isFullScreen => false;

  @override
  void hide() {
    calls.add('hide');
    isVisible = false;
  }

  @override
  void show() {
    calls.add('show');
    if (failOnShow) {
      throw StateError('模拟窗口显示失败');
    }
    isVisible = true;
  }

  @override
  void focus() => calls.add('focus');

  @override
  bool close() {
    calls.add('close');
    _listener?.call(
      WindowCloseRequestedEvent(
        windowId: id,
        request: EventRequest.borrowed(0),
      ),
    );
    return true;
  }

  @override
  ListenerId addListener(FutureOr<void> Function(WindowEvent) callback) {
    _listener = callback;
    return 1;
  }

  @override
  bool removeListener(ListenerId listenerId) {
    _listener = null;
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ExitRecordingTestBinding extends AutomatedTestWidgetsFlutterBinding {
  void Function(AppExitType)? recordExitRequest;

  @override
  Future<AppExitResponse> exitApplication(
    AppExitType exitType, [
    int exitCode = 0,
  ]) async {
    final void Function(AppExitType)? record = recordExitRequest;
    if (record == null) {
      return super.exitApplication(exitType, exitCode);
    }
    // 截获本用例的退出请求，避免测试进程退出。
    record(exitType);
    return AppExitResponse.exit;
  }
}

class _FakeBootstrap extends DesktopServiceBootstrap {
  _FakeBootstrap({
    this.isPrimaryInstance = true,
    this.shouldStartHidden = false,
    this.attachShowHandlerGate,
  });
  final Future<void>? attachShowHandlerGate;
  Future<void> Function()? attachedShowHandler;
  int attachShowHandlerCalls = 0;
  int disposeCalls = 0;

  @override
  final bool isPrimaryInstance;

  @override
  final bool shouldStartHidden;

  @override
  Future<void> attachShowHandler(Future<void> Function() handler) async {
    attachShowHandlerCalls += 1;
    await attachShowHandlerGate;
    attachedShowHandler = handler;
  }

  @override
  void detachShowHandler() {
    attachedShowHandler = null;
  }

  @override
  Future<void> dispose() async {
    disposeCalls += 1;
  }
}

class _FakeTrayPort implements DesktopTrayPort {
  int initializeCalls = 0;
  int disposeCalls = 0;

  @override
  Future<void> dispose() async {
    disposeCalls += 1;
  }

  @override
  Future<void> initialize({required String iconAsset, String? toolTip}) async {
    initializeCalls += 1;
  }

  @override
  void setOnPrimaryAction(VoidCallback? onPrimaryAction) {}

  @override
  void setOnSecondaryAction(VoidCallback? onSecondaryAction) {}

  @override
  void setOnMenuItemSelected(ValueChanged<String>? onSelected) {}

  @override
  Future<void> showContextMenu() async {}

  @override
  Future<void> updateMenu(List<DesktopTrayMenuEntry> entries) async {}
}

class _FakeTrayPortFactory {
  final List<_FakeTrayPort> createdPorts = <_FakeTrayPort>[];

  _FakeTrayPort get lastPort => createdPorts.last;

  DesktopTrayPort call() {
    final _FakeTrayPort port = _FakeTrayPort();
    createdPorts.add(port);
    return port;
  }
}

class _DelayedDestroyFloatingHost extends DesktopNoopFloatingWindowHost {
  final List<int> destroyCalls = <int>[];
  final Map<int, Completer<void>> _destroyCompleters = <int, Completer<void>>{};

  @override
  Future<void> destroyFloatingWindow({required int instanceId}) {
    destroyCalls.add(instanceId);
    return (_destroyCompleters[instanceId] ??= Completer<void>()).future;
  }

  @override
  Future<void> applyFloatingSnapshot({
    required int instanceId,
    required DesktopFloatingWindowSnapshot snapshot,
  }) async {}

  @override
  Future<bool> flushFloatingGeometry({required int instanceId}) async => true;

  void completeDestroy({required int instanceId}) {
    final Completer<void> completer = _destroyCompleters[instanceId] ??=
        Completer<void>();
    if (!completer.isCompleted) {
      completer.complete();
    }
  }
}
