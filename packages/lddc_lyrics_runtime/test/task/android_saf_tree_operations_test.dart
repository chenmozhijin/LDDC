import 'dart:async';

import 'package:lddc_lyrics_runtime/lddc_lyrics_runtime.dart';
import 'package:test/test.dart';

const _root = 'content://provider/tree/primary%3AMusic';
const _other = 'content://provider/tree/primary%3AOther';

void main() {
  test('没有活动引用时直接释放，通知使用系统原始URI', () async {
    final operations = AndroidSafTreeOperations();
    addTearDown(operations.close);
    final events = <String>[];
    operations.revoked.listen(events.add);
    var releases = 0;
    await operations.revoke(
      treeUri: _root,
      release: () async {
        releases++;
      },
    );
    expect(releases, 1);
    expect(events, [_root]);
    expect(operations.activeCount, 0);
  });

  test('取消所有使用者后等待各自清理，其他根继续使用', () async {
    final operations = AndroidSafTreeOperations();
    addTearDown(operations.close);
    var cancelled = 0;
    final first = operations.register(
      treeUris: [_root],
      cancel: () {
        cancelled++;
      },
    );
    final second = operations.register(
      treeUris: [_root, _other],
      cancel: () {
        cancelled++;
      },
    );
    final unrelated = operations.register(
      treeUris: [_other],
      cancel: () => fail('不能取消其他根'),
    );
    var released = false;
    final revoke = operations.revoke(
      treeUri: _root,
      release: () async {
        released = true;
      },
    );
    expect(cancelled, 2);
    expect(released, isFalse);
    expect(operations.activeCount, 3);
    first.finish();
    await Future<void>.value();
    expect(released, isFalse);
    second.finish();
    await revoke;
    expect(released, isTrue);
    expect(operations.activeCount, 1);
    unrelated.finish();
  });

  test('先禁止同根新作业再取消，重复撤权共享同一调用', () async {
    final operations = AndroidSafTreeOperations();
    addTearDown(operations.close);
    final releaseGate = Completer<void>();
    final releaseStarted = Completer<void>();
    var releases = 0;
    final op = operations.register(
      treeUris: [_root],
      cancel: () {
        expect(
          () => operations.register(treeUris: [_root], cancel: () {}),
          throwsA(isA<AndroidSafTreeReleasingException>()),
        );
      },
    );
    final first = operations.revoke(
      treeUri: _root,
      release: () async {
        releases++;
        releaseStarted.complete();
        await releaseGate.future;
      },
    );
    final second = operations.revoke(
      treeUri: _root,
      release: () async => fail('重复调用了原生'),
    );
    expect(identical(first, second), isTrue);
    final other = operations.register(treeUris: [_other], cancel: () {});
    op.finish();
    await releaseStarted.future;
    expect(releases, 1);
    expect(
      () => operations.register(treeUris: [_root], cancel: () {}),
      throwsA(isA<AndroidSafTreeReleasingException>()),
    );
    releaseGate.complete();
    await first;
    other.finish();
  });

  test('原生失败保留错误，不广播已释放，下一次可重试', () async {
    final operations = AndroidSafTreeOperations();
    addTearDown(operations.close);
    final events = <String>[];
    operations.revoked.listen(events.add);
    final failure = StateError('platform failed');
    await expectLater(
      operations.revoke(
        treeUri: _root,
        release: () async {
          throw failure;
        },
      ),
      throwsA(same(failure)),
    );
    expect(events, isEmpty);
    await operations.revoke(treeUri: _root, release: () async {});
    expect(events, [_root]);
  });

  test('树身份匹配根和树内文档，不混淆不同authority或ID大小写', () async {
    final operations = AndroidSafTreeOperations();
    addTearDown(operations.close);
    var cancelled = false;
    final op = operations.register(
      treeUris: ['$_root/document/primary%3AMusic%2Fa.mp3'],
      cancel: () {
        cancelled = true;
      },
    );
    final revoke = operations.revoke(treeUri: _root, release: () async {});
    expect(cancelled, isTrue);
    op.finish();
    await revoke;
    expect(
      AndroidSafTreeOperations.treeKey(_root),
      isNot(
        AndroidSafTreeOperations.treeKey(_root.replaceFirst('Music', 'music')),
      ),
    );
    expect(
      AndroidSafTreeOperations.treeKey(_root),
      isNot(
        AndroidSafTreeOperations.treeKey(
          _root.replaceFirst('provider', 'other'),
        ),
      ),
    );
  });

  test('异常路径finally归还登记，finish幂等', () async {
    final operations = AndroidSafTreeOperations();
    addTearDown(operations.close);
    final failure = Exception('work failed');
    Future<void> work() async {
      final op = operations.register(treeUris: [_root], cancel: () {});
      try {
        throw failure;
      } finally {
        op.finish();
        op.finish();
      }
    }

    await expectLater(work(), throwsA(same(failure)));
    expect(operations.activeCount, 0);
    await operations.revoke(treeUri: _root, release: () async {});
  });

  test('关闭等待在途作业收尾，拒绝新登记且不提前完成done', () async {
    final operations = AndroidSafTreeOperations();
    var cancelled = false;
    final op = operations.register(
      treeUris: [_root],
      cancel: () {
        cancelled = true;
      },
    );
    var closed = false;
    final closing = operations.close().then((_) {
      closed = true;
    });
    expect(cancelled, isTrue);
    expect(closed, isFalse);
    expect(operations.activeCount, 1);
    expect(
      () => operations.register(treeUris: [_other], cancel: () {}),
      throwsStateError,
    );
    op.finish();
    await closing;
    expect(operations.activeCount, 0);
    expect(closed, isTrue);
    await operations.close();
  });
}
