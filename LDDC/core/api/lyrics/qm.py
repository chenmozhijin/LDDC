# SPDX-FileCopyrightText: Copyright (C) 2024-2025 沉默の金 <cmzj@cmzj.org>
# SPDX-License-Identifier: GPL-3.0-only
import json
from base64 import b64decode, b64encode
from collections.abc import Callable

import httpx

from LDDC.common.exceptions import APIParamsError, APIRequestError
from LDDC.common.logger import logger
from LDDC.common.models import (
    APIResultList,
    Artist,
    Lyrics,
    QrcType,
    SearchInfo,
    SearchType,
    SongInfo,
    SongListInfo,
    SongListType,
    Source,
)
from LDDC.core.decryptor import qrc_decrypt
from LDDC.core.parser.qrc import qrc_str_parse
from LDDC.core.parser.utils import judge_lyrics_type

from .models import CloudAPI

PAGESIZE = 20
LEGACY_SEARCH_URL = "https://c.y.qq.com/soso/fcgi-bin/search_for_qq_cp"
LEGACY_LYRIC_URL = "https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg"
LEGACY_HEADERS = {"Referer": "https://y.qq.com/", "user-agent": "okhttp/3.14.9"}


class QMAPI(CloudAPI):
    """QQ音乐接口

    u.y.qq.com 的 musicu.fcg 搜索已于 2026-12 对匿名请求全面风控(错误码 2001 / 空结果),
    所以歌曲搜索与歌词走 c.y.qq.com 的旧版 fcgi(实测可用),
    专辑/歌单曲目仍用 musicu.fcg。旧版接口不提供专辑/歌单搜索, 这两种搜索类型不再支持。
    """

    source = Source.QM
    supported_search_types = (SearchType.SONG,)

    def __init__(self) -> None:
        self.client = httpx.Client(
            headers={
                "cookie": "tmeLoginType=-1;",
                "content-type": "application/json",
                "accept-encoding": "gzip",
                "user-agent": "okhttp/3.14.9",
            },
            http2=True,
        )
        self.comm = {
            "ct": 11,
            "cv": "1003006",
            "v": "1003006",
            "os_ver": "15",
            "phonetype": "24122RKC7C",
            "rom": "Redmi/miro/miro:15/AE3A.240806.005/OS2.0.105.0.VOMCNXM:user/release-keys",
            "tmeAppID": "qqmusiclight",
            "nettype": "NETWORK_WIFI",
            "udid": "0",
        }

    def request(self, method: str, module: str, param: dict) -> dict:
        """请求 musicu.fcg 接口

        Args:
            method (str): 请求方法
            module (str): 请求模块
            param (dict): 请求参数

        Returns:
            dict: 响应数据

        """
        data = json.dumps(
            {
                "comm": self.comm,
                "request": {
                    "method": method,
                    "module": module,
                    "param": param,
                },
            },
            ensure_ascii=False,
            separators=(",", ":"),
        ).encode("utf-8")
        response = self.client.post("https://u.y.qq.com/cgi-bin/musicu.fcg", content=data)
        response.raise_for_status()
        response_data = response.json()
        if response_data["code"] != 0 or response_data["request"]["code"] != 0:
            msg = "qm API请求错误,错误码:" + str(response_data["code"] if response_data["code"] != 0 else response_data["request"]["code"])
            raise APIRequestError(msg)
        return response_data["request"]["data"]

    def _request_legacy(self, url: str, params: dict, error_label: str) -> dict:
        """请求旧版 fcgi 接口, 以 retcode/code 均为 0 视为成功"""
        response = self.client.get(url, params=params, headers=LEGACY_HEADERS)
        response.raise_for_status()
        response_data = response.json()
        code = response_data.get("retcode", response_data.get("code"))
        if code != 0:
            msg = f"qm {error_label}请求错误,错误码:{code}"
            raise APIRequestError(msg)
        return response_data

    def search(self, keyword: str, search_type: SearchType, page: int = 1) -> APIResultList[SongInfo]:
        """搜索歌曲

        Args:
            keyword (str): 搜索关键词
            search_type (SearchType): 搜索类型, 仅支持 SearchType.SONG
            page (int, optional): 页码. Defaults to 1.

        Returns:
            APIResultList[SongInfo]: 搜索结果

        """
        if search_type != SearchType.SONG:
            msg = f"Unsupported search type: {search_type}"
            raise ValueError(msg)
        data = (
            self._request_legacy(
                LEGACY_SEARCH_URL,
                {"format": "json", "w": keyword, "n": PAGESIZE, "p": page, "cr": 1, "t": 0},
                "旧版搜索",
            ).get("data")
            or {}
        )
        song_data = data.get("song") or {}
        songinfos = [
            SongInfo(
                source=self.source,
                id=str(song["songid"]),
                mid=song["songmid"],
                title=song["songname"],
                artist=Artist(singer["name"] for singer in song.get("singer") or [] if singer.get("name")),
                album=song.get("albumname"),
                duration=int(song["interval"]) * 1000,
            )
            for song in song_data.get("list") or []
            if song.get("songid") and song.get("songmid") and song.get("songname")
        ]
        start_index = (page - 1) * PAGESIZE
        total = int(song_data.get("totalnum") or 0)
        logger.debug(f"qm 搜索 {keyword!r} 第 {page} 页: {len(songinfos)} 条, 总数 {total}")
        return APIResultList(
            songinfos,
            SearchInfo(
                source=self.source,
                keyword=keyword,
                search_type=search_type,
                page=page,
            ),
            (start_index, start_index + len(songinfos) - 1, total if total > 0 else start_index + len(songinfos)),
        )

    def format_songinfos(self, songinfos: list) -> list[SongInfo]:
        return [
            SongInfo(
                source=self.source,
                id=str(info["id"]),
                mid=info["mid"],
                title=info["title"],
                subtitle=info["subtitle"],
                artist=Artist(singer["name"] for singer in info["singer"] if singer["name"] != ""),
                album=info["album"]["name"],
                duration=info["interval"] * 1000,
            )
            for info in songinfos
        ]

    def get_songlist(self, songlist_info: SongListInfo) -> APIResultList[SongInfo]:
        match songlist_info.type:
            case SongListType.ALBUM:
                param = {"albumID": int(songlist_info.id), "order": 2, "begin": 0, "num": -1}
                songs = [song["songInfo"] for song in self.request("GetAlbumSongList", "music.musichallAlbum.AlbumSongList", param)["songList"]]
            case SongListType.SONGLIST:
                param = {
                    "disstid": int(songlist_info.id),
                    "dirid": 0,
                    "onlysonglist": 0,
                    "song_begin": 0,
                    "song_num": -1,
                    "userinfo": 1,
                    "pic_dpi": 800,
                    "orderlist": 1,
                }
                songs = self.request("CgiGetDiss", "srf_diss_info.DissInfoServer", param)["songlist"]
            case _:
                raise NotImplementedError
        return APIResultList(self.format_songinfos(songs), songlist_info, (0, len(songs) - 1, len(songs)))

    @staticmethod
    def _decode_legacy_lyric(data: str, parser: Callable[[str], tuple[dict, object]]) -> tuple[dict, object] | None:
        """解析旧版歌词字段: 非空时为 base64 编码的歌词文本"""
        if not data:
            return None
        try:
            text = b64decode(data).decode("utf-8")
        except (ValueError, UnicodeDecodeError):
            logger.exception("qm 旧版歌词解码失败, 已跳过")
            return None
        if not text.strip():
            return None
        return parser(text)

    def get_lyrics(self, info: SongInfo) -> Lyrics:
        """获取歌词

        逐字歌词(qrc)与翻译/罗马音只由 musicu.fcg 的 lyric 字段(加密 QRC, 含逐字时间)提供;
        旧版歌词接口只有按行 LRC, 作为 musicu 失败时的兜底。

        Args:
            info (SongInfo): 歌曲信息

        Returns:
            Lyrics: 歌词

        """
        if info.title is None or info.album is None or not info.id or info.duration is None:
            msg = "缺少必要参数"
            raise APIParamsError(msg)

        try:
            lyrics = self._get_lyrics_musicu(info)
        except (APIRequestError, httpx.HTTPError, ValueError, KeyError):
            logger.warning("qm musicu 歌词接口请求失败, 回退到旧版歌词接口", exc_info=True)
            lyrics = Lyrics(info)

        if lyrics.get("orig"):
            return lyrics

        try:
            fallback = self._get_lyrics_legacy(info)
        except (APIRequestError, httpx.HTTPError, ValueError):
            logger.exception("qm 旧版歌词接口请求失败")
            return lyrics

        for key, value in fallback.items():
            if value:
                lyrics[key] = value
                lyrics.types[key] = fallback.types[key]
        if lyrics["orig"]:
            lyrics.tags = fallback.tags
        return lyrics

    def _get_lyrics_legacy(self, info: SongInfo) -> Lyrics:
        """旧版歌词接口: 只有按行 LRC"""
        response = self._request_legacy(
            LEGACY_LYRIC_URL,
            {"songmid": info.mid, "songid": info.id, "g_tc": 1, "format": "json", "nobase64": 0},
            "歌词",
        )
        lyrics = Lyrics(info)
        parsed = self._decode_legacy_lyric(response.get("lyric", ""), qrc_str_parse)
        if parsed:
            lyrics.tags, lyric = parsed
            if lyric:
                lyrics["orig"] = lyric
                lyrics.types["orig"] = judge_lyrics_type(lyric)
        for key, field in [("ts", "trans"), ("roma", "roma")]:
            parsed = self._decode_legacy_lyric(response.get(field, ""), qrc_str_parse)
            if parsed:
                if not lyrics["orig"]:
                    lyrics.tags = parsed[0]
                if parsed[1]:
                    lyrics[key] = parsed[1]
                    lyrics.types[key] = judge_lyrics_type(parsed[1])
        return lyrics

    def _get_lyrics_musicu(self, info: SongInfo) -> Lyrics:
        """musicu.fcg 歌词接口: lyric/trans/roma 均为加密 QRC(逐字)"""
        param = {
            "albumName": b64encode(info.album.encode()).decode(),
            "crypt": 1,
            "ct": 19,
            "cv": 2111,
            "interval": info.duration // 1000,  # 单位为秒
            "lrc_t": 0,
            "qrc": 1,
            "qrc_t": 0,
            "roma": 1,
            "roma_t": 0,
            "singerName": b64encode(str(info.artist).encode()).decode() if info.artist else b64encode(b"").decode(),
            "songID": int(info.id),
            "songName": b64encode(info.title.encode()).decode(),
            "trans": 1,
            "trans_t": 0,
            "type": 0,
        }

        response = self.request("GetPlayLyricInfo", "music.musichallSong.PlayLyricInfo", param)
        lyrics = Lyrics(info)
        for key, value in [("orig", "lyric"), ("ts", "trans"), ("roma", "roma")]:
            lrc = response.get(value)
            lrc_t = response.get("qrc_t") or response.get("lrc_t") if value == "lyric" else response.get(value + "_t")
            if not lrc or not lrc_t:
                continue
            lyric = qrc_decrypt(lrc, QrcType.CLOUD)
            if lyric is None:
                continue
            tags, lyric = qrc_str_parse(lyric)
            if key == "orig":
                lyrics.tags = tags
            lyrics[key] = lyric
            lyrics.types[key] = judge_lyrics_type(lyric)
        return lyrics

    def get_lyricslist(self, song_info: SongInfo) -> list:
        raise NotImplementedError
