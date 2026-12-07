import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lddc/src/app/desktop/desktop_app.dart';
import 'package:lddc/src/core/config/config.dart';
import 'package:lddc_desktop_lyrics/lddc_desktop_lyrics.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final DesktopWindowAppConfigurationRuntime configurationRuntime =
      DesktopWindowAppConfigurationRuntime.instance;

  setUp(configurationRuntime.debugResetForTests);

  tearDown(() {
    configurationRuntime.debugResetForTests();
  });

  testWidgets('轻量桌面子窗口响应宿主推送的语言和主题配置', (WidgetTester tester) async {
    await tester.pumpWidget(
      LddcLightweightDesktopSubWindowApp(
        windowLaunch: const DesktopWindowLaunchArguments.main(),
        config: ConfigDefaults.current,
      ),
    );

    MaterialApp app = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(app.locale, isNull);
    expect(app.themeMode, ThemeMode.system);

    configurationRuntime.applyIfNewer(
      const DesktopWindowAppConfiguration(
        revision: 1,
        localeTag: 'zh-Hant',
        themeMode: 'dark',
      ),
    );
    await tester.pump();

    app = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(
      app.locale,
      const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
    );
    expect(app.themeMode, ThemeMode.dark);
  });
}
