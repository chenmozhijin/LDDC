import 'package:flutter/services.dart';

import 'package:lddc_lyrics_runtime/lddc_lyrics_runtime.dart';

export 'package:lddc_lyrics_runtime/lddc_lyrics_runtime.dart'
    show
        AndroidSafPersistedTree,
        AndroidSafTreeEntry,
        AndroidSafTreePort,
        AndroidSafTreeToken,
        AndroidSafWriteDocumentResult;

/// 通过 MethodChannel 调用 Android SAF 目录能力。
class AndroidSafTreeAdapter implements AndroidSafTreePort {
  const AndroidSafTreeAdapter({
    MethodChannel? channel,
    MethodChannel? contentChannel,
  }) : _channel = channel ?? _defaultChannel,
       _contentChannel = contentChannel ?? _defaultContentChannel;

  static const MethodChannel _defaultChannel = MethodChannel(
    'lddc/android_saf_tree',
  );

  final MethodChannel _channel;
  static const _defaultContentChannel = MethodChannel(
    'lddc/android_saf_content',
  );
  final MethodChannel _contentChannel;

  @override
  Future<AndroidSafTreeToken> pickTree({String? initialUri}) async {
    final Map<Object?, Object?>? result = await _channel
        .invokeMapMethod<Object?, Object?>('pickTree', <String, Object?>{
          'initialUri': initialUri,
        });
    if (result == null) {
      throw StateError('Android SAF 目录选择失败：返回结果为空');
    }
    final Object? uriRaw = result['uri'];
    if (uriRaw is! String || uriRaw.trim().isEmpty) {
      throw StateError('Android SAF 目录选择失败：uri 字段缺失');
    }
    // picker 回调只返回授权 URI，显示名查询在共享 SAF 后台队列完成。
    final name = await _contentChannel.invokeMethod<String>(
      'queryDisplayName',
      <String, Object?>{'uri': uriRaw, 'tree': true},
    );
    return AndroidSafTreeToken(uri: uriRaw, displayName: name);
  }

  @override
  Future<void> persistTreePermission(String uri) async {
    await _channel.invokeMethod<void>(
      'persistTreePermission',
      <String, Object?>{'uri': uri},
    );
  }

  @override
  Future<List<AndroidSafPersistedTree>> listPersistedTrees() async {
    final List<Object?>? result = await _channel.invokeListMethod<Object?>(
      'listPersistedTrees',
    );
    if (result == null) {
      return const <AndroidSafPersistedTree>[];
    }
    return result.map(_parsePersistedTree).toList(growable: false);
  }

  @override
  Future<void> releaseTreePermission(String uri) => _channel.invokeMethod<void>(
    'releaseTreePermission',
    <String, Object?>{'uri': uri},
  );

  @override
  Stream<List<AndroidSafTreeEntry>> listChildren({
    required String uri,
    int chunkSize = 128,
  }) async* {
    if (chunkSize < 1 || chunkSize > 512) {
      throw RangeError.range(chunkSize, 1, 512, 'chunkSize');
    }
    final int? session;
    try {
      session = await _channel.invokeMethod<int>(
        'openDirectory',
        <String, Object?>{'uri': uri},
      );
    } on PlatformException catch (error) {
      if (error.code == 'file_not_found') {
        throw AndroidSafDirectoryNotFoundException(uri);
      }
      rethrow;
    }
    if (session == null || session <= 0) {
      throw StateError('Android SAF 目录会话缺少有效标识');
    }
    bool failed = false;
    try {
      while (true) {
        final entries = await _channel.invokeListMethod<Object?>(
          'nextDirectoryChunk',
          <String, Object?>{'session': session, 'limit': chunkSize},
        );
        if (entries == null) break;
        if (entries.length > chunkSize) {
          throw StateError('Android SAF 目录分块超过请求上限');
        }
        yield List<AndroidSafTreeEntry>.unmodifiable(
          entries.map(_parseTreeEntry),
        );
      }
    } catch (_) {
      failed = true;
      rethrow;
    } finally {
      // await-for 的 break/return 同样执行这里；清理错误不能覆盖原始读取错误。
      try {
        await _channel.invokeMethod<void>('closeDirectory', {
          'session': session,
        });
      } catch (_) {
        if (!failed) rethrow;
      }
    }
  }

