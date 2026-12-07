import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../../translate/translation_options.dart';
import 'package:lddc_lyrics_core/lddc_lyrics_core.dart';
import '../../translate/translation_progress.dart';
import '../http_transport.dart';
import '../json_api_reader.dart';
import 'translate_http_client.dart';
import 'translate_http_client_stub.dart'
    if (dart.library.io) 'translate_http_client_io.dart'
    if (dart.library.html) 'translate_http_client_web.dart'
    as client_factory;

/// OpenAI 文本翻译请求执行器。
typedef OpenAiRequestExecutor =
    Future<String> Function({
      required String baseUrl,
      required String apiKey,
      required String model,
      required OpenAiProfile profile,
      required String prompt,
      required int totalLines,
      OpenAiTranslationProgressCallback? onProgress,
    });

/// OpenAI 请求执行器实现：负责聊天接口请求与响应解包。
class OpenAiRequestExecutorImpl {
  OpenAiRequestExecutorImpl({
    TranslateHttpClient? client,
    this._timeout = const Duration(seconds: 120),
    this._userAgent = 'LDDC-Flutter',
    this._streamLimits = (
      event: 512 * 1024,
      line: 128 * 1024,
      output: 4 * 1024 * 1024,
    ),
  }) : _client = client ?? client_factory.createDefaultTranslateHttpClient();

  final TranslateHttpClient _client;
  final Duration _timeout;
  final String _userAgent;
  // 大小均按解码后的 UTF-16 代码单元计算，分别约束协议缓冲、尾行及最终译文。
  final ({int event, int line, int output}) _streamLimits;
  static final RegExp _lineBreak = RegExp(r'[\r\n]');

  Future<void> close() => _client.close();

  Future<String> execute({
    required String baseUrl,
    required String apiKey,
    required String model,
    required OpenAiProfile profile,
    required String prompt,
    int totalLines = 0,
    OpenAiTranslationProgressCallback? onProgress,
  }) async {
    if (onProgress != null) {
      final content = await _executeStream(
        baseUrl: baseUrl,
        apiKey: apiKey,
        model: model,
        profile: profile,
        prompt: prompt,
        totalLines: totalLines,
        onProgress: onProgress,
      );
      if (content != null) {
        return content;
      }
      // 仅在确认流式能力不可用后回退，完整响应期间显示不确定进度。
      onProgress(
        OpenAiTranslationProgress(
          completedLines: 0,
          totalLines: totalLines,
          isIndeterminate: true,
        ),
      );
    }
    return _executeBuffered(
      baseUrl: baseUrl,
      apiKey: apiKey,
      model: model,
      profile: profile,
      prompt: prompt,
    );
  }

  Future<String> _executeBuffered({
    required String baseUrl,
    required String apiKey,
    required String model,
    required OpenAiProfile profile,
    required String prompt,
  }) async {
    final Map<String, Object?> body = <String, Object?>{
      'model': model,
      'messages': <Map<String, String>>[
        <String, String>{'role': 'user', 'content': prompt},
      ],
      'stream': false,
    };
    _applyDisableThinkingFields(profile, body);

    final TranslateHttpResponse response = await _client.post(
      uri: _buildEndpoint(baseUrl),
      headers: <String, String>{
        'Authorization': 'Bearer $apiKey',
        'Content-Type': 'application/json',
        'User-Agent': _userAgent,
        'Accept-Charset': 'utf-8',
        'Accept-Encoding': 'gzip',
      },
      body: Uint8List.fromList(utf8.encode(jsonEncode(body))),
      timeout: _timeout,
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw LddcTranslateException('OpenAI 翻译请求失败: ${response.statusCode}');
    }

    final Map<String, Object?> payload = asJsonMap(
      decodeJsonBody(
        response.body,
        onParseError: () => const LddcTranslateException('OpenAI 翻译响应解析失败'),
      ),
    );
    final List<Object?> choices = asJsonList(payload['choices']);
    if (choices.isEmpty) {
      throw const LddcTranslateException('OpenAI 翻译响应缺少 choices');
    }
    final Map<String, Object?> message = asJsonMap(
      asJsonMap(choices.first)['message'],
    );
    final String? content = message['content']?.toString();
    if (content == null) {
      throw const LddcTranslateException('OpenAI 翻译响应缺少 content');
    }
    return content;
  }

