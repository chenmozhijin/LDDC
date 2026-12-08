import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../../core/capability/capability.dart';
import '../../../core/config/config.dart';

import 'package:lddc_lyrics_runtime/lddc_lyrics_runtime.dart';
import 'package:lddc_lyrics_core/lddc_lyrics_core.dart';
import 'package:lddc_lyrics_flutter/lddc_lyrics_flutter.dart';

import 'batch_convert_directory_scanner.dart';
import 'batch_convert_dependencies.dart';
import 'batch_convert_input_picker.dart';
import 'batch_convert_overwrite_summary.dart';
import 'batch_convert_page_state.dart';

final NotifierProvider<BatchConvertPageController, BatchConvertPageState>
batchConvertPageControllerProvider =
    NotifierProvider<BatchConvertPageController, BatchConvertPageState>(
      BatchConvertPageController.new,
      // 批量转换页在 app 层局部注入文件选择、路径打开和拖拽能力；声明依赖门面后，
      // 页面保活时仍会使用当前 route scope 的实例，不会退回父容器默认实现。
      dependencies: [batchConvertDependenciesProvider],
    );

class BatchConvertPageController extends Notifier<BatchConvertPageState> {
  int _noticeId = 0;
  final OperationEpoch _taskEpoch = OperationEpoch();
  BatchConvertCancellationToken? _cancellationToken;
  String? _runningItemId;
  // 只记录当前队列/保存根引用的失效授权；删队列或重新选择后立即移除。
  final Set<String> _revokedTrees = {};

  AndroidSafTreeOperations get _treeOperations =>
      ref.read(batchConvertDependenciesProvider).androidSafTreeOperations;
  final TaskQueueRuntime<BatchConvertQueueItem> _queueRuntime =
      TaskQueueRuntime<BatchConvertQueueItem>(
        idOf: (BatchConvertQueueItem item) => item.id,
      );

  BatchConvertInputPicker get _inputPicker =>
      ref.read(batchConvertDependenciesProvider).inputPicker;
  BatchConvertDirectoryScanner get _directoryScanner =>
      ref.read(batchConvertDirectoryScannerProvider);
  AndroidSafLyricsScanUseCase get _androidLyricsScanUseCase =>
      ref.read(batchConvertDependenciesProvider).androidLyricsScanUseCase;
  BatchConvertUseCase get _useCase =>
      ref.read(batchConvertDependenciesProvider).useCase;
  AppCapability get _capability =>
      ref.read(batchConvertDependenciesProvider).capability;

  /// 覆盖预检用的文件 IO。
  ///
  /// 必须与 use case 使用同一份实现：SAF 目标只能由 SAF IO 枚举，用本地 IO 会
  /// 直接抛 UnsupportedError；`null`（无法确认）也要按冲突处理。
  BatchConvertFileIo get _fileIo =>
      ref.read(batchConvertDependenciesProvider).fileIo;
  AppConfig get _config =>
      ref.read(batchConvertDependenciesProvider).configRepository.current;
  AppPathOpener get _pathOpener =>
      ref.read(batchConvertDependenciesProvider).pathOpener;
  Future<bool> Function(BatchConvertOverwriteSummary summary)
  get _confirmOverwrite =>
      ref.read(batchConvertDependenciesProvider).confirmOverwrite;

  ValueListenable<List<String>> get queueOrderListenable =>
      _queueRuntime.orderListenable;

  ValueListenable<int> get queueRevisionListenable =>
      _queueRuntime.revisionListenable;

  TaskQueueBinding<BatchConvertQueueItem>? queueBinding(String itemId) =>
      _queueRuntime.binding(itemId);

  BatchConvertPageState get currentState => state;

  List<BatchConvertQueueItem> get queueSnapshot => _queueItems;

  List<BatchConvertQueueItem> get _queueItems => _queueRuntime.snapshot;

  @override
  BatchConvertPageState build() {
    final revoked = _treeOperations.revoked.listen(_onTreeRevoked);
    ref.onDispose(() {
      unawaited(revoked.cancel());
      // 销毁时先推进 generation，让已经 await 出去的扫描/转换回调全部失效；
      // 再取消 token 和释放队列 runtime，避免迟到回调写 disposed notifier。
      _taskEpoch.invalidate();
      _cancellationToken?.cancel();
      _cancellationToken = null;
      _queueRuntime.dispose();
    });
    return BatchConvertPageState.initial();
  }

  void dismissNotice([int? id]) {
    if (id != null && state.notice?.id != id) {
      return;
    }
    state = state.copyWith(clearNotice: true);
  }

  void selectQueueItem(String itemId) {
    if (!_queueItems.any((BatchConvertQueueItem item) => item.id == itemId)) {
      clearSelectedQueueItem();
      return;
    }
    state = state.copyWith(selectedItemId: itemId);
  }

  void clearSelectedQueueItem() {
    state = state.copyWith(clearSelectedItemId: true);
  }

  Future<void> addFiles() async {
    if (state.isBusy) {
      return;
    }
    try {
      final List<PickedFileHandle> files = await _inputPicker.pickLyricsFiles(
        initialDirectory: _resolveInitialDirectory(),
      );
      if (files.isEmpty) {
        return;
      }
      final List<String> paths = files
          .map((PickedFileHandle file) => file.path?.trim() ?? '')
          .where((String path) => path.isNotEmpty)
          .toList(growable: false);
      if (paths.isEmpty) {
        _emitNotice(
          BatchConvertNoticeCode.selectedFilesUnavailable,
          PageNoticeSeverity.warning,
        );
        return;
      }
      _appendSources(paths.map(LocalFileSource.new));
      _emitNotice(
        BatchConvertNoticeCode.importFilesCompleted,
        PageNoticeSeverity.success,
        count: paths.length,
      );
    } on Exception catch (error) {
      _setPageError(BatchConvertNoticeCode.importFilesFailed, error.toString());
    }
  }

