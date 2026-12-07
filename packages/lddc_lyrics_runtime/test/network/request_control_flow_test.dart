import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:drift/native.dart';
import 'package:lddc_lyrics_core/lddc_lyrics_core.dart';
import 'package:lddc_lyrics_runtime/lddc_lyrics_runtime.dart';
import 'package:lddc_lyrics_runtime/src/api/lyrics_sources/lyrics_http_transport_adapters.dart';
import 'package:test/test.dart';
import '../support/internal_runtime_test_api.dart';

void main() {
  for (final source in [Source.ne, Source.lrclib, Source.kg]) {
    for (final stage in ['搜索', '取词', if (source != Source.lrclib) '初始化']) {
      for (final error in [
        const RequestCancelledException(),
        RequestTimeoutException(const Duration(milliseconds: 1)),
      ]) {
        test('请求完整链 ${source.value} $stage 保留 ${error.runtimeType}', () async {
          final initialization = switch (source) {
            Source.ne => '/eapi/register/anonimous',
            Source.kg => '/risk/v1/r_register_dev',
            _ => '',
          };
          final transport = _CountingTransport((request) {
            if (request.uri.path == initialization && stage != '初始化') {
              return HttpTransportResponse(
                statusCode: 200,
                body: source == Source.ne
                    ? _neInitialization
                    : Uint8List.fromList(
                        utf8.encode('{"data":{"dfid":"fixture"}}'),
                      ),
              );
            }
            throw error;
          });
          final cache = CacheFacade(
            store: PersistentCacheStore(executor: NativeDatabase.memory()),
          );
          final registry = LyricsSourceRegistry()
            ..registerCloudProvider(_createProvider(source, transport));
          addTearDown(cache.dispose);
          addTearDown(registry.close);
          final api = createDefaultLyricsClient(
            registry: registry,
            cache: cache,
            requestBudget: const NetworkRequestBudget(
              timeout: Duration(seconds: 1),
              retryCount: 2,
            ),
          );

          final song = SongInfo(
            source: source,
            id: '123',
            title: '测试歌曲',
            album: '测试专辑',
            artist: SongArtist(['测试歌手']),
            durationMs: 1000,
          );
          final operation = stage == '取词'
              ? api.getLyrics(
                  info: source == Source.kg
                      ? LyricInfo(
                          source: source,
                          songInfo: song,
                          id: '123',
                          accessKey: 'fixture',
                        )
                      : song,
                )
              : api.search(
                  source: source,
                  keyword: '测试歌曲',
                  searchType: SearchType.song,
                );

          await expectLater(operation, throwsA(same(error)));
          final attempts = error is TimeoutException ? 2 : 1;
          final paths = transport.paths;
          if (initialization.isNotEmpty && stage != '初始化') {
            expect(paths.first, initialization);
            expect(paths.length, attempts + 1);
            expect(paths.skip(1).toSet(), hasLength(1));
          } else {
            expect(paths.length, attempts);
            expect(paths.toSet(), hasLength(1));
          }
          expect(
            paths.any((path) => path.startsWith('/api/v3/search/')),
            isFalse,
          );
          final stats = await cache.stats(
            namespace: stage == '取词'
                ? 'lyrics_api.get_lyrics'
                : 'lyrics_api.search',
          );
          expect(stats.writes, 0);
        });
      }
    }
  }

  for (final error in <Exception>[
    const RequestCancelledException(),
    RequestTimeoutException(const Duration(milliseconds: 1)),
  ]) {
    test('QM适配器保留控制流异常：${error.runtimeType}', () async {
      final adapter = QmHttpTransportAdapter(_Transport(error));
      await expectLater(
        adapter.post(
          uri: Uri.parse('https://fixture.invalid'),
          headers: {},
          body: Uint8List(0),
          timeout: const Duration(seconds: 1),
        ),
        throwsA(same(error)),
      );
    });
    test('NE/LRCLIB/KG provider 保留控制流异常：${error.runtimeType}', () async {
      final providers = <LyricsCloudSourceProvider>[
        NeLyricsProvider(
          requestExecutor: ({required path, required params}) async =>
              throw error,
        ),
        LrclibLyricsProvider(
          requestExecutor: ({required endpoint, params}) async => throw error,
        ),
        KgLyricsProvider(requestExecutor: _Kg(error)),
      ];
      for (final provider in providers) {
        await expectLater(
          provider.search(keyword: 'fixture', searchType: SearchType.song),
          throwsA(same(error)),
        );
        await (provider as ClosableLyricsSourceProvider).close();
      }
    });
  }
  test('LRCLIB超时能触发外层预算重试', () async {
    var calls = 0;
    final provider = LrclibLyricsProvider(
      requestExecutor: ({required endpoint, params}) async {
        calls++;
        throw TimeoutException('fixture');
      },
    );
    await expectLater(
      retryTimedOutRequest(
        () => provider.search(keyword: 'fixture', searchType: SearchType.song),
        maxAttempts: 3,
      ),
      throwsA(isA<TimeoutException>()),
    );
    expect(calls, 3);
  });
}

