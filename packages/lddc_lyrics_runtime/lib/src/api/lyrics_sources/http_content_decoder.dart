import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:brotli/brotli.dart' as brotli;

import '../http_transport.dart';
import 'http_zlib_decoder_portable.dart'
    if (dart.library.io) 'http_zlib_decoder_io.dart'
    as zlib_decoder;

/// 按 HTTP `Content-Encoding` 对响应体做解码。
Uint8List decodeHttpBody(
  Uint8List body,
  Map<String, String> headers, {
  int maxBytes = defaultHttpResponseBytes,
}) {
  _checkLength(body.length, maxBytes);
  final String? encodingValue = _readHeader(headers, 'content-encoding');
  if (encodingValue == null || encodingValue.trim().isEmpty) {
    return body;
  }

  Uint8List decoded = body;
  final List<String> encodings = encodingValue
      .split(',')
      .map((String value) => value.trim().toLowerCase())
      .where((String value) => value.isNotEmpty && value != 'identity')
      .toList(growable: false);

  // HTTP 头里的 Content-Encoding 记录的是“压缩时的应用顺序”。
  // 解码时必须反过来剥离，否则 `gzip, br` 这类多重编码会先拿 gzip
  // 去解最外层的 br 数据，导致线上响应偶发解析失败。
  for (final String encoding in encodings.reversed) {
    switch (encoding) {
      case 'gzip':
      case 'x-gzip':
        final output = _LimitedOutput(maxBytes);
        zlib_decoder.decodeZlib(decoded, output, gzip: true);
        decoded = output.getBytes();
      case 'deflate':
        final output = _LimitedOutput(maxBytes);
        zlib_decoder.decodeZlib(decoded, output, gzip: false);
        decoded = output.getBytes();
      case 'br':
        decoded = decodeBrotliBody(decoded, maxBytes: maxBytes);
      default:
        throw FormatException('不支持的 Content-Encoding: $encoding');
    }
  }
  return decoded;
}

Uint8List decodeBrotliBody(
  Uint8List body, {
  int maxBytes = defaultHttpResponseBytes,
}) {
  _checkLength(body.length, maxBytes);
  final output = _LimitedOutput(maxBytes);
  // Brotli 0.6.0 先收齐压缩数据，关闭输入时每次输出至多一个 16 KiB 块。
  // 这里在接纳每块前检查上限，并把重复使用的输出块复制到结果缓冲。
  const brotli.BrotliDecoder().startChunkedConversion(output)
    ..add(body)
    ..close();
  return output.getBytes();
}

void _checkLength(int length, int maxBytes) {
  if (length > maxBytes) {
    throw HttpResponseTooLargeException(maxBytes);
  }
}

/// 每层编码分别检查长度，超限时在既有解码器继续写出前立即结束。
class _LimitedOutput extends OutputMemoryStream implements ByteConversionSink {
  _LimitedOutput(this.maxBytes)
    : super(
        size: maxBytes < OutputMemoryStream.defaultBufferSize
            ? maxBytes
            : OutputMemoryStream.defaultBufferSize,
      );

  final int maxBytes;

  @override
  void add(List<int> data) => writeBytes(data);

  @override
  void addSlice(List<int> chunk, int start, int end, bool isLast) {
    writeBytes(
      chunk is Uint8List
          ? Uint8List.sublistView(chunk, start, end)
          : chunk.sublist(start, end),
    );
  }

  @override
  void writeBytes(List<int> bytes, {int? length}) {
    _checkLength(this.length + (length ?? bytes.length), maxBytes);
    super.writeBytes(bytes, length: length);
  }

  @override
  void writeByte(int value) {
    _checkLength(length + 1, maxBytes);
    super.writeByte(value);
  }

  @override
  void writeStream(InputStream stream) {
    _checkLength(length + stream.length, maxBytes);
    super.writeStream(stream);
  }

  @override
  void writeBackReference(int distance, int count) {
    _checkLength(length + count, maxBytes);
    super.writeBackReference(distance, count);
  }
}

String? _readHeader(Map<String, String> headers, String key) {
  if (headers.containsKey(key)) {
    return headers[key];
  }
  final String lowered = key.toLowerCase();
  for (final MapEntry<String, String> entry in headers.entries) {
    if (entry.key.toLowerCase() == lowered) {
      return entry.value;
    }
  }
  return null;
}
