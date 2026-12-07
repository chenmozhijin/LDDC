import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:lddc/src/infra/storage/app_storage_paths_io.dart';
import 'package:path/path.dart' as p;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final expectedDocuments =
      Platform.environment['LDDC_TEST_REDIRECTED_DOCUMENTS'];
  testWidgets('F41 Windows 默认歌词目录使用真实重定向的 Documents', (tester) async {
    final profile = Platform.environment['USERPROFILE'];
    expect(profile, isNotNull);
    // 预期路径由测试启动器从 Windows 取得，并确认机器确实启用了重定向。
    final redirected = p.join(expectedDocuments!, 'Lyrics');
    final guessed = p.join(profile!, 'Documents', 'Lyrics');
    expect(p.equals(redirected, guessed), isFalse);

    final paths = AppStoragePaths();
    final resolved = await paths.resolveDefaultSaveLyricsDirectory();
    expect(p.equals(resolved.path, redirected), isTrue);
  }, skip: !Platform.isWindows || expectedDocuments == null);
}