  Future<String?> _executeStream({
    required String baseUrl,
    required String apiKey,
    required String model,
    required OpenAiProfile profile,
    required String prompt,
    required int totalLines,
    required OpenAiTranslationProgressCallback onProgress,
  }) async {
    final Map<String, Object?> body = <String, Object?>{
      'model': model,
      'messages': <Map<String, String>>[
        <String, String>{'role': 'user', 'content': prompt},
      ],
      'stream': true,
    };
    _applyDisableThinkingFields(profile, body);

    final uri = _buildEndpoint(baseUrl);
    final requestBody = Uint8List.fromList(utf8.encode(jsonEncode(body)));
    final HttpTransportStreamResponse response;
    try {
      response = await _client.postStream(
        uri: uri,
        headers: <String, String>{
          'Authorization': 'Bearer $apiKey',
          'Content-Type': 'application/json',
          'User-Agent': _userAgent,
          'Accept-Charset': 'utf-8',
          'Accept': 'text/event-stream',
        },
        body: requestBody,
        timeout: _timeout,
      );
    } on UnsupportedError {
      // 适配器用此异常表示无法提供流式请求。读取正文和进度回调的异常须原样传播。
      return null;
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final String bodyText = await _readStreamText(response.body);
      if (_looksLikeStreamUnsupported(response.statusCode, bodyText)) {
        // 只有服务端明确表示流式能力不可用时才回落普通请求。
        // 鉴权、模型名、额度等真实错误必须继续抛出，避免把配置问题伪装成成功。
        return null;
      }
      throw LddcTranslateException(
        'OpenAI 流式翻译请求失败: ${response.statusCode}'
        '${bodyText.trim().isEmpty ? '' : ' $bodyText'}',
      );
    }

    final StringBuffer content = StringBuffer();
    final StringBuffer pendingLine = StringBuffer();
    final RegExp indexedLine = RegExp(r'^\s*\d+\|');
    int completedLines = 0;
    int reportedLines = 0;
    await for (final String data in _sseDataEvents(response.body)) {
      if (data.trim() == '[DONE]') {
        break;
      }
      final Object? decoded = jsonDecode(data);
      if (decoded is! Map<String, Object?>) {
        continue;
      }
      final Object? error = decoded['error'];
      if (error != null) {
        throw LddcTranslateException('OpenAI 流式翻译返回错误: $error');
      }
      final List<Object?> choices = asJsonList(decoded['choices']);
      if (choices.isEmpty) {
        continue;
      }
      final Map<String, Object?> choice = asJsonMap(choices.first);
      if (choice['finish_reason'] == 'error') {
        throw const LddcTranslateException('OpenAI 流式翻译被服务端中断');
      }
      final Object? deltaRaw = choice['delta'];
      if (deltaRaw is! Map<String, Object?>) {
        continue;
      }
      final Map<String, Object?> delta = deltaRaw;
      final String? chunk = delta['content']?.toString();
      if (chunk == null || chunk.isEmpty) {
        continue;
      }
      if (content.length + chunk.length > _streamLimits.output) {
        throw const LddcTranslateException('OpenAI 流式译文超过总大小限制');
      }
      content.write(chunk);
      // 只扫描新chunk和未结束的一行，避免每个事件重新复制/扫描整个已接收输出。
      final parts = chunk.split('\n');
      for (var i = 0; i < parts.length; i++) {
        final part = parts[i];
        if (pendingLine.length + part.length > _streamLimits.line) {
          throw const LddcTranslateException('OpenAI 流式单行译文超过大小限制');
        }
        pendingLine.write(part);
        if (i < parts.length - 1) {
          if (indexedLine.hasMatch(pendingLine.toString())) completedLines++;
          pendingLine.clear();
        }
      }
      final int completed = completedLines.clamp(0, totalLines);
      if (completed > reportedLines) {
        reportedLines = completed;
        onProgress(
          OpenAiTranslationProgress(
            completedLines: reportedLines,
            totalLines: totalLines,
            isIndeterminate: false,
          ),
        );
      }
    }
    final int finalCompleted =
        (completedLines +
                (indexedLine.hasMatch(pendingLine.toString()) ? 1 : 0))
            .clamp(0, totalLines);
    if (finalCompleted > reportedLines) {
      onProgress(
        OpenAiTranslationProgress(
          completedLines: finalCompleted,
          totalLines: totalLines,
          isIndeterminate: false,
        ),
      );
    }
    return content.toString();
  }

