import 'package:flutter_test/flutter_test.dart';
import 'package:lddc_lyrics_core/lddc_lyrics_core.dart';
import 'package:lddc_lyrics_runtime/lddc_lyrics_runtime.dart';
import 'package:path/path.dart' as p;

void main() {
  group('搜索保存规划', () {
    test('占位符替换与非法字符转义生成当前平台完整保存路径', () {
      final SongInfo info = SongInfo(
        source: Source.qm,
        id: '12:3',
        title: 'Ti/tle:01',
        artist: SongArtist(<String>['Ar/tist', 'Second']),
      );

      final String folder = p.join('root', 'Save', '%<artist>');
      final String savePath = LyricsSavePlanner.planSearch(
        folder: folder,
        fileNameFormat: '%<artist> - %<title> (%<id>) [%<langs>]',
        songInfo: info,
        lyricLangs: const <String>['orig', 'ts'],
        lyricsFormat: LyricsFormat.lineByLineLrc,
      ).displayPath;

      expect(
        savePath,
        p.normalize(
          p.absolute(
            'root',
            'Save',
            'Ar／tist／Second',
            'Ar／tist／Second - Ti／tle：01 (12：3) [orig-ts].lrc',
          ),
        ),
      );
    });

    test('Windows 路径语义使用显式 Context，不依赖 CI 宿主平台', () {
      final p.Context windows = p.Context(style: p.Style.windows);

      expect(
        windows.join(r'C:\Save', 'Artist', 'Song.lrc'),
        r'C:\Save\Artist\Song.lrc',
      );
      expect(windows.basename(r'C:\Save\Artist\Song.lrc'), 'Song.lrc');
    });

    test('缺失 id 时会移除 (%<id>) 占位块', () {
      final SongInfo info = SongInfo(
        source: Source.qm,
        title: 'OnlyTitle',
        artist: SongArtist(<String>['Singer']),
      );

      final String savePath = LyricsSavePlanner.planSearch(
        folder: 'lyrics',
        fileNameFormat: '%<title> (%<id>)',
        songInfo: info,
        lyricLangs: const <String>['orig'],
        lyricsFormat: LyricsFormat.lineByLineLrc,
      ).displayPath;

      expect(savePath, isNot(contains('%<id>')));
      expect(savePath, isNot(contains('(%<id>)')));
      expect(p.basename(savePath), 'OnlyTitle.lrc');
    });

    test('保存规划的文件名不含目录', () {
      final SongInfo info = SongInfo(
        source: Source.qm,
        id: 'A/01',
        title: 'Title:01',
        artist: SongArtist(<String>['Singer']),
      );

      final String fileName = LyricsSavePlanner.planSearch(
        folder: 'lyrics',
        fileNameFormat: '%<artist> - %<title> (%<id>)',
        songInfo: info,
        lyricLangs: const <String>['orig'],
        lyricsFormat: LyricsFormat.lineByLineLrc,
      ).fileName;

      expect(fileName, 'Singer - Title：01 (A／01).lrc');
      expect(fileName.contains(r'\'), isFalse);
      expect(fileName.contains('/'), isFalse);
    });
  });
}
