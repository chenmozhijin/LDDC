import 'dart:io';

import 'package:lddc_lyrics_runtime/src/api/lyrics_sources/lyrics_http_transport_io.dart';
import 'package:test/test.dart';
import '../support/internal_runtime_test_api.dart';

void main() {
  test('酷狗 IO 返回跳转响应且不发送下一跳请求', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final paths = <String>[];
    server.listen((request) async {
      paths.add(request.uri.path);
      if (request.uri.path == '/redirect') {
        request.response
          ..statusCode = HttpStatus.found
          ..headers.set(HttpHeaders.locationHeader, '/plaintext');
      }
      await request.response.close();
    });
    final transport = createDefaultKgHttpTransport();
    addTearDown(transport.close);

    final response = await transport.request(
      method: 'GET',
      uri: Uri.http('127.0.0.1:${server.port}', '/redirect'),
      headers: const {},
      queryParameters: const {},
      timeout: const Duration(seconds: 2),
    );
    expect(response.statusCode, HttpStatus.found);
    expect(paths, ['/redirect']);
  });

  group('buildKgUriWithQuery', () {
    test('空值参数保留 key= 形式', () {
      final Uri uri = Uri.parse('http://example.com/path');

      final Uri built = buildKgUriWithQuery(uri, <String, String>{
        'token': '',
        'keyword': 'Kud Wafter',
      });

      expect(built.toString(), contains('token='));
      expect(built.toString(), contains('keyword=Kud+Wafter'));
    });

    test('空参数时保持原始 URI', () {
      final Uri uri = Uri.parse('http://example.com/path');
      final Uri built = buildKgUriWithQuery(uri, const <String, String>{});
      expect(built, uri);
    });
  });
}