  static Uri _buildEndpoint(String baseUrl) {
    final String normalized = baseUrl.trim().replaceFirst(RegExp(r'/+$'), '');
    return Uri.parse('$normalized/chat/completions');
  }

  /// 供应商私有字段只由请求执行器维护，宿主设置页不再复制网络协议策略。
  static void _applyDisableThinkingFields(
    OpenAiProfile profile,
    Map<String, Object?> body,
  ) {
    switch (profile) {
      case OpenAiProfile.custom || OpenAiProfile.kimi:
        return;
      case OpenAiProfile.openRouter:
        body['reasoning'] = <String, Object?>{
          'effort': 'none',
          'exclude': true,
        };
      case OpenAiProfile.siliconFlow:
        body['enable_thinking'] = false;
      case OpenAiProfile.deepSeek:
        body['thinking'] = <String, Object?>{'type': 'disabled'};
    }
  }

  Stream<String> _sseDataEvents(Stream<List<int>> bytes) async* {
    const eventTooLarge = LddcTranslateException('OpenAI 流式事件超过大小限制');
    final int limit = _streamLimits.event;
    final data = StringBuffer();
    bool hasData = false;
    int lineLength = 0;
    // 在 LineSplitter 之前检查跨分片的行长，避免它为没有换行的输入一直累积。
    final chunks = utf8.decoder.bind(bytes).map((chunk) {
      int start = 0;
      for (final match in _lineBreak.allMatches(chunk)) {
        if (lineLength + match.start - start > limit) {
          throw eventTooLarge;
        }
        lineLength = 0;
        start = match.end;
      }
      lineLength += chunk.length - start;
      if (lineLength > limit) {
        throw eventTooLarge;
      }
      return chunk;
    });
    await for (final String line in chunks.transform(const LineSplitter())) {
      if (line.isEmpty) {
        if (hasData) {
          final event = data.toString();
          data.clear();
          hasData = false;
          yield event;
        }
        continue;
      }
      if (line.startsWith('data:')) {
        final value = line.substring(5).trimLeft();
        final separatorLength = hasData ? 1 : 0;
        if (data.length + separatorLength + value.length > limit) {
          throw eventTooLarge;
        }
        if (hasData) {
          data.write('\n');
        }
        data.write(value);
        hasData = true;
      }
    }
    if (hasData) {
      yield data.toString();
    }
  }

  Future<String> _readStreamText(Stream<List<int>> bytes) async {
    final text = StringBuffer();
    await for (final chunk in utf8.decoder.bind(bytes)) {
      if (text.length + chunk.length > _streamLimits.event) {
        throw const LddcTranslateException('OpenAI 流式错误正文超过大小限制');
      }
      text.write(chunk);
    }
    return text.toString();
  }

  static bool _looksLikeStreamUnsupported(int statusCode, String bodyText) {
    if (statusCode != 400 && statusCode != 404 && statusCode != 422) {
      return false;
    }
    final String normalized = bodyText.toLowerCase();
    return (normalized.contains('stream') || normalized.contains('sse')) &&
        (normalized.contains('not support') ||
            normalized.contains('unsupported') ||
            normalized.contains('not implemented'));
  }
}