  Future<void> addDirectories() async {
    if (state.isBusy) {
      return;
    }
    try {
      // 安卓端目录选择器不可用：导入源必须是 SAF 授权树，否则拿到的假路径连
      // `content://` 子项都枚举不了（读源需要 documentUri，不是目录 URI）。
      if (_capability.androidSafTreeAccess) {
        await _importSafTree();
        return;
      }
      final List<String> directories = await _inputPicker.pickLyricsDirectories(
        initialDirectory: _resolveInitialDirectory(),
      );
      if (directories.isEmpty) {
        return;
      }
      await _scanDirectories(directories);
    } on UnsupportedError catch (error) {
      // UnsupportedError 属于 Error 而不是 Exception，`on Exception` 捕获不到：
      // 安卓端 AppFilePicker.pickDirectory 不支持目录选择时抛出的正是它，此前异常
      // 会直接泄漏到 Flutter 错误链路，用户看到的是"按钮点了没反应"。
      _emitNotice(
        BatchConvertNoticeCode.unsupportedOperation,
        PageNoticeSeverity.warning,
        detail: error.message ?? error.toString(),
      );
    } on Exception catch (error) {
      _setPageError(
        BatchConvertNoticeCode.selectDirectoryFailed,
        error.toString(),
      );
    }
  }

  Future<void> importExternalPaths(List<String> inputPaths) async {
    if (state.isBusy) {
      return;
    }
    final List<String> normalized = inputPaths
        .map((String path) => path.trim())
        .where((String path) => path.isNotEmpty)
        .toList(growable: false);
    if (normalized.isEmpty) {
      _emitNotice(
        BatchConvertNoticeCode.droppedNoAccessibleFiles,
        PageNoticeSeverity.warning,
      );
      return;
    }
    final List<String> filePaths = <String>[];
    final List<String> directoryPaths = <String>[];
    for (final String path in normalized) {
      // 拖拽导入可能一次带入很多路径，异步 stat 可避免同步文件系统调用卡住页面。
      // ignore: avoid_slow_async_io
      final FileSystemEntityType type = await FileSystemEntity.type(path);
      if (type == FileSystemEntityType.directory) {
        directoryPaths.add(path);
      } else if (type == FileSystemEntityType.file) {
        filePaths.add(path);
      }
    }
    if (filePaths.isNotEmpty) {
      _appendSources(filePaths.map(LocalFileSource.new));
    }
    if (directoryPaths.isNotEmpty) {
      await _scanDirectories(directoryPaths);
      return;
    }
    if (filePaths.isNotEmpty) {
      _emitNotice(
        BatchConvertNoticeCode.importFilesCompleted,
        PageNoticeSeverity.success,
        count: filePaths.length,
      );
    }
  }

  Future<void> selectSaveRootDirectory() async {
    if (state.isBusy) {
      return;
    }
    try {
      // 安卓端没有可用的本地目录选择：保存根必须是 SAF 授权树，否则写出去的文件
      // 用户既看不到也拿不到。
      if (_capability.androidSafTreeAccess) {
        await _selectSaveTree();
        return;
      }
      final String? picked = await _inputPicker.pickSaveRootDirectory(
        initialDirectory:
            state.saveRoot?.localPath ?? _resolveInitialDirectory(),
      );
      if (picked == null || picked.trim().isEmpty) {
        return;
      }
      _rebuildQueue(
        saveRoot: BatchConvertSaveRoot.local(picked.trim()),
        targetFormat: state.targetFormat,
      );
    } on UnsupportedError catch (error) {
      // 同 addDirectories：安卓端没有"选择保存目录"能力，必须转成可解释提示，
      // 不能让 Error 越过 `on Exception` 泄漏出去。
      _emitNotice(
        BatchConvertNoticeCode.unsupportedOperation,
        PageNoticeSeverity.warning,
        detail: error.message ?? error.toString(),
      );
    } on Exception catch (error) {
      _emitNotice(
        BatchConvertNoticeCode.selectSaveRootFailed,
        PageNoticeSeverity.error,
        detail: error.toString(),
      );
    }
  }

  /// 安卓端选择 SAF 保存树：拿到授权树后整条队列的落点都要重算。
  Future<void> _selectSaveTree() async {
    final PickedBatchConvertSaveTree? picked = await _inputPicker.pickSaveTree(
      initialUri: state.saveRoot?.treeUri,
    );
    if (picked == null || picked.treeUri.trim().isEmpty) {
      return;
    }
    _revokedTrees.remove(
      AndroidSafTreeOperations.treeKey(picked.treeUri.trim()),
    );
    _rebuildQueue(
      saveRoot: BatchConvertSaveRoot.saf(
        treeUri: picked.treeUri.trim(),
        treeLabel: picked.treeLabel.trim(),
      ),
      targetFormat: state.targetFormat,
    );
  }

  void clearSaveRootDirectory() {
    if (state.isBusy || state.saveRoot == null) {
      return;
    }
    if (_queueItems.any(
      (BatchConvertQueueItem item) => item.source is SafDocumentSource,
    )) {
      // 树内源不存在"源文件旁边的本地目录"：保存根一清空，目标规划会直接抛
      // ArgumentError。这里提前拒绝并给出可解释提示，避免异常从按钮回调里泄漏。
      _emitNotice(
        BatchConvertNoticeCode.unsupportedOperation,
        PageNoticeSeverity.warning,
        detail: '队列中存在 SAF 文档源，必须保留保存目录',
      );
      return;
    }
    _rebuildQueue(targetFormat: state.targetFormat, clearSaveRoot: true);
  }

  void toggleRecursive(bool value) {
    if (state.isBusy || state.recursive == value) {
      return;
    }
    state = state.copyWith(recursive: value);
  }

  void updateTargetFormat(LyricsFormat targetFormat) {
    if (state.isBusy || state.targetFormat == targetFormat) {
      return;
    }
    _rebuildQueue(targetFormat: targetFormat);
  }

