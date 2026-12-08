import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lddc/src/app/app_feature_scopes_web.dart';
import 'package:lddc/src/core/capability/capability.dart';
import 'package:lddc/src/core/i18n/i18n.dart';
import 'package:lddc/src/core/i18n/l10n/app_localizations.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('Web 未实现的页面显示明确的不可用提示', (tester) async {
    for (final page in const <Widget>[
      AppSearchPageScope(),
      AppLocalMatchPageScope(),
      AppOpenLyricsPageScope(),
      AppLibraryLinkManagerPageScope(),
      AppBatchConvertPageScope(),
    ]) {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: page,
        ),
      );
      expect(find.textContaining('不支持 Web 平台'), findsOneWidget);
    }
  });

  testWidgets(
    'Web 能力观察不冒充五平台正式能力',
    (WidgetTester _) async {
      expect(kIsWeb, isTrue, reason: '该观察用例必须由真实 Chrome runtime 执行');

      final AppCapability capability = AppCapabilityResolver.resolveCurrent();
      expect(capability.multiWindow, isFalse);
      expect(capability.systemTray, isFalse);
      expect(capability.androidSafTreeAccess, isFalse);
      expect(capability.webFileSystemAccess, isFalse);
      expect(capability.webTaglibWasmReady, isFalse);
    },
    skip: !kIsWeb,
    tags: 'web-observation',
  );
}
