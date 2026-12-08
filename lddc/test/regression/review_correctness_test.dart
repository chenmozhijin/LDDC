import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lddc/src/shared/ui/components/desktop_page_interaction_scope.dart';
import 'package:lddc/src/core/config/config.dart';
import 'package:lddc/src/core/capability/capability.dart';
import 'package:lddc/src/core/i18n/i18n.dart';
import 'package:lddc/src/core/i18n/l10n/app_localizations.dart';
import 'package:lddc/src/features/open_lyrics/application/open_lyrics_dependencies.dart';
import 'package:lddc/src/features/open_lyrics/application/open_lyrics_page_controller.dart';
import 'package:lddc/src/features/open_lyrics/application/open_lyrics_file_reader.dart';
import 'package:lddc/src/features/open_lyrics/application/open_lyrics_input_picker.dart';
import 'package:lddc/src/features/local_match/application/local_match_page_controller.dart';
import 'package:lddc/src/features/local_match/application/local_match_page_state.dart';
import 'package:lddc/src/features/local_match/presentation/widgets/local_match_queue.dart';
import 'package:lddc/src/features/batch_convert/application/batch_convert_page_controller.dart';
import 'package:lddc/src/features/batch_convert/application/batch_convert_dependencies.dart';
import 'package:lddc/src/features/batch_convert/application/batch_convert_input_picker.dart';
import 'package:lddc_lyrics_core/lddc_lyrics_core.dart';
import 'package:lddc_lyrics_runtime/lddc_lyrics_runtime.dart';
import 'package:lddc_lyrics_flutter/lddc_lyrics_flutter.dart';

// 通过真实入口和受控异步交错验证修复后的行为，不依赖延时碰运气。
void main() {
  test('批量转换准备期再次操作只取消首个任务，不会重入', () async {
    final fileIo = _BatchIo();
    final useCase = _BatchUseCase();
    final deps = BatchConvertDependencies(
      androidSafTreeOperations: AndroidSafTreeOperations(),
      capability: _capability,
      configRepository: DefaultConfigRepository(),
      inputPicker: _BatchPicker(),
      useCase: useCase,
      androidLyricsScanUseCase: AndroidSafLyricsScanUseCase(treePort: _Tree()),
      fileIo: fileIo,
      pathOpener: _Path(),
      dragDropPort: _Drop(),
      openInOpenLyrics: (_) async {},
      confirmOverwrite: (_) async => true,
    );
    final container = ProviderContainer(
      overrides: [batchConvertDependenciesProvider.overrideWithValue(deps)],
    );
    addTearDown(container.dispose);
    final controller = container.read(
      batchConvertPageControllerProvider.notifier,
    );
    await controller.addFiles();
    final first = controller.startOrCancel();
    final second = controller.startOrCancel();
    expect(fileIo.inspections, 1);
    fileIo.gate.complete(false);
    await Future.wait([first, second]);
    expect(useCase.calls, 0);
  });

  testWidgets('文本编辑保留Delete，Ctrl+S页面命令仍可用', (tester) async {
    final text = TextEditingController(text: 'ABC');
    final focus = FocusNode();
    addTearDown(text.dispose);
    addTearDown(focus.dispose);
    var deletes = 0;
    var saves = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: DesktopPageInteractionScope(
          shortcuts: {
            const SingleActivator(LogicalKeyboardKey.delete): () => deletes++,
            const SingleActivator(LogicalKeyboardKey.keyS, control: true): () =>
                saves++,
          },
          child: Scaffold(
            body: TextField(controller: text, focusNode: focus),
          ),
        ),
      ),
    );
    focus.requestFocus();
    await tester.pump();
    text.selection = const TextSelection.collapsed(offset: 0);
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    expect(deletes, 0);
    expect(text.text, 'BC');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(saves, 1);
  });

  test('批量预检期间修改配置不能改变已冻结的导出格式', () async {
    final io = _BatchIo();
    final useCase = _BatchUseCase();
    final config = DefaultConfigRepository();
    addTearDown(config.dispose);
    final container = ProviderContainer(
      overrides: [
        batchConvertDependenciesProvider.overrideWithValue(
          BatchConvertDependencies(
            androidSafTreeOperations: AndroidSafTreeOperations(),
            capability: _capability,
            configRepository: config,
            inputPicker: _BatchPicker(),
            useCase: useCase,
            androidLyricsScanUseCase: AndroidSafLyricsScanUseCase(
              treePort: _Tree(),
            ),
            fileIo: io,
            pathOpener: _Path(),
            dragDropPort: _Drop(),
            openInOpenLyrics: (_) async {},
            confirmOverwrite: (_) async => true,
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    final controller = container.read(
      batchConvertPageControllerProvider.notifier,
    );
    await controller.addFiles();
    final format = container
        .read(batchConvertPageControllerProvider)
        .targetFormat;
    final pending = controller.startOrCancel();
    controller.updateTargetFormat(LyricsFormat.ass);
    io.gate.complete(false);
    await pending;
    expect(useCase.calls, 1);
    expect(useCase.format, format);
  });

  test('不支持扩展名恢复opening，旧失败不能污染新输入', () async {
    final reader = _Reader();
    final deps = OpenLyricsDependencies(
      configRepository: DefaultConfigRepository(),
      capability: _capability,
      lyricsApi: _Lyrics(),
      translateApi: _Translation(),
      mediaGateway: _Media(),
      inputPicker: _Picker(),
      fileReader: reader,
      dragDropPort: _Drop(),
    );
    final container = ProviderContainer(
      overrides: [openLyricsDependenciesProvider.overrideWithValue(deps)],
    );
    addTearDown(container.dispose);
    final controller = container.read(
      openLyricsPageControllerProvider.notifier,
    );
    await controller.openExternalLyricsFile('fixture.md');
    expect(container.read(openLyricsPageControllerProvider).isOpening, isFalse);
    final old = controller.openExternalLyricsFile('old.lrc');
    await controller.openExternalLyricsFile('new.lrc');
    expect(
      container.read(openLyricsPageControllerProvider).inputName,
      'new.lrc',
    );
    reader.old.completeError(const FormatException('OLD_FAILURE'));
    await old;
    expect(container.read(openLyricsPageControllerProvider).notice, isNull);
  });

  testWidgets('真实列表删除展开行后，下一首歌不继承展开状态', (tester) async {
    final controller = _QueueController();
    addTearDown(controller.closeBindings);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: LocalMatchDesktopQueueList(
            controller: controller,
            isSelectionMode: false,
          ),
        ),
      ),
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('local_match_expand_row_a')),
    );
    await tester.pump();
    final before = tester.widget<IconButton>(
      find.byKey(const ValueKey<String>('local_match_expand_row_a')),
    );
    expect((before.icon as Icon).icon, Icons.expand_less_rounded);
    controller.order.value = ['b'];
    await tester.pump();
    final after = tester.widget<IconButton>(
      find.byKey(const ValueKey<String>('local_match_expand_row_b')),
    );
    expect((after.icon as Icon).icon, Icons.expand_more_rounded);
  });
}