  void removeQueueItem(String itemId) {
    if (state.isBusy) {
      return;
    }
    final List<BatchConvertQueueItem> nextItems = _queueItems
        .where((BatchConvertQueueItem item) => item.id != itemId)
        .toList(growable: false);
    _setQueueItems(
      nextItems,
      taskPhase: state.taskPhase,
      clearErrorMessage: true,
      clearPageError: true,
      clearRunSummary: true,
      progressCurrent: 0,
      progressTotal: 0,
      progressMessage: nextItems.isEmpty
          ? const BatchConvertProgressMessage.empty()
          : state.progressMessage,
    );
  }

  void clearQueue() {
    if (state.isBusy) {
      return;
    }
    _setQueueItems(
      const <BatchConvertQueueItem>[],
      taskPhase: BatchConvertTaskPhase.idle,
      clearErrorMessage: true,
      clearPageError: true,
      clearRunSummary: true,
      progressCurrent: 0,
      progressTotal: 0,
      progressMessage: const BatchConvertProgressMessage.empty(),
    );
    _runningItemId = null;
  }

  Future<void> startOrCancel() async {
    if (state.isRunning) {
      _cancellationToken?.cancel();
      state = state.copyWith(
        progressMessage: const BatchConvertProgressMessage(
          code: BatchConvertProgressMessageCode.cancellingConversion,
        ),
      );
      return;
    }
    if (state.hasRevokedPermission) {
      _emitNotice(
        BatchConvertNoticeCode.safPermissionRevoked,
        PageNoticeSeverity.warning,
      );
      return;
    }
    if (_queueItems.isEmpty) {
      _emitNotice(
        BatchConvertNoticeCode.emptyQueue,
        PageNoticeSeverity.warning,
      );
      return;
    }
    final int generation = _taskEpoch.next();
    final BatchConvertCancellationToken token = BatchConvertCancellationToken();
    AndroidSafTreeOperation? operation;
    _cancellationToken = token;
    // 首次 await 前冻结执行输入并取得所有权，覆盖确认与真正写入使用同一份快照。
    final runItems = List<BatchConvertQueueItem>.unmodifiable(_queueItems);
    final targetFormat = state.targetFormat;
    final convertOptions = _config.toLyricsConvertOptions();
    _resetQueueForRun();
    state = state.copyWith(
      taskPhase: BatchConvertTaskPhase.running,
      progressCurrent: 0,
      progressTotal: _queueItems.length,
      progressMessage: const BatchConvertProgressMessage(
        code: BatchConvertProgressMessageCode.preparingConversion,
      ),
      clearErrorMessage: true,
      clearPageError: true,
      clearRunSummary: true,
      clearNotice: true,
    );

    try {
      final roots = _treeUris(runItems).toSet();
      if (roots.isNotEmpty) {
        operation = _treeOperations.register(
          treeUris: roots,
          cancel: token.cancel,
        );
      }
      final BatchConvertOverwriteSummary overwriteSummary =
          await _inspectOverwriteSummary(runItems, token);
      if (!_isCurrentTask(generation) || token.isCancelled) return;
      if (overwriteSummary.hasRisk) {
        final bool confirmed = await _confirmOverwrite(overwriteSummary);
        if (!_isCurrentTask(generation) || token.isCancelled) return;
        if (!confirmed) {
          _emitNotice(
            BatchConvertNoticeCode.overwriteCancelled,
            PageNoticeSeverity.info,
          );
          return;
        }
      }
      final BatchConvertResult result = await _useCase.run(
        items: <BatchConvertItem>[
          for (final BatchConvertQueueItem item in runItems)
            BatchConvertItem(
              source: item.source,
              target: item.target,
              // 落点文本随条目一路带到 use case 日志，展示层不再自行解析 URI，
              // 避免"界面显示的位置"与"实际写入的位置"出现两套算法。
              targetDisplayPath: item.targetDisplayPath,
            ),
        ],
        targetFormat: targetFormat,
        convertOptions: convertOptions,
        allowOverwrite: overwriteSummary.hasRisk,
        cancellationToken: token,
        onProgress: (BatchConvertProgress progress) {
          // 用户点取消后，use case 可能仍在等待当前文件读写或外部解析结束；
          // 此时后续 progress 只代表旧执行链的迟到状态，不应覆盖“正在取消”的页面反馈。
          if (!_isCurrentTask(generation) || token.isCancelled) {
            return;
          }
          _applyProgress(progress);
        },
      );
      if (!_isCurrentTask(generation)) {
        return;
      }
      state = state.copyWith(
        taskPhase: BatchConvertTaskPhase.completed,
        progressCurrent: result.successCount + result.failureCount,
        progressTotal: _queueItems.length,
        progressMessage: result.cancelled
            ? const BatchConvertProgressMessage(
                code: BatchConvertProgressMessageCode.conversionCancelled,
              )
            : BatchConvertProgressMessage(
                code: BatchConvertProgressMessageCode.conversionCompleted,
                successCount: result.successCount,
                failureCount: result.failureCount,
              ),
        runSummary: BatchConvertRunSummary(
          totalCount: _queueItems.length,
          successCount: result.successCount,
          failureCount: result.failureCount,
          cancelled: result.cancelled,
        ),
      );
      _syncQueueSnapshotToState();
      if (result.cancelled) {
        _emitNotice(
          BatchConvertNoticeCode.conversionCancelledCompleted,
          PageNoticeSeverity.info,
          count: result.successCount + result.failureCount,
        );
      } else if (result.failureCount > 0) {
        _emitNotice(
          BatchConvertNoticeCode.conversionCompletedWithFailures,
          PageNoticeSeverity.warning,
          successCount: result.successCount,
          failureCount: result.failureCount,
        );
      } else {
        _emitNotice(
          BatchConvertNoticeCode.conversionCompleted,
          PageNoticeSeverity.success,
          count: result.successCount,
        );
      }
    } on Exception catch (error) {
      if (!_isCurrentTask(generation)) {
        return;
      }
      _syncQueueSnapshotToState();
      state = state.copyWith(
        taskPhase: BatchConvertTaskPhase.completed,
        progressMessage: BatchConvertProgressMessage(
          code: BatchConvertProgressMessageCode.conversionFailed,
          detail: error.toString(),
        ),
        // 状态只保存异常详情；页面摘要由语义码按当前语言生成，切换语言后仍可更新。
        errorMessage: error.toString(),
        pageErrorCode: BatchConvertNoticeCode.conversionFailed,
        pageErrorDetail: error.toString(),
      );
      _emitNotice(
        BatchConvertNoticeCode.conversionFailed,
        PageNoticeSeverity.error,
        detail: error.toString(),
      );
    } finally {
      if (_isCurrentTask(generation)) {
        _cancellationToken = null;
        // 预检或确认期间可能直接退出，尚未收到 use case 的完成结果。
        // 同时结束忙碌状态和准备/取消文案；已提交的执行结果不由这里覆盖。
        if (state.isRunning) {
          state = state.copyWith(
            taskPhase: BatchConvertTaskPhase.idle,
            progressMessage: token.isCancelled
                ? const BatchConvertProgressMessage(
                    code: BatchConvertProgressMessageCode.conversionCancelled,
                  )
                : const BatchConvertProgressMessage.empty(),
          );
        }
      }
      operation?.finish();
    }
  }

