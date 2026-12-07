import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lddc_desktop_lyrics/lddc_desktop_lyrics.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final DesktopEmbeddedPanelRuntime runtime =
      DesktopEmbeddedPanelRuntime.instance;
  final DesktopWindowAppConfigurationRuntime configurationRuntime =
      DesktopWindowAppConfigurationRuntime.instance;

  setUp(() async {
    await runtime.dispose();
    configurationRuntime.debugResetForTests();
  });

  tearDown(() async {
    await runtime.dispose();
    configurationRuntime.debugResetForTests();
  });

  test('Panel 内容只应用较新的配置 revision，释放时清空快照', () async {
    final _FakePanelChannel channel = _FakePanelChannel();
    await runtime.ensureInitialized(
      payload: const DesktopEmbeddedPanelLaunchPayload(
        instanceId: 1,
        panelId: 2,
        hostWindowId: 3,
        channelName: 'test-panel',
        generation: 4,
      ),
      channel: channel,
    );
    const DesktopWindowAppConfiguration latest = DesktopWindowAppConfiguration(
      revision: 8,
      localeTag: 'ja',
      themeMode: 'light',
    );

    await channel.dispatch(
      DesktopWindowMethodNames.panelApplyContent,
      DesktopWindowPayloadCodec.encodePanelContentPayload(
        DesktopPanelContentPayload(
          contentRevision: 1,
          session: DesktopPanelSessionSnapshot(appConfiguration: latest),
          sceneRef: null,
          sceneBytes: null,
        ),
      ),
    );
    await channel.dispatch(
      DesktopWindowMethodNames.panelApplyContent,
      DesktopWindowPayloadCodec.encodePanelContentPayload(
        DesktopPanelContentPayload(
          contentRevision: 2,
          session: DesktopPanelSessionSnapshot(
            appConfiguration: const DesktopWindowAppConfiguration(
              revision: 7,
              localeTag: 'en',
              themeMode: 'dark',
            ),
          ),
          sceneRef: null,
          sceneBytes: null,
        ),
      ),
    );

    expect(configurationRuntime.configuration.value, latest);
    expect(runtime.panelContent.value?.snapshot.contentRevision, 2);

    await runtime.dispose();
    expect(configurationRuntime.configuration.value, isNull);
  });
}

final class _FakePanelChannel implements EmbeddedPanelMethodChannelPort {
  EmbeddedPanelMethodCallHandler? _handler;

  @override
  Future<T?> invokeMethod<T>(String method, [Object? arguments]) async => null;

  @override
  Future<void> setMethodCallHandler(
    EmbeddedPanelMethodCallHandler? handler,
  ) async {
    _handler = handler;
  }

  Future<Object?> dispatch(String method, Object? arguments) async {
    return await _handler?.call(MethodCall(method, arguments));
  }
}