const _capability = AppCapability(
  multiWindow: true,
  desktopPanelDetached: false,
  desktopPanelEmbedded: false,
  systemTray: false,
  globalHotkey: false,
  audioTagWrite: false,
  directoryRecursiveScan: true,
  androidSafTreeAccess: false,
  androidCueTrackResolve: false,
  webFileSystemAccess: false,
  webTaglibWasmReady: false,
);

class _Reader implements OpenLyricsFileReader {
  final old = Completer<Uint8List>();
  @override
  Future<Uint8List> readLocalPath(String path) async => path == 'old.lrc'
      ? old.future
      : Uint8List.fromList('[00:01.00]hello'.codeUnits);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Lyrics implements LyricsClient {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Translation implements TranslationClient {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Media implements LocalMatchMediaGateway {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Picker implements OpenLyricsInputPicker {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Drop implements DragDropPort {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Path implements AppPathOpener {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Local implements LyricsLocalSourceProvider {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _BatchPicker implements BatchConvertInputPicker {
  @override
  Future<List<PickedFileHandle>> pickLyricsFiles({
    String? initialDirectory,
  }) async => [
    const PickedFileHandle(name: 'fixture.qrc', path: 'fixture.qrc'),
  ];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _BatchUseCase extends BatchConvertUseCase {
  _BatchUseCase() : super(localProvider: _Local());
  var calls = 0;
  LyricsFormat? format;
  @override
  Future<BatchConvertResult> run({
    required List<BatchConvertItem> items,
    required LyricsFormat targetFormat,
    LyricsConvertOptions? convertOptions,
    bool allowOverwrite = false,
    BatchConvertCancellationToken? cancellationToken,
    BatchConvertProgressCallback? onProgress,
  }) async {
    calls++;
    format = targetFormat;
    return BatchConvertResult(
      successCount: 1,
      failureCount: 0,
      cancelled: false,
      logs: [],
    );
  }
}

class _BatchIo implements BatchConvertFileIo {
  var inspections = 0;
  final gate = Completer<bool>();
  @override
  Future<bool?> targetExists(FileSaveTarget target) {
    inspections++;
    return gate.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Tree implements AndroidSafTreePort {
  var writes = 0;
  @override
  Future<AndroidSafWriteDocumentResult> writeDocument({
    required String treeUri,
    required List<String> directorySegments,
    required String displayName,
    required String mimeType,
    required Uint8List bytes,
  }) async {
    writes++;
    return AndroidSafWriteDocumentResult(
      uri: '$treeUri/output',
      displayName: displayName,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _QueueController extends LocalMatchPageController {
  _QueueController() {
    for (final id in ['a', 'b']) {
      final item = LocalMatchQueueItem(
        id: id,
        songInfo: SongInfo(
          source: Source.local,
          title: id,
          path: 'fixture/$id.mp3',
        ),
        defaultRootPath: null,
        songRootPath: null,
        savePlan: const LocalMatchSavePlan(kind: LocalMatchSavePlanKind.none),
        lastStatus: null,
        outputPath: null,
      );
      bindings[id] = TaskQueueBinding<LocalMatchQueueItem>(
        itemListenable: ValueNotifier(item),
        selectedListenable: ValueNotifier(false),
        focusedListenable: ValueNotifier(false),
      );
    }
  }
  final order = ValueNotifier<List<String>>(['a', 'b']);
  @override
  ValueListenable<List<String>> get queueOrderListenable => order;
  void closeBindings() {
    order.dispose();
    for (final binding in bindings.values) {
      (binding.itemListenable as ValueNotifier<LocalMatchQueueItem>).dispose();
      (binding.selectedListenable as ValueNotifier<bool>).dispose();
      (binding.focusedListenable as ValueNotifier<bool>).dispose();
    }
  }

  final bindings = <String, TaskQueueBinding<LocalMatchQueueItem>>{};
  @override
  TaskQueueBinding<LocalMatchQueueItem>? queueBinding(String itemId) =>
      bindings[itemId];
  @override
  void focusItem(String itemId) {}
}
