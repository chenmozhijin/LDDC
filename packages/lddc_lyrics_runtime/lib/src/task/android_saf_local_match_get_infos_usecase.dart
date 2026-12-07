import 'dart:async';
import 'package:lddc_lyrics_core/lddc_lyrics_core.dart';
import '../parser/cue_parser.dart';
import 'android_saf_ports.dart';
import 'local_match_usecase.dart';
import 'saf_scan_index.dart';

enum AndroidSafScanStage { cueParsing, audioParsing }

/// 暂停只保留固定数量的位置与计数，不能复制整树URI/排除集合。
/// 索引退出即删除，恢复重建并重放已完成CUE的排除效果，不重复输出。
class AndroidSafScanCheckpoint {
  const AndroidSafScanCheckpoint({
    required this.rootTreeUri,
    required this.stage,
    required this.lastCueId,
    required this.lastAudioId,
    required this.processedCueFileCount,
    required this.processedAudioFileCount,
  });
  final String rootTreeUri;
  final AndroidSafScanStage stage;
  final int lastCueId;
  final int lastAudioId;
  final int processedCueFileCount;
  final int processedAudioFileCount;
}

/// Android SAF 的 `GetInfos` 结果。
class AndroidSafLocalMatchGetInfosResult {
  AndroidSafLocalMatchGetInfosResult({
    required List<LocalMatchSongEntry> entries,
    required List<String> errors,
    required this.cancelled,
    required this.checkpoint,
  }) : entries = List<LocalMatchSongEntry>.unmodifiable(entries),
       errors = List<String>.unmodifiable(errors);

  final List<LocalMatchSongEntry> entries;
  final List<String> errors;
  final bool cancelled;
  final AndroidSafScanCheckpoint? checkpoint;
}

/// 目录只枚举一次并落到同一作业索引，随后按128行批次处理CUE和普通音频。
/// 成功、异常与暂停均释放索引，不保留整树Dart元数据或暂停数据库资源。
class AndroidSafLocalMatchGetInfosUseCase {
  AndroidSafLocalMatchGetInfosUseCase({
    required this._treePort,
    required this._contentPort,
    required this._audioMetadataPort,
    Future<SafScanIndex> Function()? indexFactory,
  }) : _indexFactory = indexFactory ?? SafScanIndex.create;

  final AndroidSafTreePort _treePort;
  final AndroidSafContentPort _contentPort;
  final AndroidSafAudioMetadataPort _audioMetadataPort;
  final Future<SafScanIndex> Function() _indexFactory;
  static const int _maxCueBytes = 1024 * 1024;
  static const int _entryBatchSize = 64;

