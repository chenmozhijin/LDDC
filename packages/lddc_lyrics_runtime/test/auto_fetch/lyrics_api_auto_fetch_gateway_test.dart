import 'dart:async';

import 'package:test/test.dart';
import 'package:lddc_lyrics_runtime/lddc_lyrics_runtime.dart';
import 'package:lddc_lyrics_core/lddc_lyrics_core.dart';

void main() {
  for (final timeout in [false, true]) {
    test('自动获取${timeout ? "超时" : "取消"}传到底层搜索且不继续请求', () async {
      final api = _WaitingLyricsApi();
      final parent = RequestCancellationToken();
      addTearDown(parent.dispose);
      final operation =
          AutoFetchUseCase(
            gateway: LyricsApiAutoFetchGateway(lyricsApi: api),
          ).execute(
            AutoFetchRequest(
              info: const SongInfo(source: Source.local, title: 'Song'),
              sources: const [Source.qm],
              cancellationToken: parent,
              timeout: timeout
                  ? const Duration(milliseconds: 30)
                  : const Duration(seconds: 5),
            ),
          );
      final failure = expectLater(
        operation,
        throwsA(
          timeout
              ? isA<TimeoutException>()
              : isA<AutoFetchCancelledException>(),
        ),
      );
      final networkToken = await api.started.future;
      expect(networkToken, isNotNull);
      expect(networkToken, isNot(same(parent)));
      if (!timeout) parent.cancel();
      await failure;
      await api.stopped.future;
      expect(api.searchCalls, 1);
      expect(parent.isCancelled, !timeout);
    });
  }
  test('过滤非歌曲结果时保留服务端 total 并转发歌词请求', () async {
    const SongInfo song = SongInfo(
      source: Source.qm,
      id: 'song',
      title: 'Song',
    );
    const SongListInfo album = SongListInfo(
      source: Source.qm,
      type: SongListType.album,
      id: 'album',
      title: 'Album',
      imgUrl: '',
      songCount: 10,
      publishTimeS: null,
      author: 'Artist',
    );
    final APIResultList<SourceAware> mixed = APIResultList<SourceAware>(
      const <SourceAware>[song, album],
      info: SearchInfo(
        source: Source.qm,
        keyword: 'Song',
        searchType: SearchType.song,
        page: 1,
      ),
      ranges: const <Source, SourceRange>{
        Source.qm: SourceRange(start: 0, end: 1, total: 50),
      },
    );
    final Lyrics lyrics = Lyrics(songInfo: song, source: Source.qm);
    final _FakeLyricsApi api = _FakeLyricsApi(
      searchResult: mixed,
      lyrics: lyrics,
    );
    final LyricsApiAutoFetchGateway gateway = LyricsApiAutoFetchGateway(
      lyricsApi: api,
    );

    final APIResultList<SongInfo> result = await gateway.searchSongs(
      source: Source.qm,
      keyword: 'Song',
      searchType: SearchType.song,
    );
    final token = RequestCancellationToken();
    addTearDown(token.dispose);
    final Lyrics forwarded = await RequestCancellationToken.runWith(
      token,
      () => gateway.getLyrics(song),
    );

    expect(result.toList(), const <SongInfo>[song]);
    expect(
      result.sourceRanges[Source.qm],
      const SourceRange(start: 0, end: 0, total: 50),
    );
    expect(forwarded, same(lyrics));
    expect(api.lastLyricsInfo, same(song));
    expect(api.lastLyricsToken, same(token));
  });
}

class _FakeLyricsApi implements LyricsClient {
  _FakeLyricsApi({required this.searchResult, required this.lyrics});

  final APIResultList<SourceAware> searchResult;
  final Lyrics lyrics;
  Object? lastLyricsInfo;
  RequestCancellationToken? lastLyricsToken;

  @override
  Future<APIResultList<SourceAware>> search({
    required Source source,
    required String keyword,
    required SearchType searchType,
    int page = 1,
    RequestCancellationToken? cancellationToken,
  }) async {
    return searchResult;
  }

  @override
  Future<Lyrics> getLyrics({
    Object? info,
    String? path,
    Object? data,
    RequestCancellationToken? cancellationToken,
  }) async {
    lastLyricsInfo = info;
    lastLyricsToken = cancellationToken;
    return lyrics;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _WaitingLyricsApi implements LyricsClient {
  final started = Completer<RequestCancellationToken?>();
  final stopped = Completer<void>();
  int searchCalls = 0;

  @override
  Future<APIResultList<SourceAware>> search({
    required Source source,
    required String keyword,
    required SearchType searchType,
    int page = 1,
    RequestCancellationToken? cancellationToken,
  }) async {
    searchCalls++;
    started.complete(cancellationToken);
    if (cancellationToken == null) throw StateError('搜索没有收到令牌');
    await cancellationToken.whenCancelled;
    stopped.complete();
    cancellationToken.throwIfCancelled();
    throw StateError('取消后搜索继续运行');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
