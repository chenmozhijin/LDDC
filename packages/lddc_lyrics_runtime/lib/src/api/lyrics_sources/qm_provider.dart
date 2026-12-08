import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:lddc_lyrics_core/lddc_lyrics_core.dart';

import '../../lyrics_source/lyrics_source.dart';
import '../../network/request_cancellation.dart';
import '../json_api_reader.dart';
import 'qm_request_executor.dart';

/// QM provider，实现 `search/get_songlist/get_lyrics` 主链路。
class QmLyricsProvider
    implements LyricsCloudSourceProvider, ClosableLyricsSourceProvider {
  QmLyricsProvider({required this._client, LyricsDecryptor? decryptor})
    : _decryptor = decryptor ?? LyricsDecryptor();

  static final RegExp _alnumPattern = RegExp(r'^[a-zA-Z0-9]+$');
  static final RegExp _searchHighlightPattern = RegExp(
    r'</?em>',
    caseSensitive: false,
  );
  static const int _searchPageSize = 30;

  static const Map<SearchType, int> _searchTypeMapping = <SearchType, int>{
    SearchType.song: 0,
    SearchType.album: 2,
    SearchType.songlist: 3,
  };

  static const Map<int, Language> _languageMapping = <int, Language>{
    9: Language.instrumental,
    5: Language.english,
    4: Language.korean,
    3: Language.japanese,
    1: Language.chinese,
    0: Language.chinese,
  };

  final QmApiClient _client;
  final LyricsDecryptor _decryptor;

  @override
  Future<void> close() => _client.close();

  @override
  Source get source => Source.qm;

  @override
  bool get supportsLyricsList => false;

  @override
  Set<SearchType> get supportedSearchTypes => const <SearchType>{
    SearchType.song,
    SearchType.songId,
    SearchType.album,
    SearchType.songlist,
  };

  @override
  Future<APIResultList<SourceAware>> search({
    required String keyword,
    required SearchType searchType,
    int page = 1,
    RequestCancellationToken? cancellationToken,
  }) async {
    cancellationToken?.throwIfCancelled();
    if (!supportedSearchTypes.contains(searchType)) {
      throw LddcApiParamsException('不支持的搜索类型: ${searchType.value}');
    }
    if (page <= 0) {
      throw LddcApiParamsException('页码必须大于 0: $page');
    }

    if (searchType == SearchType.songId) {
      final SongInfo songInfo = await _getSongInfo(keyword.trim());
      return APIResultList<SourceAware>(
        <SourceAware>[songInfo],
        info: SearchInfo(
          source: source,
          keyword: keyword,
          searchType: searchType,
          page: page,
        ),
        ranges: const SourceRange(start: 0, end: 0, total: 1),
      );
    }

    await _client.init();
    cancellationToken?.throwIfCancelled();
    final int start = (page - 1) * _searchPageSize;
    final Map<String, Object?> data = await _request(
      method: 'DoSearchForQQMusicMobile',
      module: 'music.search.SearchCgiService',
      param: <String, Object?>{
        'query': keyword,
        'highlight': 1,
        'searchid': _buildSearchId(),
        'sub_searchid': searchType == SearchType.song ? 0 : 1,
        'search_type': _searchTypeMapping[searchType],
        'nqc_flag': 0,
        'sin': start,
        'ein': start + _searchPageSize,
        'page_num': page,
        'num_per_page': _searchPageSize,
        'cat': 2,
        'grp': 1,
        'remoteplace': page == 1
            ? 'search.android.keyboard'
            : 'more.android.keyboard',
        'from': '8,',
        'multi_zhida': 1,
        'sem': 0,
        'related_data': '',
        'ambi_data': '',
      },
    );

    final Map<String, Object?> body = asJsonMap(data['body']);
    final Map<String, Object?> meta = asJsonMap(data['meta']);
    final int? nextPage = _parseInt(meta['nextpage']);
    final List<SourceAware> rows = switch (searchType) {
      SearchType.song => _formatSongInfos(body['item_song']),
      SearchType.album => _parseAlbumSearchResult(body['item_album']),
      SearchType.songlist => _parseSonglistSearchResult(body['item_songlist']),
      _ => throw LddcApiParamsException('不支持的搜索类型: ${searchType.value}'),
    };
    final int loaded = start + rows.length;
    return APIResultList<SourceAware>(
      rows,
      info: SearchInfo(
        source: source,
        keyword: keyword,
        searchType: searchType,
        page: page,
      ),
      ranges: <Source, SourceRange>{
        source: SourceRange(
          start: start,
          end: loaded - 1,
          // 末页以 nextpage 为准，继续时保留服务端给出的估算总数。
          total: nextPage == null || nextPage == -1
              ? loaded
              : math.max(loaded + 1, _parseInt(meta['sum']) ?? 0),
        ),
      },
    );
  }

  @override
  Future<APIResultList<SongInfo>> getSonglist(SongListInfo songListInfo) async {
    final Map<String, Object?> data = switch (songListInfo.type) {
      SongListType.album => await _request(
        method: 'GetAlbumSongList',
        module: 'music.musichallAlbum.AlbumSongList',
        param: <String, Object?>{
          'albumID': int.tryParse(songListInfo.id) ?? 0,
          'order': 2,
          'begin': 0,
          'num': -1,
        },
      ),
      SongListType.songlist => await _request(
        method: 'CgiGetDiss',
        module: 'srf_diss_info.DissInfoServer',
        param: <String, Object?>{
          'disstid': int.tryParse(songListInfo.id) ?? 0,
          'dirid': 0,
          'onlysonglist': 0,
          'song_begin': 0,
          'song_num': -1,
          'userinfo': 1,
          'pic_dpi': 800,
          'orderlist': 1,
        },
      ),
    };

    final List<SongInfo> songs = switch (songListInfo.type) {
      SongListType.album => _formatSongInfos(
        asJsonList(data['songList'])
            .map((Object? item) {
              return asJsonMap(item)['songInfo'];
            })
            .toList(growable: false),
      ),
      SongListType.songlist => _formatSongInfos(data['songlist']),
    };

    return APIResultList<SongInfo>(
      songs,
      info: songListInfo,
      ranges: SourceRange(
        start: 0,
        end: songs.isEmpty ? -1 : songs.length - 1,
        total: songs.length,
      ),
    );
  }

  @override
  Future<APIResultList<LyricInfo>> getLyricslist(SongInfo songInfo) async {
    throw const LddcApiNotSupportedException('来源 QM 不支持歌词候选列表');
  }

  @override
  Future<Lyrics> getLyrics(Object info) async {
    if (info is! SongInfo) {
      throw const LddcApiParamsException('QM getLyrics 仅支持 SongInfo');
    }
    final SongInfo songInfo = info;
    if (songInfo.title == null ||
        songInfo.album == null ||
        !_isNonEmpty(songInfo.id) ||
        songInfo.durationMs == null) {
      throw const LddcApiParamsException('缺少必要参数');
    }

    final String title = songInfo.title!;
    final String album = songInfo.album!;
    final String id = songInfo.id!;
    final String singerName = songInfo.artist == null
        ? ''
        : songInfo.artist!.toString();
    final Map<String, Object?> data = await _request(
      method: 'GetPlayLyricInfo',
      module: 'music.musichallSong.PlayLyricInfo',
      param: <String, Object?>{
        'ct': 11,
        'cv': 14100508,
        'gt': 1,
        'cid': '111',
        'cmd': 0,
        'num': 1,
        'songID': int.tryParse(id) ?? 0,
        'type': 1,
        'songName': base64Encode(utf8.encode(title)),
        'singerName': base64Encode(utf8.encode(singerName)),
        'albumName': base64Encode(utf8.encode(album)),
        'qrc': 1,
        'trans': 1,
        'roma': 1,
        'lrc_t': 0,
        'qrc_t': 0,
        'trans_t': 0,
        'roma_t': 0,
        'crypt': 0,
        'searchID': '618875166264707082',
        'modify': 0,
        'needSingingAnnotations': false,
        'singingAnnotationsTs': 0,
      },
    );

    final Map<String, LyricsData> lyricsData = <String, LyricsData>{};
    final Map<String, LyricsType> lyricsTypes = <String, LyricsType>{};
    final Map<String, String> tags = <String, String>{};

    const List<({String lang, String field})> mapping =
        <({String lang, String field})>[
          (lang: 'orig', field: 'lyric'),
          (lang: 'ts', field: 'trans'),
          (lang: 'roma', field: 'roma'),
        ];

    for (final ({String lang, String field}) item in mapping) {
      final String rawLyric = data[item.field]?.toString() ?? '';
      final Object? lyricsToken = _resolveLyricsToken(
        payload: data,
        remoteField: item.field,
      );
      if (rawLyric.isEmpty || lyricsToken?.toString() == '0') {
        continue;
      }

      String lyricText;
      try {
        if (item.lang == 'ts' || !_alnumPattern.hasMatch(rawLyric)) {
          lyricText = utf8.decode(base64Decode(rawLyric));
        } else {
          lyricText = _decryptor.decryptQrc(
            rawLyric,
            type: QrcDecryptType.cloud,
          );
        }
      } catch (error) {
        if (error is Error) {
          rethrow;
        }
        // 对齐Python版：单语言解析失败时跳过，不阻断其他语言。
        continue;
      }

      final ({Map<String, String> tags, LyricsData lyricsData}) parsed =
          parseQrcString(lyricText);
      if (item.lang == 'orig') {
        tags.addAll(parsed.tags);
      }
      if (parsed.lyricsData.isEmpty) {
        continue;
      }
      lyricsData[item.lang] = parsed.lyricsData;
      lyricsTypes[item.lang] = judgeLyricsType(parsed.lyricsData);
    }

    return Lyrics(
      songInfo: songInfo,
      source: source,
      data: lyricsData,
      types: lyricsTypes,
      tags: tags,
    );
  }

  Future<SongInfo> _getSongInfo(String songId) async {
    if (songId.isEmpty || !RegExp(r'^\d+$').hasMatch(songId)) {
      throw LddcApiParamsException('歌曲id格式不正确: $songId');
    }
    final Map<String, Object?> data = await _request(
      method: 'CgiGetTrackInfo',
      module: 'music.trackInfo.UniformRuleCtrl',
      param: <String, Object?>{
        'ids': <int>[int.parse(songId)],
        'mids': const <Object?>[],
        'types': const <int>[1],
        'scene': 0,
        'modify_stamp': const <int>[0],
        'ctx': 0,
        'client': 1,
      },
    );
    final List<SongInfo> songs = _formatSongInfos(data['tracks']);
    if (songs.isEmpty) {
      throw LddcApiRequestException('获取歌曲信息失败 songid:$songId');
    }
    return songs.first;
  }

  Future<Map<String, Object?>> _request({
    required String method,
    required String module,
    required Map<String, Object?> param,
  }) async {
    try {
      return await _client.request(
        method: method,
        module: module,
        param: param,
      );
    } on RequestCancelledException {
      // 取消是控制流，不包装成业务错误，避免触发来源回退或重新请求。
      rethrow;
    } on TimeoutException {
      rethrow;
    } on LddcApiRequestException {
      rethrow;
    } on Exception catch (error, stackTrace) {
      // 保留协议与网络失败的原始诊断，编程错误直接交给调用方。
      throw LddcApiRequestException(
        'QM API请求失败: $error',
        cause: error,
        stackTrace: stackTrace,
      );
    }
  }

  String _buildSearchId() {
    final DateTime now = DateTime.now();
    final DateTime yearStart = DateTime(now.year);
    final int secondsFromYearStart = now.difference(yearStart).inSeconds;
    final int uid = int.tryParse(_client.sessionUid) ?? 0;
    final BigInt value =
        ((BigInt.from(2147483647) * BigInt.from(secondsFromYearStart)) +
                BigInt.from(uid)) *
            BigInt.from(10) +
        BigInt.from(2);
    return '$value,';
  }

  Object? _resolveLyricsToken({
    required Map<String, Object?> payload,
    required String remoteField,
  }) {
    if (remoteField != 'lyric') {
      return payload['${remoteField}_t'];
    }
    final Object? qrcToken = payload['qrc_t'];
    if (qrcToken is int && qrcToken == 0) {
      return payload['lrc_t'];
    }
    return qrcToken;
  }

  List<SongInfo> _formatSongInfos(Object? rawSongInfos) {
    final List<SongInfo> songs = <SongInfo>[];
    for (final Object? item in asJsonList(rawSongInfos)) {
      final Map<String, Object?> info = asJsonMap(item);
      final Map<String, Object?> album = asJsonMap(info['album']);
      // 对齐 Python 版：只要 name 键存在就采用其值；只有键不存在时才回退 title。
      final String albumName = _plainSearchText(
        album.containsKey('name')
            ? album['name']?.toString() ?? ''
            : album['title']?.toString() ?? '',
      );
      final int? intervalS = _parseInt(info['interval']);
      final List<String> singers = <String>[];
      for (final Object? singerItem in asJsonList(info['singer'])) {
        final String singerName = _plainSearchText(
          asJsonMap(singerItem)['name']?.toString() ?? '',
        );
        if (singerName.isNotEmpty) {
          singers.add(singerName);
        }
      }
      songs.add(
        SongInfo(
          source: source,
          id: info['id']?.toString(),
          mid: info['mid']?.toString(),
          title: _plainSearchTextNullable(info['title']),
          subtitle: _plainSearchTextNullable(info['subtitle']),
          artist: SongArtist(singers),
          album: albumName,
          durationMs: intervalS == null ? null : intervalS * 1000,
          // 按每首歌曲的 album.pmid 生成封面地址。
          imgUrl: _buildSongCoverUrl(album['pmid']),
          language:
              _languageMapping[_parseInt(info['language']) ?? -1] ??
              Language.other,
        ),
      );
    }
    return songs;
  }

  List<SongListInfo> _parseAlbumSearchResult(Object? rawItems) {
    final List<SongListInfo> albums = <SongListInfo>[];
    for (final Object? item in asJsonList(rawItems)) {
      final Map<String, Object?> album = asJsonMap(item);
      albums.add(
        SongListInfo(
          source: source,
          type: SongListType.album,
          id: album['id']?.toString() ?? '',
          mid: album['albummid']?.toString(),
          title: _plainSearchText(album['name']?.toString()),
          imgUrl: album['pic']?.toString() ?? '',
          songCount: _parseInt(album['song_num']),
          publishTimeS: _parseUtc8DateToEpochSeconds(
            album['publish_date']?.toString(),
          ),
          author: _plainSearchText(album['singer']?.toString()),
        ),
      );
    }
    return albums;
  }

  List<SongListInfo> _parseSonglistSearchResult(Object? rawItems) {
    final List<SongListInfo> songlists = <SongListInfo>[];
    for (final Object? item in asJsonList(rawItems)) {
      final Map<String, Object?> songlist = asJsonMap(item);
      songlists.add(
        SongListInfo(
          source: source,
          type: SongListType.songlist,
          id: songlist['dissid']?.toString() ?? '',
          title: _plainSearchText(songlist['dissname']?.toString()),
          imgUrl: songlist['logo']?.toString() ?? '',
          songCount: _parseInt(songlist['songnum']),
          publishTimeS: _parseUtc8DateToEpochSeconds(
            songlist['createtime']?.toString(),
          ),
          author: _plainSearchText(songlist['nickname']?.toString()),
        ),
      );
    }
    return songlists;
  }

  String? _buildSongCoverUrl(Object? albumPmidRaw) {
    final String albumPmid = albumPmidRaw?.toString().trim() ?? '';
    if (albumPmid.isEmpty) {
      return null;
    }
    return 'https://y.qq.com/music/photo_new/T002R300x300M000$albumPmid.jpg';
  }

  /// QM 即使收到 `highlight=0`，部分搜索类型仍可能返回 `<em>` 标记。
  /// 这里只移除协议明确使用的高亮标签，不尝试解析任意 HTML，避免改变真实
  /// 歌名中的尖括号文本或引入额外解析依赖。
  static String _plainSearchText(String? value) {
    return (value ?? '').replaceAll(_searchHighlightPattern, '');
  }

  static String? _plainSearchTextNullable(Object? value) {
    if (value == null) {
      return null;
    }
    return _plainSearchText(value.toString());
  }

  int? _parseUtc8DateToEpochSeconds(String? text) {
    if (text == null) {
      return null;
    }
    final String normalized = text.trim();
    if (normalized.isEmpty || normalized == '0000-00-00') {
      return null;
    }
    final RegExpMatch? match = RegExp(
      r'^(\d{4})-(\d{2})-(\d{2})(?: (\d{2}):(\d{2}):(\d{2}))?$',
    ).firstMatch(normalized);
    if (match == null) {
      return null;
    }

    final int year = int.parse(match.group(1)!);
    final int month = int.parse(match.group(2)!);
    final int day = int.parse(match.group(3)!);
    final int hour = int.tryParse(match.group(4) ?? '0') ?? 0;
    final int minute = int.tryParse(match.group(5) ?? '0') ?? 0;
    final int second = int.tryParse(match.group(6) ?? '0') ?? 0;

    // Python版按东八区时间解析后转 UTC 秒，这里等效减去 8 小时。
    final DateTime utc = DateTime.utc(
      year,
      month,
      day,
      hour - 8,
      minute,
      second,
    );
    return utc.millisecondsSinceEpoch ~/ 1000;
  }

  static bool _isNonEmpty(String? value) =>
      value != null && value.trim().isNotEmpty;

  static int? _parseInt(Object? value) {
    if (value == null) {
      return null;
    }
    if (value is int) {
      return value;
    }
    if (value is num) {
      return value.toInt();
    }
    if (value is String) {
      return int.tryParse(value);
    }
    return null;
  }
}
