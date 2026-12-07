import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

void decodeZlib(
  Uint8List body,
  ByteConversionSink output, {
  required bool gzip,
}) {
  // archive 的 IO decodeStream 在关闭时一次交付解压结果。
  // 直接使用 Dart 原生转换器可逐块检查，超限即停止处理剩余输入。
  final codec = gzip ? GZipCodec() : ZLibCodec();
  codec.decoder.startChunkedConversion(output)
    ..add(body)
    ..close();
}