  Future<void> openSourceDirectory(String itemId) async {
    final BatchConvertQueueItem? item = _findItem(itemId);
    if (item == null) {
      return;
    }
    final BatchConvertSource source = item.source;
    if (source is! LocalFileSource) {
      _emitSafOperationUnsupported('SAF 文档源暂时无法在文件管理器中定位');
      return;
    }
    try {
      await _pathOpener.openDirectory(p.dirname(source.path));
    } on UnsupportedError catch (error) {
      _emitNotice(
        BatchConvertNoticeCode.unsupportedOperation,
        PageNoticeSeverity.warning,
        detail: error.message ?? error.toString(),
      );
    } on Exception catch (error) {
      _emitNotice(
        BatchConvertNoticeCode.openSourceDirectoryFailed,
        PageNoticeSeverity.error,
        detail: error.toString(),
      );
    }
  }

  Future<void> openSaveDirectory(String itemId) async {
    final BatchConvertQueueItem? item = _findItem(itemId);
    if (item == null) {
      return;
    }
    final FileSaveTarget target = item.target;
    if (target is! LocalFileTarget) {
      _emitSafOperationUnsupported('SAF 保存位置暂时无法在文件管理器中打开');
      return;
    }
    try {
      await _pathOpener.openDirectory(p.dirname(target.path));
    } on UnsupportedError catch (error) {
      _emitNotice(
        BatchConvertNoticeCode.unsupportedOperation,
        PageNoticeSeverity.warning,
        detail: error.message ?? error.toString(),
      );
    } on Exception catch (error) {
      _emitNotice(
        BatchConvertNoticeCode.openSaveDirectoryFailed,
        PageNoticeSeverity.error,
        detail: error.toString(),
      );
    }
  }

  Future<void> openOutputFile(String itemId) async {
    final BatchConvertQueueItem? item = _findItem(itemId);
    if (item == null) {
      return;
    }
    final FileSaveTarget target = item.target;
    if (target is! LocalFileTarget) {
      // SAF 目标只有 `content://` 文档 URI：既不能交给 dart:io 判存在，
      // 也不能交给路径打开器，这里保持"当前平台不支持"的提示路径。
      _emitSafOperationUnsupported('SAF 文档暂时无法用外部应用打开');
      return;
    }
    // 打开前只做轻量存在性确认，使用异步 exists 避免网络盘路径阻塞 UI。
    // ignore: avoid_slow_async_io
    if (!await File(target.path).exists()) {
      _emitNotice(
        BatchConvertNoticeCode.outputFileUnavailable,
        PageNoticeSeverity.info,
      );
      return;
    }
    try {
      await _pathOpener.openFile(target.path);
    } on UnsupportedError catch (error) {
      _emitNotice(
        BatchConvertNoticeCode.unsupportedOperation,
        PageNoticeSeverity.warning,
        detail: error.message ?? error.toString(),
      );
    } on Exception catch (error) {
      _emitNotice(
        BatchConvertNoticeCode.openOutputFileFailed,
        PageNoticeSeverity.error,
        detail: error.toString(),
      );
    }
  }

  Future<void> openInOpenLyrics(String itemId) async {
    final BatchConvertQueueItem? item = _findItem(itemId);
    if (item == null) {
      return;
    }
    final FileSaveTarget target = item.target;
    if (target is! LocalFileTarget) {
      _emitSafOperationUnsupported('SAF 文档暂时无法在打开歌词页载入');
      return;
    }
    // 打开前只做轻量存在性确认，使用异步 exists 避免网络盘路径阻塞 UI。
    // ignore: avoid_slow_async_io
    if (!await File(target.path).exists()) {
      _emitNotice(
        BatchConvertNoticeCode.outputFileUnavailable,
        PageNoticeSeverity.info,
      );
      return;
    }
    await ref
        .read(batchConvertDependenciesProvider)
        .openInOpenLyrics(target.path);
  }

  /// SAF 目标/源没有本地文件路径时统一的可解释提示。
  void _emitSafOperationUnsupported(String detail) {
    _emitNotice(
      BatchConvertNoticeCode.unsupportedOperation,
      PageNoticeSeverity.warning,
      detail: detail,
    );
  }

  /// 安卓端"导入文件夹"：先拿到 SAF 导入树，再交给 SAF 扫描用例。
  Future<void> _importSafTree() async {
    final PickedBatchConvertSaveTree? picked = await _inputPicker
        .pickImportTree();
    if (picked == null || picked.treeUri.trim().isEmpty) {
      return;
    }
    final String treeUri = picked.treeUri.trim();
    final String treeLabel = picked.treeLabel.trim();
    _revokedTrees.remove(AndroidSafTreeOperations.treeKey(treeUri));
    state = state.copyWith(hasRevokedPermission: _revokedTrees.isNotEmpty);
    if (state.saveRoot?.treeUri?.trim() != treeUri) {
      // 让"镜像源目录层级"有落点：SAF 源的写目标必须落在同一棵授权树内，
      // 否则 planBatchConvertTarget 会直接抛 ArgumentError。
      _rebuildQueue(
        saveRoot: BatchConvertSaveRoot.saf(
          treeUri: treeUri,
          // 树名缺失时保持为空：界面用统一的占位文案补齐，绝不回退成 content:// URI。
          treeLabel: treeLabel,
        ),
        targetFormat: state.targetFormat,
      );
    }
    await _scanSafTree(
      AndroidSafTreeToken(uri: treeUri, displayName: treeLabel),
    );
  }

