import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:lddc_lyrics_runtime/lddc_lyrics_runtime.dart';

void main() {
  test('gzip 解压后的正文超限时立即断开，不等压缩响应结束', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    final disconnected = Completer<void>();
    final compressed = gzip.encode(List<int>.filled(4096, 65));
    expect(compressed.length, lessThan(128));
    final accepted = server.listen((socket) {
      addTearDown(socket.destroy);
      socket.listen(
        (_) {},
        onDone: () {
          socket.destroy();
          disconnected.complete();
        },
      );
      // 已发送的数据能解出 4 KiB，但 HTTP 正文仍未结束，服务端保持连接。
      socket
        ..add(
          ascii.encode(
            'HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\n'
            'Content-Length: ${compressed.length + 1}\r\n\r\n',
          ),
        )
        ..add(compressed);
    });
    addTearDown(accepted.cancel);
    final transport = createDefaultHttpTransport() as StreamingHttpTransport;
    addTearDown(transport.close);
    final response = await transport.sendStream(
      HttpTransportRequest(
        method: 'GET',
        uri: Uri.http('127.0.0.1:${server.port}', '/gzip'),
        timeout: const Duration(seconds: 5),
        maxResponseBytes: 128,
      ),
    );

    await expectLater(
      response.body.toList().timeout(const Duration(seconds: 2)),
      throwsA(isA<HttpResponseTooLargeException>()),
    );
    await disconnected.future.timeout(const Duration(seconds: 2));
  });

  for (final action in ['未订阅时取消', '未订阅时超时', '未订阅时关闭传输', '暂停时超时']) {
    test('流式连接$action，服务端收到断开且正文报告终态', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      final disconnected = Completer<void>();
      final accepted = server.listen((socket) {
        addTearDown(socket.destroy);
        // 保持正文不完整。只观察客户端关闭，服务端不主动结束传输。
        socket.listen(
          (_) {},
          onDone: () {
            socket.destroy();
            disconnected.complete();
          },
        );
        socket.write('HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\nfirst');
      });
      addTearDown(accepted.cancel);
      final transport = createDefaultHttpTransport() as StreamingHttpTransport;
      addTearDown(transport.close);
      final token = RequestCancellationToken();
      addTearDown(token.dispose);
      final timesOut = action.endsWith('超时');
      final response = await transport.sendStream(
        HttpTransportRequest(
          method: 'GET',
          uri: Uri.parse('http://127.0.0.1:${server.port}/unfinished'),
          timeout: Duration(milliseconds: timesOut ? 500 : 5000),
          cancellationToken: token,
        ),
      );
      if (action.startsWith('暂停')) {
        final firstChunk = Completer<void>();
        final terminalError = Completer<Object>();
        late final StreamSubscription<List<int>> subscription;
        subscription = response.body.listen((_) {
          subscription.pause();
          firstChunk.complete();
        }, onError: (Object error) => terminalError.complete(error));
        addTearDown(subscription.cancel);
        await firstChunk.future.timeout(const Duration(seconds: 2));
        await disconnected.future.timeout(const Duration(seconds: 2));
        subscription.resume();
        expect(await terminalError.future, isA<RequestTimeoutException>());
      } else {
        if (action.endsWith('取消')) token.cancel();
        if (action.endsWith('关闭传输')) await transport.close();
        // 在 Dart 订阅之前检查 TCP 连接，避免订阅本身掩盖泄漏。
        await disconnected.future.timeout(const Duration(seconds: 2));
        await expectLater(
          response.body.toList(),
          throwsA(
            timesOut
                ? isA<RequestTimeoutException>()
                : isA<RequestCancelledException>(),
          ),
        );
      }
    });
  }

  test('无Content-Length响应超过预算立即停止，不返回半结果', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) {
      request.response.headers.chunkedTransferEncoding = true;
      request.response.add(List<int>.filled(9, 65));
      unawaited(request.response.close());
    });
    final transport = createDefaultHttpTransport();
    addTearDown(transport.close);
    await expectLater(
      transport.send(
        HttpTransportRequest(
          method: 'GET',
          uri: Uri.parse('http://127.0.0.1:${server.port}/limit'),
          timeout: const Duration(seconds: 1),
          maxResponseBytes: 8,
        ),
      ),
      throwsA(isA<HttpResponseTooLargeException>()),
    );
  });
  test('响应头与正文共用请求截止时间，不分阶段重置', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      request.response.write('first');
      await request.response.flush();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      try {
        await request.response.close();
      } catch (_) {
        /* 客户端截止后已关闭连接。 */
      }
    });
    final transport = createDefaultHttpTransport();
    addTearDown(transport.close);
    await expectLater(
      transport.send(
        HttpTransportRequest(
          method: 'GET',
          uri: Uri.parse('http://127.0.0.1:${server.port}/deadline'),
          timeout: const Duration(milliseconds: 300),
        ),
      ),
      throwsA(isA<TimeoutException>()),
    );
  });
  test('IoHttpTransport 统一写入请求并读取响应元数据', () async {
    final HttpServer server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    addTearDown(() => server.close(force: true));
    final List<HttpRequest> requests = <HttpRequest>[];
    server.listen((HttpRequest request) async {
      requests.add(request);
      final List<int> body = await request.fold<List<int>>(
        <int>[],
        (List<int> previous, List<int> chunk) => previous..addAll(chunk),
      );
      request.response
        ..statusCode = 201
        ..headers.set('X-Reply', 'ok')
        ..cookies.add(Cookie('sid', 'cookie-value'))
        ..add(body)
        ..close();
    });

    final HttpTransport transport = createDefaultHttpTransport();
    addTearDown(transport.close);

    final HttpTransportResponse response = await transport.send(
      HttpTransportRequest(
        method: 'POST',
        uri: Uri.parse(
          'http://127.0.0.1:${server.port}/api?token=keep&version=1',
        ),
        queryParameters: const <String, String>{'q': '歌词', 'token': 'new'},
        headers: const <String, String>{'X-Test': 'header-value'},
        body: Uint8List.fromList(<int>[1, 2, 3]),
        timeout: const Duration(seconds: 2),
      ),
    );

    expect(response.statusCode, 201);
    expect(response.body, <int>[1, 2, 3]);
    expect(response.headers['x-reply'] ?? response.headers['X-Reply'], 'ok');
    expect(response.cookies['sid'], 'cookie-value');
    expect(requests.single.uri.queryParameters['q'], '歌词');
    expect(requests.single.uri.queryParameters['token'], 'new');
    expect(requests.single.uri.queryParameters['version'], '1');
    expect(requests.single.headers.value('X-Test'), 'header-value');
  });

  test('IoHttpTransport 响应超时会及时抛出 TimeoutException', () async {
    final HttpServer server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    addTearDown(() => server.close(force: true));
    server.listen((HttpRequest request) async {
      await Future<void>.delayed(const Duration(milliseconds: 120));
      request.response
        ..statusCode = 200
        ..write('late')
        ..close();
    });

    final HttpTransport transport = createDefaultHttpTransport();
    addTearDown(transport.close);

    await expectLater(
      transport.send(
        HttpTransportRequest(
          method: 'GET',
          uri: Uri.parse('http://127.0.0.1:${server.port}/slow'),
          timeout: const Duration(milliseconds: 20),
        ),
      ),
      throwsA(isA<TimeoutException>()),
    );
  });

  test('IoHttpTransport 取消等待响应头时会立即 abort', () async {
    final HttpServer server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    addTearDown(() => server.close(force: true));
    final Completer<void> accepted = Completer<void>();
    server.listen((HttpRequest request) {
      if (!accepted.isCompleted) {
        accepted.complete();
      }
      // 服务端故意不发送响应头，用来验证取消不会继续等待 transport timeout。
    });

    final HttpTransport transport = createDefaultHttpTransport();
    addTearDown(transport.close);
    final RequestCancellationToken token = RequestCancellationToken();
    addTearDown(token.dispose);
    final Stopwatch stopwatch = Stopwatch()..start();
    final Future<HttpTransportResponse> pending = transport.send(
      HttpTransportRequest(
        method: 'GET',
        uri: Uri.parse('http://127.0.0.1:${server.port}/cancel'),
        timeout: const Duration(seconds: 5),
        cancellationToken: token,
      ),
    );
    await accepted.future;

    token.cancel();

    await expectLater(
      pending.timeout(const Duration(seconds: 1)),
      throwsA(isA<RequestCancelledException>()),
    );
    stopwatch.stop();
    expect(stopwatch.elapsed, lessThan(const Duration(seconds: 1)));
  });

  test('IoHttpTransport 取消未监听的响应体也会释放原生请求', () async {
    final HttpServer server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    addTearDown(() => server.close(force: true));
    final Completer<void> headersSent = Completer<void>();
    final Completer<void> releaseBody = Completer<void>();
    server.listen((HttpRequest request) async {
      request.response
        ..statusCode = 200
        ..headers.chunkedTransferEncoding = true
        ..write('header');
      await request.response.flush();
      if (!headersSent.isCompleted) {
        headersSent.complete();
      }
      await releaseBody.future;
      request.response.write('tail');
      await request.response.close();
    });

    final StreamingHttpTransport transport =
        createDefaultHttpTransport() as StreamingHttpTransport;
    addTearDown(transport.close);
    final RequestCancellationToken token = RequestCancellationToken();
    addTearDown(token.dispose);
    final HttpTransportStreamResponse response = await transport.sendStream(
      HttpTransportRequest(
        method: 'GET',
        uri: Uri.parse('http://127.0.0.1:${server.port}/stream-cancel'),
        timeout: const Duration(seconds: 5),
        cancellationToken: token,
      ),
    );
    await headersSent.future;
    token.cancel();
    releaseBody.complete();

    await expectLater(
      response.body.toList(),
      throwsA(isA<RequestCancelledException>()),
    );
  });

  test('IoHttpTransport 流式响应体超时会 abort 并结束读取', () async {
    final HttpServer server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    addTearDown(() => server.close(force: true));
    server.listen((HttpRequest request) async {
      request.response
        ..statusCode = 200
        ..headers.chunkedTransferEncoding = true
        ..write('header');
      await request.response.flush();
      // 不关闭响应，模拟 SSE/分块响应停滞在 body 阶段。
    });

    final StreamingHttpTransport transport =
        createDefaultHttpTransport() as StreamingHttpTransport;
    addTearDown(transport.close);
    final HttpTransportStreamResponse response = await transport.sendStream(
      HttpTransportRequest(
        method: 'GET',
        uri: Uri.parse('http://127.0.0.1:${server.port}/stream-timeout'),
        timeout: const Duration(milliseconds: 40),
      ),
    );

    await expectLater(
      response.body.toList(),
      throwsA(isA<RequestTimeoutException>()),
    );
  });

  test('IoHttpTransport.close 对未完成请求幂等并取消底层请求', () async {
    final HttpServer server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    addTearDown(() => server.close(force: true));
    final Completer<void> accepted = Completer<void>();
    server.listen((HttpRequest request) {
      if (!accepted.isCompleted) {
        accepted.complete();
      }
      // 由 transport.close 负责打断请求，不让服务端主动返回。
    });

    final HttpTransport transport = createDefaultHttpTransport();
    final Future<HttpTransportResponse> pending = transport.send(
      HttpTransportRequest(
        method: 'GET',
        uri: Uri.parse('http://127.0.0.1:${server.port}/close'),
        timeout: const Duration(seconds: 5),
      ),
    );
    await accepted.future;

    await Future.wait<void>(<Future<void>>[
      transport.close(),
      transport.close(),
    ]);
    await expectLater(pending, throwsA(isA<RequestCancelledException>()));
  });
}
