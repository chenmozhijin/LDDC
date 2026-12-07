import 'dart:io';
import 'dart:async';
import 'package:lddc_lyrics_runtime/src/files/local_file_commit.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory root;
  late File target;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('lddc-commit-test-');
    target = File('${root.path}/lyrics.lrc');
    await target.writeAsString('OLD', flush: true);
  });
  tearDown(() async => root.delete(recursive: true));

  test('新副本写入中失败，旧目标完整且半成品清理', () async {
    await expectLater(
      LocalFileCommit.write(target.path, (file) async {
        await file.writeAsString('PARTIAL');
        throw const FileSystemException('模拟磁盘写失败');
      }),
      throwsA(isA<FileSystemException>()),
    );
    expect(await target.readAsString(), 'OLD');
    expect(await root.list().length, 1);
  });
  test('提交失败保留旧目标、清理暂存并传播原始错误和堆栈', () async {
    const failure = FileSystemException('模拟替换失败');
    final originalStack = StackTrace.fromString('controlled-commit-stack');
    try {
      await LocalFileCommit.write(
        target.path,
        (file) async {
          await file.writeAsString('NEW', flush: true);
        },
        commit: (_, _) async =>
            Error.throwWithStackTrace(failure, originalStack),
      );
      fail('提交失败必须向调用方传播');
    } catch (error, stack) {
      expect(error, same(failure));
      expect(stack.toString(), contains('controlled-commit-stack'));
    }
    expect(await target.readAsString(), 'OLD');
    expect(await root.list().length, 1);
  });
  test('真实文件系统覆盖成功并清理临时目录', () async {
    await LocalFileCommit.write(target.path, (file) async {
      await file.writeAsString('NEW', flush: true);
    });
    expect(await target.readAsString(), 'NEW');
    expect(await root.list().length, 1);
  });
  test('同目标并发写入串行，前一次完成后才启动后一次写入', () async {
    final gate = Completer<void>();
    var secondStarted = false;
    final first = LocalFileCommit.write(target.path, (file) async {
      await gate.future;
      await file.writeAsString('FIRST', flush: true);
    });
    final second = LocalFileCommit.write(target.path, (file) async {
      secondStarted = true;
      await file.writeAsString('SECOND', flush: true);
    });
    await Future<void>.delayed(Duration.zero);
    expect(secondStarted, isFalse);
    gate.complete();
    await Future.wait([first, second]);
    expect(await target.readAsString(), 'SECOND');
    expect(await root.list().length, 1);
  });

  test('相对路径排队后改变工作目录仍提交到调用时的目标', () async {
    final originalDirectory = Directory.current;
    final otherDirectory = await Directory('${root.path}/other').create();
    final firstEntered = Completer<void>();
    final releaseFirst = Completer<void>();
    Future<String>? first;
    Future<String>? second;
    try {
      Directory.current = root;
      first = LocalFileCommit.write(target.path, (file) async {
        firstEntered.complete();
        await releaseFirst.future;
        await file.writeAsString('FIRST', flush: true);
      });
      await firstEntered.future;
      second = LocalFileCommit.write('lyrics.lrc', (file) async {
        await file.writeAsString('SECOND', flush: true);
      });
      // 第二次提交仍在同目标队列中，切换目录不能让锁保护 A、实际却写入 B。
      Directory.current = otherDirectory;
      releaseFirst.complete();
      final results = await Future.wait([first, second]);
      expect(await target.readAsString(), 'SECOND');
      expect(await File('${otherDirectory.path}/lyrics.lrc').exists(), isFalse);
      expect(results, everyElement(p.normalize(target.path)));
    } finally {
      if (!releaseFirst.isCompleted) {
        releaseFirst.complete();
      }
      try {
        await Future.wait([?first, ?second]);
      } finally {
        Directory.current = originalDirectory;
      }
    }
  });

  test('暂存目录已被写入器清除时仍传播原始错误和堆栈', () async {
    const failure = FileSystemException('受控写入失败');
    final originalStack = StackTrace.fromString('controlled-writer-stack');
    try {
      await LocalFileCommit.write(target.path, (file) async {
        await file.parent.delete(recursive: true);
        Error.throwWithStackTrace(failure, originalStack);
      });
      fail('写入失败必须向调用方传播');
    } catch (error, stack) {
      expect(error, same(failure));
      expect(stack.toString(), contains('controlled-writer-stack'));
    }
    expect(await target.readAsString(), 'OLD');
  });

  test('包含点段的等价目标与原路径共享提交锁', () async {
    final firstEntered = Completer<void>();
    final releaseFirst = Completer<void>();
    final secondEntered = Completer<void>();
    final aliasDirectory = await Directory('${root.path}/alias').create();
    final first = LocalFileCommit.write(target.path, (file) async {
      firstEntered.complete();
      await releaseFirst.future;
      await file.writeAsString('FIRST', flush: true);
    });
    await firstEntered.future;
    final second = LocalFileCommit.write(
      '${aliasDirectory.path}/../lyrics.lrc',
      (file) async {
        secondEntered.complete();
        await file.writeAsString('SECOND', flush: true);
      },
    );
    try {
      // gate 明确保持第一次写入在途；超时只用来观察第二次是否错误地提前进入。
      await expectLater(
        secondEntered.future.timeout(const Duration(seconds: 1)),
        throwsA(isA<TimeoutException>()),
      );
    } finally {
      releaseFirst.complete();
      await Future.wait([first, second]);
    }
    expect(await target.readAsString(), 'SECOND');
  });

  test('清理写入器留下的局部辅助目录，不覆盖原始错误', () async {
    const failure = FileSystemException('受控编码失败');
    await expectLater(
      LocalFileCommit.write(target.path, (file) async {
        await file.writeAsString('PARTIAL');
        await Directory('${file.parent.path}/encoder-work').create();
        throw failure;
      }),
      throwsA(same(failure)),
    );
    expect(await target.readAsString(), 'OLD');
    expect(await root.list().length, 1);
  });

  test('写入器未生成文件时不声称存在完整恢复副本', () async {
    await expectLater(
      LocalFileCommit.write(target.path, (_) async {}),
      throwsA(isA<FileSystemException>()),
    );
    expect(await target.readAsString(), 'OLD');
    expect(await root.list().length, 1);
  });

  test('成功提交同时清理本次暂存辅助文件', () async {
    await LocalFileCommit.write(target.path, (file) async {
      await file.writeAsString('NEW', flush: true);
      await File(
        '${file.parent.path}/encoder-state',
      ).writeAsString('temporary');
    });
    expect(await target.readAsString(), 'NEW');
    expect(await root.list().length, 1);
  });

  test('写入器生成目录时拒绝提交，不留下虚假的恢复副本', () async {
    await expectLater(
      LocalFileCommit.write(target.path, (file) async {
        await Directory(file.path).create();
      }),
      throwsA(isA<FileSystemException>()),
    );
    expect(await target.readAsString(), 'OLD');
    expect(await root.list().length, 1);
  });

  test('失败提交清理暂存且不阻塞同目标后续写入', () async {
    const failure = FileSystemException('受控替换失败');
    await expectLater(
      LocalFileCommit.write(
        target.path,
        (file) => file.writeAsString('NEW', flush: true).then((_) {}),
        commit: (_, _) async => throw failure,
      ),
      throwsA(same(failure)),
    );
    expect(await target.readAsString(), 'OLD');
    expect(await root.list().length, 1);
    await LocalFileCommit.write(target.path, (file) async {
      await file.writeAsString('LATEST', flush: true);
    });
    expect(await target.readAsString(), 'LATEST');
    expect(await root.list().length, 1);
  });
}