  /// 安卓端 SAF 歌词扫描：分片追加队列，进度复用目录扫描的文案。
  Future<void> _scanSafTree(AndroidSafTreeToken tree) async {
    final int generation = _taskEpoch.next();
    AndroidSafTreeOperation? operation;
    var cancelled = false;
    state = state.copyWith(
      taskPhase: BatchConvertTaskPhase.scanning,
      progressCurrent: 0,
      progressTotal: 0,
      progressMessage: const BatchConvertProgressMessage(
        code: BatchConvertProgressMessageCode.scanningFolders,
      ),
      clearErrorMessage: true,
      clearPageError: true,
      clearRunSummary: true,
      clearNotice: true,
    );
    try {
      operation = _treeOperations.register(
        treeUris: [tree.uri],
        cancel: () {
          cancelled = true;
        },
      );
      final AndroidSafLyricsScanResult result = await _androidLyricsScanUseCase
          .run(
            rootTree: tree,
            recursive: state.recursive,
            onChunk: (List<SafDocumentSource> sources) {
              if (!_isCurrentTask(generation) || cancelled) {
                return;
              }
              _appendSources(sources, silent: true);
            },
            onProgress: (AndroidSafLyricsScanProgress progress) {
              if (cancelled) return;
              _applySafScanProgress(generation, progress);
            },
            // 复用本地扫描的中断语义：generation 失效（页面销毁或新建扫描）
            // 等同于取消，迟到结果不再写回状态。
            shouldCancel: () => cancelled || !_isCurrentTask(generation),
          );
      if (!_isCurrentTask(generation)) {
        return;
      }
      // 取消/无结果/失败的收尾提示统一由这里给出，SAF 与本地扫描共用同一份语义。
      _completeDirectoryScan(
        generation,
        BatchConvertDirectoryScanResult(
          foundCount: result.foundCount,
          cancelled: result.cancelled,
          errors: result.errors,
        ),
      );
    } on ArgumentError catch (error) {
      // 落点规划失败（例如保存树已被清空）属于"会写错位置"，必须解释清楚；
      // ArgumentError 是 Error，`on Exception` 捕获不到，不能让它泄漏出去。
      if (!_isCurrentTask(generation)) {
        return;
      }
      _setPageError(
        BatchConvertNoticeCode.importSafDirectoryFailed,
        error.message ?? error.toString(),
      );
    } on Exception catch (error) {
      if (!_isCurrentTask(generation)) {
        return;
      }
      _setPageError(
        BatchConvertNoticeCode.scanDirectoryFailed,
        error.toString(),
      );
    } finally {
      operation?.finish();
    }
  }

  Iterable<String> _treeUris(Iterable<BatchConvertQueueItem> items) sync* {
    for (final item in items) {
      if (item.source case SafDocumentSource(:final treeUri)) yield treeUri;
      if (item.target case SafDocumentTarget(:final target)) {
        yield target.treeUri;
      }
    }
  }

  void _onTreeRevoked(String uri) {
    final key = AndroidSafTreeOperations.treeKey(uri);
    final referenced = {
      ..._treeUris(_queueItems).map(AndroidSafTreeOperations.treeKey),
      if (state.saveRoot?.treeUri case final String root)
        AndroidSafTreeOperations.treeKey(root),
    };
    if (!referenced.contains(key)) return;
    _revokedTrees.add(key);
    // 保留已完成的日志/目标供用户查看，但不能再执行这些失效目标。
    state = state.copyWith(hasRevokedPermission: true);
    _emitNotice(
      BatchConvertNoticeCode.safPermissionRevoked,
      PageNoticeSeverity.warning,
    );
  }

  void _applySafScanProgress(
    int generation,
    AndroidSafLyricsScanProgress progress,
  ) {
    if (!_isCurrentTask(generation)) {
      return;
    }
    final String label = progress.currentDirectoryLabel.trim();
    state = state.copyWith(
      taskPhase: BatchConvertTaskPhase.scanning,
      progressCurrent: progress.scannedDirectoryCount,
      // SAF 枚举前不知道总数，固定用 0 表示"进度不确定"（与本地扫描一致）。
      progressTotal: 0,
      progressMessage: label.isEmpty
          ? state.progressMessage
          : BatchConvertProgressMessage(
              code: BatchConvertProgressMessageCode.scanningDirectory,
              detail: label,
            ),
    );
  }

  Future<void> _scanDirectories(List<String> directories) async {
    final int generation = _taskEpoch.next();
    state = state.copyWith(
      taskPhase: BatchConvertTaskPhase.scanning,
      progressCurrent: 0,
      progressTotal: 0,
      progressMessage: const BatchConvertProgressMessage(
        code: BatchConvertProgressMessageCode.scanningFolders,
      ),
      clearErrorMessage: true,
      clearPageError: true,
      clearRunSummary: true,
      clearNotice: true,
    );
    try {
      final BatchConvertDirectoryScanResult result = await _directoryScanner
          .scan(
            rootDirectories: directories,
            recursive: state.recursive,
            onChunk: (List<String> sourcePaths) {
              if (!_isCurrentTask(generation)) {
                return;
              }
              _appendSources(
                sourcePaths.map(LocalFileSource.new),
                silent: true,
              );
            },
            onProgress:
                (BatchConvertProgressMessage message, int value, int maxValue) {
                  if (!_isCurrentTask(generation)) {
                    return;
                  }
                  state = state.copyWith(
                    taskPhase: BatchConvertTaskPhase.scanning,
                    progressCurrent: value,
                    progressTotal: maxValue,
                    progressMessage: message,
                  );
                },
            shouldCancel: () => !_isCurrentTask(generation),
          );
      if (!_isCurrentTask(generation)) {
        return;
      }
      _completeDirectoryScan(generation, result);
    } on Exception catch (error) {
      if (!_isCurrentTask(generation)) {
        return;
      }
      _setPageError(
        BatchConvertNoticeCode.scanDirectoryFailed,
        error.toString(),
      );
    }
  }

