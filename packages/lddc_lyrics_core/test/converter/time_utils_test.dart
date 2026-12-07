import 'package:lddc_lyrics_core/src/converter/time_utils.dart';
import 'package:test/test.dart';

void main() {
  group('厘秒导出采用中点取偶并保持合法进位', () {
    const cases = <int, (String, String)>{
      -5: ('00:00.00', '00:00:00.00'),
      0: ('00:00.00', '00:00:00.00'),
      5: ('00:00.00', '00:00:00.00'),
      15: ('00:00.02', '00:00:00.02'),
      25: ('00:00.02', '00:00:00.02'),
      1025: ('00:01.02', '00:00:01.02'),
      59995: ('01:00.00', '00:01:00.00'),
      3599995: ('60:00.00', '01:00:00.00'),
    };
    for (final entry in cases.entries) {
      test('${entry.key}ms', () {
        expect(msToRoundedTime(entry.key), entry.value.$1);
        expect(msToAssTimestamp(entry.key), entry.value.$2);
      });
    }
    test('非厘秒格式保留原始毫秒，不受舍入策略影响', () {
      expect(msToFormatTime(1025), '00:01.025');
      expect(msToSrtTimestamp(1025), '00:00:01,025');
    });
  });
}
