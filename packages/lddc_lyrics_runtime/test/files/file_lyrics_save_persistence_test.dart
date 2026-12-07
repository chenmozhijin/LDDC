import 'dart:io';
import 'package:lddc_lyrics_core/lddc_lyrics_core.dart';
import 'package:lddc_lyrics_runtime/lddc_lyrics_runtime.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  test('本地模式矩阵的预览、存在检查、写入落点一致', () async {
    final root = await Directory.systemTemp.createTemp('lddc-save-plan-');
    addTearDown(() => root.delete(recursive: true));
    const persistence = FileLyricsSavePersistence();
    for (final mode in LocalMatchSaveMode.values) {
      for (final name in LocalMatchFileNameMode.values) {
        final music = p.join(root.path, mode.name, name.name, 'music');
        final planned = LyricsSavePlanner.planLocalMatch(
          directoryMode: mode,
          fileNameMode: name,
          localInfo: SongInfo(
            source: Source.local,
            path: p.join(music, 'Album', 'source.mp3'),
            title: 'Local',
          ),
          lyricsInfo: const SongInfo(source: Source.qm, title: 'Cloud'),
          lyricsFormat: LyricsFormat.lineByLineLrc,
          fileNameFormat: '%<title>',
          lyricLangs: ['orig'],
          saveRootPath: p.join(root.path, mode.name, name.name, 'lyrics'),
          songRootPath: music,
          allowLyricsPlaceholder: false,
        );
        final target = planned.target!;
        expect(target.fileName, switch (name) {
          LocalMatchFileNameMode.song => 'source.lrc',
          LocalMatchFileNameMode.formatBySong => 'Local.lrc',
          LocalMatchFileNameMode.formatByLyrics => 'Cloud.lrc',
        });
        expect(await persistence.exists(target: target), isFalse);
        final outcome = await persistence.saveText(target: target, text: '歌词');
        expect(outcome.path, planned.displayPath);
        expect(outcome.displayPath, planned.displayPath);
        expect(await File(outcome.path).readAsString(), '歌词');
        expect(await persistence.exists(target: target), isTrue);
      }
    }
  });
  test('相对路径在规划时固定，SAF URI 不得混入本地目标', () {
    final target = LocalFileTarget(p.join('lyrics', '..', 'test.lrc'));
    expect(p.isAbsolute(target.path), isTrue);
    expect(target.path, p.normalize(p.absolute('test.lrc')));
    expect(
      () => LocalFileTarget('content://provider/tree/root'),
      throwsArgumentError,
    );
  });
}