  @override
  Future<AndroidSafWriteDocumentResult> writeDocument({
    required String treeUri,
    required List<String> directorySegments,
    required String displayName,
    required String mimeType,
    required Uint8List bytes,
  }) async {
    final Map<Object?, Object?>? result = await _channel
        .invokeMapMethod<Object?, Object?>('writeDocument', <String, Object?>{
          'treeUri': treeUri,
          // 目录层级在原生侧逐级定位/创建，避免每首歌多一次通道往返。
          'directorySegments': directorySegments,
          'displayName': displayName,
          'mimeType': mimeType,
          'bytes': bytes,
        });
    if (result == null) {
      throw StateError('Android SAF 写入文档失败：返回结果为空');
    }
    final String uri = _requiredString(result, 'uri', '写入文档结果');
    final String resultDisplayName =
        _stringOrNull(result['displayName'], 'displayName') ?? displayName;
    return AndroidSafWriteDocumentResult(
      uri: uri,
      displayName: resultDisplayName,
    );
  }

  AndroidSafPersistedTree _parsePersistedTree(Object? value) {
    if (value is! Map<Object?, Object?>) {
      throw StateError('Android SAF 持久授权项类型错误');
    }
    final String uri = _requiredString(value, 'uri', '持久授权项');
    return AndroidSafPersistedTree(
      uri: uri,
      displayName: _stringOrNull(value['displayName'], 'displayName'),
      persistedTimeMs:
          _nonNegativeInt(value['persistedTimeMs'], 'persistedTimeMs') ?? 0,
      readable: _boolOrFalse(value['readable'], 'readable'),
      writable: _boolOrFalse(value['writable'], 'writable'),
    );
  }

  AndroidSafTreeEntry _parseTreeEntry(Object? value) {
    if (value is! Map<Object?, Object?>) {
      throw StateError('Android SAF 目录子项类型错误');
    }
    final String uri = _requiredString(value, 'uri', '目录子项');
    final String displayName = _requiredString(value, 'displayName', '目录子项');
    return AndroidSafTreeEntry(
      uri: uri,
      displayName: displayName,
      mimeType: _stringOrNull(value['mimeType'], 'mimeType'),
      isDirectory: _boolOrFalse(value['isDirectory'], 'isDirectory'),
      isFile: _boolOrFalse(value['isFile'], 'isFile'),
      sizeBytes: _nonNegativeInt(value['sizeBytes'], 'sizeBytes'),
      lastModifiedMs: _nonNegativeInt(
        value['lastModifiedMs'],
        'lastModifiedMs',
      ),
    );
  }

  String _requiredString(
    Map<Object?, Object?> value,
    String field,
    String context,
  ) {
    final String? parsed = _stringOrNull(value[field], field);
    if (parsed == null) {
      throw StateError('Android SAF $context 缺少 $field');
    }
    return parsed;
  }

  String? _stringOrNull(Object? value, String field) {
    if (value == null) {
      return null;
    }
    if (value is! String) {
      throw StateError('Android SAF $field 字段类型错误');
    }
    final String normalized = value.trim();
    return normalized.isEmpty ? null : normalized;
  }

  bool _boolOrFalse(Object? value, String field) {
    if (value == null) {
      return false;
    }
    if (value is! bool) {
      throw StateError('Android SAF $field 字段类型错误');
    }
    return value;
  }

  int? _nonNegativeInt(Object? value, String field) {
    if (value == null) {
      return null;
    }
    if (value is! int || value < 0) {
      throw StateError('Android SAF $field 字段必须是非负整数');
    }
    return value;
  }
}