  /// 一次目录扫描（本地或 SAF）结束后的统一收尾。
  ///
  /// 两种扫描的进度文案与结果语义完全一致，因此结束状态与提示必须只有这一份实现，
  /// 避免本地扫描改文案后 SAF 分支留着旧行为。
  void _completeDirectoryScan(
    int generation,
    BatchConvertDirectoryScanResult result,
  ) {
    if (!_isCurrentTask(generation)) {
      return;
    }
    state = state.copyWith(
      taskPhase: BatchConvertTaskPhase.completed,
      progressCurrent: _queueItems.length,
      progressTotal: _queueItems.length,
      progressMessage: result.cancelled
          ? const BatchConvertProgressMessage(
              code: BatchConvertProgressMessageCode.scanCancelled,
            )
          : (result.foundCount == 0
                ? const BatchConvertProgressMessage(
                    code: BatchConvertProgressMessageCode.scanNoSupportedFiles,
                  )
                : const BatchConvertProgressMessage(
                    code: BatchConvertProgressMessageCode.scanCompleted,
                  )),
    );
    if (result.errors.isNotEmpty && _queueItems.isEmpty) {
      _setPageError(BatchConvertNoticeCode.scanFailed, result.errors.first);
      return;
    }
    if (result.foundCount == 0) {
      _emitNotice(
        BatchConvertNoticeCode.scanNoSupportedFiles,
        PageNoticeSeverity.info,
      );
    } else {
      _emitNotice(
        BatchConvertNoticeCode.scanImportedFromDirectory,
        PageNoticeSeverity.success,
        count: result.foundCount,
      );
    }
  }

  /// 追加读源并重建队列。
  ///
  /// 去重按条目 id（本地源=路径，SAF 源=文档 URI）落地；条目 id 与 `_buildQueueItem`
  /// 使用同一个 [itemIdOf]，因此"用哪些键去重"只有一处实现，不会出现两套规则。
  void _appendSources(
    Iterable<BatchConvertSource> sources, {
    bool silent = false,
  }) {
    final Map<String, BatchConvertQueueItem> existing =
        <String, BatchConvertQueueItem>{
          for (final BatchConvertQueueItem item in _queueItems) item.id: item,
        };
    bool changed = false;
    for (final BatchConvertSource source in sources) {
      final String itemId = itemIdOf(source);
      if (itemId.isEmpty || existing.containsKey(itemId)) {
        continue;
      }
      existing[itemId] = _buildQueueItem(
        source: source,
        targetFormat: state.targetFormat,
        saveRoot: state.saveRoot,
      );
      changed = true;
    }
    if (!changed) {
      if (!silent) {
        _emitNotice(
          BatchConvertNoticeCode.duplicateItems,
          PageNoticeSeverity.info,
        );
      }
      return;
    }
    _setQueueItems(
      existing.values.toList(growable: false),
      taskPhase: state.isScanning
          ? BatchConvertTaskPhase.scanning
          : BatchConvertTaskPhase.completed,
      clearErrorMessage: true,
      clearPageError: true,
      clearRunSummary: true,
    );
  }

  /// 重新规划整条队列的落点。
  ///
  /// 保存根或目标格式变化后必须整体重算；真正的规划动作收敛在 [_setQueueItems]，
  /// 避免"某条路径只换了状态、没有重算目标"的分叉。
  void _rebuildQueue({
    required LyricsFormat targetFormat,
    BatchConvertSaveRoot? saveRoot,
    bool clearSaveRoot = false,
  }) {
    _setQueueItems(
      _queueItems,
      taskPhase: state.taskPhase,
      targetFormat: targetFormat,
      saveRoot: saveRoot,
      clearSaveRoot: clearSaveRoot,
      clearRunSummary: true,
      clearErrorMessage: true,
      clearPageError: true,
    );
  }

  void _resetQueueForRun() {
    _runningItemId = null;
    // 开始执行只清理上次运行的行状态；重规划会生成另一批 target 实例，
    // 让预检确认的目标与 use case 实际收到的目标脱节。
    _queueRuntime.replaceAll(
      _queueItems
          .map(
            (BatchConvertQueueItem item) => item.copyWith(
              status: BatchConvertQueueItemStatus.waiting,
              clearShortMessage: true,
            ),
          )
          .toList(growable: false),
    );
    _syncQueueSnapshotToState();
  }

  void _applyProgress(BatchConvertProgress progress) {
    final BatchConvertStatus? status = progress.status;
    if (status != null &&
        status.index >= 0 &&
        status.index < _queueItems.length) {
      final BatchConvertQueueItem item = _queueItems[status.index];
      final Object? error = status.error;
      _queueRuntime.patchItem(
        item.id,
        (BatchConvertQueueItem current) => current.copyWith(
          status: status.type == BatchConvertStatusType.success
              ? BatchConvertQueueItemStatus.success
              : BatchConvertQueueItemStatus.failure,
          shortMessage: status.type == BatchConvertStatusType.success
              ? const BatchConvertProgressMessage(
                  code: BatchConvertProgressMessageCode.itemSuccess,
                )
              : BatchConvertProgressMessage(
                  code: BatchConvertProgressMessageCode.itemFailure,
                  // 平台已经提供给用户看的失败原因，随该条状态一并显示。
                  detail: error is PlatformException ? error.message : null,
                ),
        ),
      );
      if (_runningItemId == item.id) {
        _runningItemId = null;
      }
    }

    final String? previousRunningItemId = _runningItemId;
    final String? nextRunningItemId =
        progress.value >= 0 &&
            progress.value < progress.maxValue &&
            progress.value < _queueItems.length &&
            !progress.message.isEmpty
        ? _queueItems[progress.value].id
        : null;

    if (previousRunningItemId != null &&
        previousRunningItemId != nextRunningItemId) {
      _queueRuntime.patchItem(
        previousRunningItemId,
        (BatchConvertQueueItem item) =>
            item.status == BatchConvertQueueItemStatus.running
            ? item.copyWith(
                status: BatchConvertQueueItemStatus.waiting,
                clearShortMessage: true,
              )
            : item,
      );
    }

    if (nextRunningItemId != null) {
      _queueRuntime.patchItem(
        nextRunningItemId,
        (BatchConvertQueueItem item) => item.copyWith(
          status: BatchConvertQueueItemStatus.running,
          shortMessage: progress.message,
        ),
      );
    }

    _runningItemId = nextRunningItemId;
    state = state.copyWith(
      progressCurrent: progress.value,
      progressTotal: progress.maxValue,
      progressMessage: progress.message,
    );
  }

