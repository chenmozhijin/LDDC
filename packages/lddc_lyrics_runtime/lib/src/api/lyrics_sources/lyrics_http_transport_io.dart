import '../http_transport_io.dart';
import 'kg_http_transport.dart';
import 'lrclib_http_transport.dart';
import 'lyrics_http_transport_adapters.dart';
import 'ne_http_transport.dart';
import 'qm_http_transport.dart';

KgHttpTransport createDefaultKgHttpTransport() {
  // 已验证的酷狗端点直接响应。拦截重定向，避免自动跟随到明文地址。
  return KgHttpTransportAdapter(
    IoHttpTransport(autoUncompress: false, followRedirects: false),
  );
}

LrclibHttpTransport createDefaultLrclibHttpTransport() {
  return LrclibHttpTransportAdapter(IoHttpTransport());
}

NeHttpTransport createDefaultNeHttpTransport() {
  return NeHttpTransportAdapter(IoHttpTransport(autoUncompress: false));
}

QmHttpTransport createDefaultQmHttpTransport() {
  return QmHttpTransportAdapter(IoHttpTransport(autoUncompress: false));
}