  Future<AndroidSafLocalMatchGetInfosResult> run({
    required AndroidSafTreeToken rootTree,
    AndroidSafScanCheckpoint? checkpoint,
    LocalMatchCancellationToken? cancellationToken,
    LocalMatchGetInfosProgressCallback? onProgress,
    LocalMatchSongEntryBatchCallback? onEntries,
    bool collectEntries = true,
  }) async {
    if (checkpoint != null && checkpoint.rootTreeUri != rootTree.uri) {
      throw ArgumentError('checkpoint与当前rootTree不匹配');
    }
    final token = cancellationToken ?? LocalMatchCancellationToken();
    var stage = checkpoint?.stage ?? AndroidSafScanStage.cueParsing;
    var lastCueId = checkpoint?.lastCueId ?? 0;
    var lastAudioId = checkpoint?.lastAudioId ?? 0;
    var processedCue = checkpoint?.processedCueFileCount ?? 0;
    var processedAudio = checkpoint?.processedAudioFileCount ?? 0;
    final errors = <String>[];
    final entries = <LocalMatchSongEntry>[];
    final pendingEntries = <LocalMatchSongEntry>[];
    final cache = _AndroidSafRunCache();
    SafScanIndex? ownedIndex;

    Future<void> flushEntries() async {
      if (pendingEntries.isEmpty) return;
      final batch = List<LocalMatchSongEntry>.unmodifiable(pendingEntries);
      pendingEntries.clear();
      await onEntries?.call(batch);
    }

    Future<void> publishEntries(List<LocalMatchSongEntry> values) async {
      for (final entry in values) {
        if (collectEntries) entries.add(entry);
        if (onEntries != null) {
          pendingEntries.add(entry);
          if (pendingEntries.length == _entryBatchSize) await flushEntries();
        }
      }
    }

    Future<AndroidSafLocalMatchGetInfosResult> finish(bool cancelled) async {
      await flushEntries();
      onProgress?.call(
        const LocalMatchGetInfosProgress(text: '', value: 0, maxValue: 0),
      );
      return AndroidSafLocalMatchGetInfosResult(
        entries: entries,
        errors: errors,
        cancelled: cancelled,
        checkpoint: cancelled
            ? AndroidSafScanCheckpoint(
                rootTreeUri: rootTree.uri,
                stage: stage,
                lastCueId: lastCueId,
                lastAudioId: lastAudioId,
                processedCueFileCount: processedCue,
                processedAudioFileCount: processedAudio,
              )
            : null,
      );
    }

    onProgress?.call(
      const LocalMatchGetInfosProgress(text: '遍历文件...', value: 0, maxValue: 0),
    );
    try {
      _throwIfCancelled(token);
      final index = ownedIndex = await _indexFactory();
      await index.addRoot(rootTree.uri);
      await _buildIndex(
        index,
        token: token,
        errors: errors,
        onProgress: onProgress,
      );
      final cueCount = await index.count(SafIndexedKind.cue);
      final audioCount = await index.count(SafIndexedKind.audio);
      final total = cueCount + audioCount;

      // 暂停索引已删除，恢复只重放排除效果，不重复发布旧歌曲与旧错误。
      // 外部目录改变时不承诺跨恢复快照，延续现有暂停合同。
      if (lastCueId > 0 || stage == AndroidSafScanStage.audioParsing) {
        await for (final batch in index.files(
          SafIndexedKind.cue,
          throughId: stage == AndroidSafScanStage.cueParsing ? lastCueId : null,
        )) {
          for (final file in batch) {
            _throwIfCancelled(token);
            try {
              await _processExternalCue(
                file: file,
                rootTree: rootTree,
                index: index,
                cache: cache,
                token: token,
                errors: <String>[],
              );
            } on _AndroidSafScanCancelled {
              rethrow;
            } on SafScanIndexException {
              rethrow;
            } on Exception {
              // 上次已报告并完成计数的坏CUE不再次报告，也不排除关联音频。
            } finally {
              cache.clear();
            }
          }
        }
      }
      while (true) {
        final cueStage = stage == AndroidSafScanStage.cueParsing;
        await for (final batch in index.files(
          cueStage ? SafIndexedKind.cue : SafIndexedKind.audio,
          afterId: cueStage ? lastCueId : lastAudioId,
        )) {
          for (final file in batch) {
            _throwIfCancelled(token);
            final completed = cueStage
                ? processedCue
                : cueCount + processedAudio;
            final text = cueStage
                ? '解析cue${file.displayName}...'
                : '解析歌曲文件${file.displayName}...';
            onProgress?.call(
              LocalMatchGetInfosProgress(
                text: text,
                value: completed,
                maxValue: total,
              ),
            );
            _throwIfCancelled(token);
            List<LocalMatchSongEntry> produced = const [];
            try {
              produced = cueStage
                  ? await _processExternalCue(
                      file: file,
                      rootTree: rootTree,
                      index: index,
                      cache: cache,
                      token: token,
                      errors: errors,
                    )
                  : await _processAudio(
                      file: file,
                      rootTree: rootTree,
                      index: index,
                      cache: cache,
                      token: token,
                      errors: errors,
                    );
            } on _AndroidSafScanCancelled {
              rethrow;
            } on SafScanIndexException {
              rethrow;
            } on Exception catch (error) {
              errors.add('${file.uri}: ${error.runtimeType}: $error');
            } finally {
              cache.clear();
            }
            // 只有文件读取/解析可以逐项隔离；消费者失败必须终止整个作业，
            // 否则已交付部分会被误报为坏歌曲并继续运行，最终还可能返回“成功”。
            await publishEntries(produced);
            if (cueStage) {
              processedCue += 1;
              lastCueId = file.id;
            } else {
              processedAudio += 1;
              lastAudioId = file.id;
            }
            onProgress?.call(
              LocalMatchGetInfosProgress(
                text: text,
                value: completed + 1,
                maxValue: total,
              ),
            );
          }
        }
        if (!cueStage) break;
        stage = AndroidSafScanStage.audioParsing;
      }
      return await finish(false);
    } on _AndroidSafScanCancelled {
      return await finish(true);
    } finally {
      cache.clear();
      await ownedIndex?.close();
    }
  }

