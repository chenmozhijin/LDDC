import 'package:lddc_lyrics_core/lddc_lyrics_core.dart';
import 'package:lddc_lyrics_runtime/lddc_lyrics_runtime.dart';
import 'package:test/test.dart';

import '../support/internal_runtime_test_api.dart';

void main() {
  late TranslateRuntimeCache cache;
  setUp(() => cache = TranslateRuntimeCache());
  tearDown(() => cache.close());

  for (final googleFirst in [false, true]) {
    test('同客户端切换引擎缓存隔离，Google先调用=$googleFirst', () async {
      var googleCalls = 0;
      var bingCalls = 0;
      final google = GoogleTranslateProvider(
        cache: cache,
        requestExecutor:
            ({
              required texts,
              required targetLang,
              String sourceLang = 'auto',
            }) async {
              googleCalls++;
              return ['GOOGLE'];
            },
      );
      final bing = BingTranslateProvider(
        cache: cache,
        requestExecutor:
            ({
              required texts,
              required targetLang,
              String sourceLang = 'auto',
            }) async {
              bingCalls++;
              return ['BING'];
            },
      );
      final providers = googleFirst
          ? <TranslateProvider>[google, bing]
          : <TranslateProvider>[bing, google];
      for (var round = 0; round < 2; round++) {
        for (final provider in providers) {
          final result = await provider.translateLyrics(
            _lyrics(100),
            options: _options(provider.source),
          );
          expect(
            result.single.text,
            provider.source == TranslateSource.google ? 'GOOGLE' : 'BING',
          );
        }
      }
      expect(googleCalls, 1);
      expect(bingCalls, 1);
    });
  }

  test('OpenAI缓存只共享文本，时间轴来自当前歌词且返回列表互相隔离', () async {
    var calls = 0;
    final provider = OpenAiTranslateProvider(
      cache: cache,
      requestExecutor:
          ({
            required baseUrl,
            required apiKey,
            required model,
            required profile,
            required prompt,
            required totalLines,
            onProgress,
          }) async {
            calls++;
            return '01|translated';
          },
    );
    final options = _options(TranslateSource.openai);
    final first = await provider.translateLyrics(
      _lyrics(100),
      options: options,
    );
    first.clear();
    final second = await provider.translateLyrics(
      _lyrics(5000),
      options: options,
    );
    expect(second.single.startMs, 5000);
    expect(second.single.endMs, 6000);
    expect(second.single.words.single.startMs, 5000);
    expect(second.single.words.single.endMs, 6000);
    expect(second.single.text, 'translated');
    second.clear();
    final third = await provider.translateLyrics(
      _lyrics(7000),
      options: options,
    );
    expect(third.single.startMs, 7000);
    expect(third.single.text, 'translated');
    expect(calls, 1);
  });
}

Lyrics _lyrics(int start) => Lyrics(
  source: Source.local,
  songInfo: const SongInfo(source: Source.local),
  data: {
    'orig': [
      LyricsLine(
        startMs: start,
        endMs: start + 1000,
        words: [
          LyricsWord(startMs: start, endMs: start + 1000, text: 'same text'),
        ],
      ),
    ],
  },
);

TranslationOptions _options(TranslateSource source) => TranslationOptions(
  source: source,
  targetLang: TranslateTargetLang.english,
  openAi: const OpenAiConfig(
    profile: OpenAiProfile.custom,
    baseUrl: 'https://fixture.invalid/v1',
    apiKey: 'fixture',
    model: 'fixture',
  ),
);