// 解密后为 {"code":200}，复用匿名注册响应夹具，业务请求本身由传输替身失败。
final _neInitialization = Uint8List.fromList([
  0x4d,
  0xc1,
  0x2a,
  0x14,
  0xec,
  0xa8,
  0xf3,
  0x0f,
  0x33,
  0x12,
  0x3e,
  0x61,
  0x9c,
  0x7b,
  0x9c,
  0x89,
  0xef,
  0x9b,
  0x84,
  0xe0,
  0x22,
  0xa9,
  0x57,
  0x0e,
  0x24,
  0xf7,
  0x1e,
  0x10,
  0xc3,
  0x14,
  0xec,
  0xdd,
  0x37,
  0xb2,
  0xd0,
  0xe4,
  0xef,
  0x22,
  0x14,
  0x2b,
  0x3e,
  0x1c,
  0x0e,
  0x24,
  0xfc,
  0x01,
  0x37,
  0xf3,
]);

LyricsCloudSourceProvider _createProvider(
  Source source,
  HttpTransport transport,
) {
  switch (source) {
    case Source.ne:
      final executor = NeRequestExecutorImpl(
        deviceIdPool: NeDeviceIdPool(
          compressedBytesLoader: () async => Uint8List.fromList(
            GZipEncoder().encode(utf8.encode('ABCDEF0123456789\n')),
          ),
        ),
        transport: NeHttpTransportAdapter(transport),
      );
      return NeLyricsProvider(
        requestExecutor: executor.execute,
        close: executor.close,
      );
    case Source.lrclib:
      final executor = LrclibRequestExecutorImpl(
        transport: LrclibHttpTransportAdapter(transport),
      );
      return LrclibLyricsProvider(
        requestExecutor: executor.execute,
        close: executor.close,
      );
    case Source.kg:
      final executor = KgRequestExecutorImpl(
        transport: KgHttpTransportAdapter(transport),
      );
      return KgLyricsProvider(requestExecutor: executor, close: executor.close);
    default:
      throw ArgumentError.value(source);
  }
}

class _CountingTransport implements HttpTransport {
  _CountingTransport(this.respond);
  final HttpTransportResponse Function(HttpTransportRequest) respond;
  final paths = <String>[];

  @override
  Future<HttpTransportResponse> send(HttpTransportRequest request) async {
    paths.add(request.uri.path);
    return respond(request);
  }

  @override
  Future<void> close() async {}
}

class _Transport implements HttpTransport {
  _Transport(this.error);
  final Exception error;
  @override
  Future<HttpTransportResponse> send(HttpTransportRequest request) async =>
      throw error;
  @override
  Future<void> close() async {}
}

class _Kg implements KgRequestExecutor {
  _Kg(this.error);
  final Exception error;
  @override
  Future<Map<String, Object?>> execute({
    required Uri uri,
    required Map<String, Object?> params,
    required String module,
    String method = 'GET',
    String? data,
    Map<String, String>? headers,
  }) async => throw error;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
