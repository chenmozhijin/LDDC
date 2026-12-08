import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lddc/src/core/library_link/library_link.dart';
import 'package:lddc/src/features/library_link_manager/application/library_link_manager_dependencies.dart';
import 'package:lddc/src/features/library_link_manager/application/library_link_manager_page_controller.dart';
import 'package:lddc/src/features/library_link_manager/application/library_link_manager_page_state.dart';
import 'package:lddc/src/features/library_link_manager/application/library_link_manager_usecase.dart';
import 'package:lddc_lyrics_runtime/lddc_lyrics_runtime.dart';

void main() {
  test('初始化失败可重试，并发初始化只建立一个变化订阅', () async {
    final repository = _Repository();
    addTearDown(repository.changes.close);
    final container = ProviderContainer(
      overrides: [
        libraryLinkManagerDependenciesProvider.overrideWithValue(
          LibraryLinkManagerDependencies(
            repository: repository,
            filePicker: _Picker(),
            useCase: _UseCase(),
            returnToSettings: () async {},
          ),
        ),
      ],
    );
    final controller = container.read(
      libraryLinkManagerPageControllerProvider.notifier,
    );
    await controller.initialize();
    expect(
      container.read(libraryLinkManagerPageControllerProvider).notice?.code,
      LibraryLinkManagerNoticeCode.loadFailed,
    );
    final second = controller.initialize();
    final concurrent = controller.initialize();
    expect(repository.initializes, 2);
    repository.ready.complete();
    await Future.wait([second, concurrent]);
    expect(repository.subscriptions, 1);
    expect(repository.changes.hasListener, isTrue);
    container.dispose();
    await Future<void>.delayed(Duration.zero);
    expect(repository.changes.hasListener, isFalse);
  });
}

class _Repository implements LibraryLinkRepository {
  final changes = StreamController<void>.broadcast();
  final ready = Completer<void>();
  var initializes = 0;
  var subscriptions = 0;
  @override
  Future<void> initialize() async {
    initializes++;
    if (initializes == 1) throw StateError('fixture initialize failure');
    await ready.future;
  }

  @override
  Stream<void> watchChanges({bool emitCurrent = false}) {
    subscriptions++;
    return changes.stream;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Picker implements AppFilePicker {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _UseCase implements LibraryLinkManagerUseCase {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