  Future<void> _buildIndex(
    SafScanIndex index, {
    required LocalMatchCancellationToken token,
    required List<String> errors,
    LocalMatchGetInfosProgressCallback? onProgress,
  }) async {
    var visitedRows = 0;
    while (true) {
      _throwIfCancelled(token);
      final directory = await index.nextDirectory();
      if (directory == null) return;
      await index.markDirectoryScanned(directory.id);
      final iterator = StreamIterator(
        _treePort.listChildren(uri: directory.uri),
      );
      try {
        while (true) {
          _throwIfCancelled(token);
          final bool available;
          try {
            available = await iterator.moveNext();
          } on Exception catch (error) {
            errors.add('${directory.uri}: ${error.runtimeType}: $error');
            break;
          }
          _throwIfCancelled(token);
          if (!available) break;
          final children = <AndroidSafTreeEntry>[...iterator.current]
            ..sort((a, b) {
              final order = a.displayName.compareTo(b.displayName);
              return order != 0 ? order : a.uri.compareTo(b.uri);
            });
          for (final child in children) {
            if (!child.isDirectory && !child.isFile) {
              errors.add('目录项既不是文件也不是目录：${child.displayName} (${child.uri})');
            }
          }
          // 索引写入故障不能被provider错误隔离吞掉，必须终止整个作业。
          await index.addChildren(directory.relativePath, children);
          visitedRows += children.length;
          // 建索引期间总量未知，沿用不确定进度；每块结束反馈一次，避免大树无响应感。
          onProgress?.call(
            LocalMatchGetInfosProgress(
              text: '遍历文件...',
              value: visitedRows,
              maxValue: 0,
            ),
          );
        }
      } finally {
        await iterator.cancel();
      }
    }
  }

  Future<List<LocalMatchSongEntry>> _processExternalCue({
    required SafIndexedFile file,
    required AndroidSafTreeToken rootTree,
    required SafScanIndex index,
    required _AndroidSafRunCache cache,
    required LocalMatchCancellationToken token,
    required List<String> errors,
  }) async {
    _throwIfCancelled(token);
    final String cueText = readUnknownEncoding(
      data: await _contentPort.readBytes(file.uri, maxBytes: _maxCueBytes),
    );
    _throwIfCancelled(token);
    final CueData cue = parseCue(cuePath: file.uri, data: cueText);
    final _AndroidSafResolvedCueFiles resolved = await _resolveCueFiles(
      cue: cue,
      cueFileRelativePath: file.relativePath,
      index: index,
      token: token,
    );
    await _warmupDurationCache(
      resolved.referencedAudioUris,
      cache,
      token: token,
      errors: errors,
    );
    _throwIfCancelled(token);
    // 只有整份 CUE 成功转换后才排除其音频；缺少 INDEX 等格式错误时，
    // 关联歌曲仍须进入后面的普通音频扫描，不能因提前读取过时长而消失。
    final entries = cue
        .toSongInfos(
          durationResolver: (String uri) => cache.durations[uri],
          audioPathResolver: resolved.resolve,
          audioExistsChecker: resolved.containsUri,
        )
        .map(
          (SongInfo song) => LocalMatchSongEntry(
            songInfo: song,
            rootPath: rootTree.uri,
            safRelativePath: resolved.displayPathFor(song.path),
            displayPath: buildAndroidSafDisplayPath(
              treeLabel: rootTree.displayName ?? '',
              relativePath: resolved.displayPathFor(song.path) ?? '',
            ),
          ),
        )
        .toList(growable: false);
    await index.excludeAudio(resolved.referencedAudioUris);
    return entries;
  }

  Future<List<LocalMatchSongEntry>> _processAudio({
    required SafIndexedFile file,
    required AndroidSafTreeToken rootTree,
    required SafScanIndex index,
    required _AndroidSafRunCache cache,
    required LocalMatchCancellationToken token,
    required List<String> errors,
  }) async {
    if (file.excluded) {
      return const <LocalMatchSongEntry>[];
    }
    _throwIfCancelled(token);
    final AndroidSafAudioMetadata metadata = await _readAudioMetadata(
      uri: file.uri,
      nameHint: file.displayName,
      cache: cache,
    );
    _throwIfCancelled(token);
    cache.durations[file.uri] = metadata.durationMs;

    final String? embeddedCue = metadata.cuesheet;
    if (embeddedCue != null && embeddedCue.trim().isNotEmpty) {
      final CueData cue = parseCue(cuePath: file.uri, data: embeddedCue);
      final _AndroidSafResolvedCueFiles resolved = await _resolveCueFiles(
        cue: cue,
        cueFileRelativePath: file.relativePath,
        index: index,
        token: token,
      );
      await _warmupDurationCache(
        resolved.referencedAudioUris,
        cache,
        token: token,
        errors: errors,
      );
      _throwIfCancelled(token);
      return cue
          .toSongInfos(
            durationResolver: (String uri) => cache.durations[uri],
            audioPathResolver: resolved.resolve,
            audioExistsChecker: resolved.containsUri,
          )
          .map(
            (SongInfo song) => LocalMatchSongEntry(
              songInfo: song,
              rootPath: rootTree.uri,
              safRelativePath: resolved.displayPathFor(song.path),
              displayPath: buildAndroidSafDisplayPath(
                treeLabel: rootTree.displayName ?? '',
                relativePath: resolved.displayPathFor(song.path) ?? '',
              ),
            ),
          )
          .toList(growable: false);
    }

    return <LocalMatchSongEntry>[
      LocalMatchSongEntry(
        songInfo: SongInfo(
          source: Source.local,
          path: file.uri,
          title: metadata.title,
          artist: _splitArtist(metadata.artist),
          album: metadata.album,
          durationMs: metadata.durationMs,
          id: metadata.trackNumber?.toString(),
        ),
        rootPath: rootTree.uri,
        safRelativePath: file.relativePath,
        displayPath: buildAndroidSafDisplayPath(
          treeLabel: rootTree.displayName ?? '',
          relativePath: file.relativePath,
        ),
      ),
    ];
  }

