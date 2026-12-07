import 'dart:typed_data';

import 'package:archive/archive.dart';

void decodeZlib(Uint8List body, OutputStream output, {required bool gzip}) {
  // 无 dart:io 时使用 archive 的逐块输出，不先解压整份正文。
  if (gzip) {
    GZipDecoder().decodeStream(InputMemoryStream(body), output);
  } else {
    ZLibDecoder().decodeStream(InputMemoryStream(body), output);
  }
}
