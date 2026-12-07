import 'dart:io';

import 'package:test/test.dart';

import '../check_modular_architecture.dart';

void main() {
  test('拒绝feature反向边与条件导入的protocol私有入口', () async {
    final root = await Directory.systemTemp.createTemp('lddc-architecture-');
    addTearDown(() => root.delete(recursive: true));
    final application = File(
      '${root.path}/lddc/lib/src/features/demo/application/a.dart',
    );
    await application.parent.create(recursive: true);
    await application.writeAsString(
      "import '../presentation/p.dart';\nimport 'package:lddc_desktop_protocol/lddc_desktop_protocol.dart' if (dart.library.io) 'package:lddc_desktop_protocol/src/private.dart';\n",
    );
    final failures = await checkModularArchitecture(
      root,
      checkPubDependencyGraph: false,
    );
    expect(failures.join('\n'), contains('application -> presentation'));
    expect(
      failures.join('\n'),
      contains('必须通过 lddc_desktop_protocol 正式 barrel'),
    );
  });
  test('移动消费者规则只检查实际的 pubspec 依赖键', () async {
    final Directory root = await Directory.systemTemp.createTemp(
      'lddc-mobile-dependencies-',
    );
    addTearDown(() => root.delete(recursive: true));
    final File pubspec = File(
      '${root.path}/examples/lyrics_consumer/pubspec.yaml',
    );
    await pubspec.parent.create(recursive: true);
    await pubspec.writeAsString('''
name: lyrics_consumer
dependencies:
  flutter:
    sdk: flutter
# lddc_desktop_lyrics: 仅在注释中提及
''');

    final List<String> commentFailures = await checkModularArchitecture(
      root,
      checkPubDependencyGraph: false,
    );
    expect(commentFailures, isEmpty);

    for (final String section in <String>['dependencies', 'dev_dependencies']) {
      await pubspec.writeAsString('''
name: lyrics_consumer
$section:
  'lddc_desktop_lyrics': ^1.0.0
''');
      final List<String> dependencyFailures = await checkModularArchitecture(
        root,
        checkPubDependencyGraph: false,
      );
      expect(dependencyFailures, contains('移动安全消费者不应依赖 lddc_desktop_lyrics'));
    }
  });
  test('AST 门禁会拒绝每类层级、包边界、src 导入与依赖环违规', () async {
    final Directory fixture = Directory('tool/test/fixtures/violations/.');

    final List<String> failures = await checkModularArchitecture(
      fixture,
      checkPubDependencyGraph: false,
    );
    final String report = failures.join('\n');

    expect(report, contains('platform -> infra'));
    expect(report, contains('infra -> platform'));
    expect(report, contains('必须通过 lddc_lyrics_runtime 正式 barrel'));
    expect(report, contains('lddc_lyrics_core 禁止依赖 dart:io'));
    expect(report, contains('lddc_lyrics_core 禁止依赖 lddc_lyrics_runtime'));
    expect(report, contains('lddc_lyrics_runtime 禁止依赖 package:flutter'));
    expect(report, contains('lddc_lyrics_flutter 禁止依赖 package:lddc/'));
    expect(
      report,
      contains('lddc_desktop_lyrics 禁止依赖 package:lddc_lyrics_runtime'),
    );
    expect(report, contains('依赖了 LDDC 应用代码'));
    expect(report, contains('源码依赖图 存在环'));
  });
}