  void _setQueueItems(
    List<BatchConvertQueueItem> items, {
    LyricsFormat? targetFormat,
    BatchConvertSaveRoot? saveRoot,
    bool clearSaveRoot = false,
    bool? recursive,
    BatchConvertTaskPhase? taskPhase,
    int? progressCurrent,
    int? progressTotal,
    BatchConvertProgressMessage? progressMessage,
    String? errorMessage,
    bool clearErrorMessage = false,
    bool clearPageError = false,
    BatchConvertRunSummary? runSummary,
    bool clearRunSummary = false,
    BatchConvertNotice? notice,
    bool clearNotice = false,
  }) {
    final LyricsFormat effectiveTargetFormat =
        targetFormat ?? state.targetFormat;
    final BatchConvertSaveRoot? effectiveSaveRoot = clearSaveRoot
        ? null
        : (saveRoot ?? state.saveRoot);
    // 落点规划是队列的唯一出口：导入、改保存根、改目标格式、删条目、清空队列
    // 都会经过这里，任何新入口只要复用 _setQueueItems 就不会漏算目标。
    final List<BatchConvertQueueItem> plannedItems = <BatchConvertQueueItem>[
      for (final BatchConvertQueueItem item in items)
        _replanItem(
          item,
          targetFormat: effectiveTargetFormat,
          saveRoot: effectiveSaveRoot,
        ),
    ];
    _queueRuntime.replaceAll(plannedItems);
    _revokedTrees.retainAll({
      ..._treeUris(plannedItems).map(AndroidSafTreeOperations.treeKey),
      if (effectiveSaveRoot?.treeUri case final String root)
        AndroidSafTreeOperations.treeKey(root),
    });
    final String? selectedItemId = state.selectedItemId;
    final bool keepSelectedItem =
        selectedItemId != null &&
        plannedItems.any(
          (BatchConvertQueueItem item) => item.id == selectedItemId,
        );
    state = state.copyWith(
      queueItems: plannedItems,
      hasRevokedPermission: _revokedTrees.isNotEmpty,
      targetFormat: targetFormat,
      saveRoot: saveRoot,
      clearSaveRoot: clearSaveRoot,
      recursive: recursive,
      taskPhase: taskPhase,
      progressCurrent: progressCurrent,
      progressTotal: progressTotal,
      progressMessage: progressMessage,
      errorMessage: errorMessage,
      clearErrorMessage: clearErrorMessage,
      clearPageError: clearPageError || clearErrorMessage,
      runSummary: runSummary,
      clearRunSummary: clearRunSummary,
      clearSelectedItemId: !keepSelectedItem,
      notice: notice,
      clearNotice: clearNotice,
    );
  }

  void _syncQueueSnapshotToState() {
    state = state.copyWith(queueItems: _queueItems);
  }

  Future<BatchConvertOverwriteSummary> _inspectOverwriteSummary(
    List<BatchConvertQueueItem> items,
    BatchConvertCancellationToken token,
  ) async {
    final Map<String, int> targetCounts = <String, int>{};
    for (final BatchConvertQueueItem item in items) {
      final String key = _targetKey(item.target);
      targetCounts[key] = (targetCounts[key] ?? 0) + 1;
    }
    int sourceOverwriteCount = 0;
    int existingTargetCount = 0;
    final Set<String> duplicateTargetKeys = <String>{};
    // 覆盖清单必须完整：确认对话框用惰性列表逐行展示，因此这里不做数量上限，
    // 每个会被覆盖的目标都要出现在清单里，用户才能确认到底会动到哪些文件。
    final List<String> overwritePaths = <String>[];
    final Set<String> recordedTargetKeys = <String>{};

    for (final BatchConvertQueueItem item in items) {
      final String targetKey = _targetKey(item.target);
      if (token.isCancelled) break;
      bool affected = false;
      if (_isSameFileAsSource(item)) {
        sourceOverwriteCount += 1;
        affected = true;
      } else {
        final bool? exists = await _fileIo.targetExists(item.target);
        // null 表示"无法确认"（例如 SAF 树枚举失败或权限已失效）：必须按冲突处理，
        // 否则确认对话框不出现，随后每条写入都会因"目标已存在/无法确认"而失败。
        if (exists == null || exists) {
          existingTargetCount += 1;
          affected = true;
        }
      }
      if ((targetCounts[targetKey] ?? 0) > 1) {
        duplicateTargetKeys.add(targetKey);
        affected = true;
      }
      // 同一目标可能被多个条目命中（重复目标组）或同时命中多种风险：按目标唯一键
      // 去重，保证"一个会被覆盖的目标只占一行"，清单长度不会超过目标个数。
      if (affected && recordedTargetKeys.add(targetKey)) {
        overwritePaths.add(item.targetDisplayPath);
      }
    }
    return BatchConvertOverwriteSummary(
      sourceOverwriteCount: sourceOverwriteCount,
      existingTargetCount: existingTargetCount,
      duplicateTargetGroupCount: duplicateTargetKeys.length,
      overwritePaths: List<String>.unmodifiable(overwritePaths),
    );
  }

