# SPDX-FileCopyrightText: Copyright (C) 2024-2025 沉默の金 <cmzj@cmzj.org>
# SPDX-License-Identifier: GPL-3.0-only
from LDDC.common.models import SearchType, SongListInfo, SongListType, Source
from LDDC.core.api.lyrics.kg import KGAPI
from LDDC.core.api.lyrics.lrclib import LrclibAPI
from LDDC.core.api.lyrics.ne import NEAPI
from LDDC.core.api.lyrics.qm import QMAPI


def test_neapi() -> None:
    neapi = NEAPI()
    songs = neapi.search("one's future", SearchType.SONG)
    assert len(songs) > 0
    song = songs[1]
    assert song.title
    lyrics = neapi.get_lyrics(song)
    assert lyrics

    songlists = neapi.search("Kud Wafter", SearchType.SONGLIST)
    assert len(songlists) > 0
    songlist = songlists[0]
    assert songlist.title
    songs = neapi.get_songlist(songlist)
    assert len(songs) > 0
    song = songs[0]
    assert song.title
    lyrics = neapi.get_lyrics(song)
    assert lyrics is not None

    albums = neapi.search("Kud Wafter Original SoundTrack", SearchType.ALBUM)
    assert len(albums) > 0
    album = albums[0]
    assert album.title
    songs = neapi.get_songlist(album)
    assert len(songs) > 0
    song = songs[0]
    assert song.title
    lyrics = neapi.get_lyrics(song)
    assert lyrics is not None


def test_qmapi() -> None:
    qmapi = QMAPI()

    songs = qmapi.search("one's future", SearchType.SONG)
    assert len(songs) > 0
    # QQ音乐搜索结果顺序与可用歌词会变动, 取第一个能拿到歌词的结果
    for candidate in songs:
        if qmapi.get_lyrics(candidate)["orig"]:
            song = candidate
            break
    else:
        msg = "one's future 没有一首可用的QQ音乐歌词"
        raise AssertionError(msg)
    assert song.title
    lyrics = qmapi.get_lyrics(song)
    assert lyrics

    # u.y.qq.com 搜索被风控后 QQ音乐源只支持单曲搜索, 专辑曲目仍可用: 直接构造专辑信息验证
    album = SongListInfo(
        source=Source.QM,
        type=SongListType.ALBUM,
        id="8220",
        title="叶惠美",
        imgurl="",
        songcount=None,
        publishtime=None,
        author="周杰伦",
        mid="000MkMni19ClKG",
    )
    songs = qmapi.get_songlist(album)
    assert len(songs) > 0
    song = songs[0]
    assert song.title
    lyrics = qmapi.get_lyrics(song)
    assert lyrics is not None


def test_kgapi() -> None:
    kgapi = KGAPI()

    songs = kgapi.search("アルカテイル", SearchType.SONG)
    assert len(songs) > 0
    song = songs[0]
    assert song.title
    lyrics = kgapi.get_lyrics(song)
    assert lyrics

    songlists = kgapi.search("Kud Wafter", SearchType.SONGLIST)
    assert len(songlists) > 0
    songlist = songlists[0]
    assert songlist.title
    songs = kgapi.get_songlist(songlist)
    assert len(songs) > 0
    song = songs[0]
    assert song.title
    lyrics = kgapi.get_lyrics(song)
    assert lyrics is not None

    albums = kgapi.search("Kud Wafter Original SoundTrack", SearchType.ALBUM)
    assert len(albums) > 0
    album = albums[0]
    assert album.title
    songs = kgapi.get_songlist(album)
    assert len(songs) > 0
    song = songs[0]
    assert song.title
    lyrics = kgapi.get_lyrics(song)
    assert lyrics is not None


def test_Lrclib() -> None:
    lrc_lib_api = LrclibAPI()

    songs = lrc_lib_api.search("アルカテイル", SearchType.SONG)
    assert len(songs) > 0
    song = songs[0]
    assert song.title
    lyrics = lrc_lib_api.get_lyrics(song)
    assert lyrics