  Future<_AndroidSafResolvedCueFiles> _resolveCueFiles({
    required CueData cue,
    required String cueFileRelativePath,
    required SafScanIndex index,
    required LocalMatchCancellationToken token,
  }) async {
    final uriByFile = <CueAudioFile, String?>{};
    final displayPathByUri = <String, String>{};
    for (final audioFile in cue.files) {
      _throwIfCancelled(token);
      final match = await index.resolveAudio(
        cueFileRelativePath,
        audioFile.filename,
      );
      _throwIfCancelled(token);
      uriByFile[audioFile] = match?.uri;
      if (match != null) displayPathByUri[match.uri] = match.relativePath;
    }
    return _AndroidSafResolvedCueFiles(uriByFile, displayPathByUri);
  }

  Future<void> _warmupDurationCache(
    Iterable<String> audioUris,
    _AndroidSafRunCache cache, {
    required LocalMatchCancellationToken token,
    required List<String> errors,
  }) async {
    for (final String uri in audioUris) {
      if (cache.durations.containsKey(uri)) {
        continue;
      }
      _throwIfCancelled(token);
      try {
        final AndroidSafAudioMetadata metadata = await _readAudioMetadata(
          uri: uri,
          nameHint: cache.metadata[uri]?.nameHint,
          cache: cache,
        );
        cache.durations[uri] = metadata.durationMs;
      } on Exception catch (error) {
        cache.durations[uri] = null;
        errors.add('读取 CUE 关联音频时长失败 $uri: ${error.runtimeType}: $error');
      }
    }
  }

  Future<AndroidSafAudioMetadata> _readAudioMetadata({
    required String uri,
    required String? nameHint,
    required _AndroidSafRunCache cache,
  }) async {
    final AndroidSafAudioMetadata? cached = cache.metadata[uri];
    if (cached != null) {
      return cached;
    }
    final AndroidSafAudioMetadata metadata = await _audioMetadataPort
        .readMetadata(uri: uri, nameHint: nameHint);
    cache.metadata[uri] = metadata;
    return metadata;
  }

  SongArtist? _splitArtist(String? artistText) {
    if (artistText == null || artistText.trim().isEmpty) {
      return null;
    }
    final List<String> values = artistText
        .split('/')
        .map((String item) => item.trim())
        .where((String item) => item.isNotEmpty)
        .toList(growable: false);
    return values.isEmpty ? null : SongArtist(values);
  }
}

final class _AndroidSafRunCache {
  final Map<String, AndroidSafAudioMetadata> metadata =
      <String, AndroidSafAudioMetadata>{};
  final Map<String, int?> durations = <String, int?>{};
  void clear() {
    metadata.clear();
    durations.clear();
  }
}

final class _AndroidSafResolvedCueFiles {
  _AndroidSafResolvedCueFiles(this._uriByFile, this._displayPathByUri)
    : referencedAudioUris = _uriByFile.values.whereType<String>().toSet();

  final Map<CueAudioFile, String?> _uriByFile;

  /// 音频 URI → 可读位置（树内相对路径）。展示层不允许解析 URI，所以在扫描阶段
  /// 就按 CUE 声明的相对引用把可读文本算好，随条目一起交给界面。
  final Map<String, String> _displayPathByUri;
  final Set<String> referencedAudioUris;

  String? resolve(CueData _, CueAudioFile file) => _uriByFile[file];

  String? displayPathFor(String? uri) {
    final String text = uri?.trim() ?? '';
    return text.isEmpty ? null : _displayPathByUri[text];
  }

  bool containsUri(String uri) => referencedAudioUris.contains(uri);
}

final class _AndroidSafScanCancelled implements Exception {
  const _AndroidSafScanCancelled();
}

void _throwIfCancelled(LocalMatchCancellationToken token) {
  if (token.isCancelled) {
    throw const _AndroidSafScanCancelled();
  }
}