  /// 源与目标是否指向同一个本地文件（"覆盖源歌词"风险）。
  ///
  /// SAF 目标没有本地路径，不存在这种情形；同文件覆盖的最终判定仍由运行时本地
  /// IO 兜底，这里只负责让覆盖确认对话框提前出现。
  bool _isSameFileAsSource(BatchConvertQueueItem item) {
    final BatchConvertSource source = item.source;
    final FileSaveTarget target = item.target;
    if (source is! LocalFileSource || target is! LocalFileTarget) {
      return false;
    }
    return _samePath(source.path, target.path);
  }

  /// 目标唯一键：本地路径做绝对化/大小写归一，SAF 目标用"树 + 层级 + 文件名"。
  ///
  /// 不能对可读落点直接做 `p.absolute`：SAF 落点不是文件系统路径，会被 path 包
  /// 按本地路径规则改写，两个不同的 SAF 目标可能被折叠成同一个键而误报成重复。
  String _targetKey(FileSaveTarget value) => switch (value) {
    LocalFileTarget(:final String path) => _pathKey(path),
    SafDocumentTarget(
      :final AndroidSafSaveTarget target,
      :final String fileName,
    ) =>
      <String>[
        target.treeUri,
        ...target.directorySegments,
        fileName,
      ].join('\u0000'),
  };

  String _pathKey(String value) {
    final String normalized = p.normalize(p.absolute(value));
    if (Platform.isWindows) {
      return normalized.toLowerCase();
    }
    return normalized;
  }

  bool _samePath(String left, String right) =>
      _pathKey(left) == _pathKey(right);

  /// 新建队列条目：入队时就规划好落点，界面展示与真正写入共用同一份规划结果。
  BatchConvertQueueItem _buildQueueItem({
    required BatchConvertSource source,
    required LyricsFormat targetFormat,
    required BatchConvertSaveRoot? saveRoot,
  }) {
    final FileSaveTarget target = _planTarget(
      source: source,
      targetFormat: targetFormat,
      saveRoot: saveRoot,
    );
    return BatchConvertQueueItem(
      id: itemIdOf(source),
      source: source,
      target: target,
      targetDisplayPath: target.displayPath,
      fileName: source.displayName,
      status: BatchConvertQueueItemStatus.waiting,
    );
  }

  /// 按当前保存根与目标格式重算单条条目的落点，状态与进度提示保留。
  BatchConvertQueueItem _replanItem(
    BatchConvertQueueItem item, {
    required LyricsFormat targetFormat,
    required BatchConvertSaveRoot? saveRoot,
  }) {
    final FileSaveTarget target = _planTarget(
      source: item.source,
      targetFormat: targetFormat,
      saveRoot: saveRoot,
    );
    return item.copyWith(target: target, targetDisplayPath: target.displayPath);
  }

  /// 规划单条条目的写目标。
  ///
  /// 组合不合法（SAF 源没有保存树、源不在保存树内）时运行时规划器会直接抛
  /// ArgumentError：这属于"会写错位置"，不能静默退化成本地路径。
  FileSaveTarget _planTarget({
    required BatchConvertSource source,
    required LyricsFormat targetFormat,
    required BatchConvertSaveRoot? saveRoot,
  }) {
    return planBatchConvertTarget(
      source: source,
      // 沿用"源文件名（去扩展名）+ 目标格式扩展名"的命名约定，与桌面端历史行为一致。
      targetFileName:
          '${p.basenameWithoutExtension(source.displayName)}${targetFormat.ext}',
      localSaveRootPath: saveRoot?.localPath,
      saveTreeUri: saveRoot?.treeUri,
      saveTreeLabel: saveRoot?.treeLabel,
    );
  }

  BatchConvertQueueItem? _findItem(String itemId) {
    for (final BatchConvertQueueItem item in _queueItems) {
      if (item.id == itemId) {
        return item;
      }
    }
    return null;
  }

  /// 目录选择器的初始位置。
  ///
  /// 只认本地路径：安卓端的保存根是 `content://` 树 URI，喂给桌面目录选择器
  /// 会直接报错或打开一个无意义的位置。
  String? _resolveInitialDirectory() {
    final String? saveRootPath = state.saveRoot?.localPath?.trim();
    if (saveRootPath != null && saveRootPath.isNotEmpty) {
      return saveRootPath;
    }
    if (_queueItems.isEmpty) {
      return null;
    }
    final BatchConvertSource first = _queueItems.first.source;
    return first is LocalFileSource ? p.dirname(first.path) : null;
  }

  bool _isCurrentTask(int generation) => _taskEpoch.isCurrent(generation);

  void _setPageError(BatchConvertNoticeCode code, String detail) {
    state = state.copyWith(
      taskPhase: BatchConvertTaskPhase.completed,
      errorMessage: detail,
      pageErrorCode: code,
      pageErrorDetail: detail,
      progressMessage: const BatchConvertProgressMessage.empty(),
    );
    _emitNotice(code, PageNoticeSeverity.error, detail: detail);
  }

  void _emitNotice(
    BatchConvertNoticeCode code,
    PageNoticeSeverity severity, {
    String? detail,
    int? count,
    int? successCount,
    int? failureCount,
  }) {
    _noticeId += 1;
    state = state.copyWith(
      notice: BatchConvertNotice(
        id: _noticeId,
        severity: severity,
        code: code,
        detail: detail,
        count: count,
        successCount: successCount,
        failureCount: failureCount,
      ),
    );
  }
}

/// 队列条目的身份键：本地源用路径，SAF 源用文档 URI。
///
/// 入队、去重和删除都依赖同一个身份；放在这里作为唯一实现，避免"新建条目用一套
/// 规则、去重用另一套规则"导致同一条目被重复入队。
String itemIdOf(BatchConvertSource source) => switch (source) {
  LocalFileSource(:final String path) => path.trim(),
  SafDocumentSource(:final String documentUri) => documentUri.trim(),
};
