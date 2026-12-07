import 'package:flutter_test/flutter_test.dart';
import 'package:lddc/src/app/bootstrap/app_bootstrap_storage.dart'
    as bootstrap_storage;
import 'package:lddc/src/app/bootstrap/app_entrypoint.dart' as entrypoint_stub;
import 'package:lddc/src/app/bootstrap/app_entrypoint_io.dart' as entrypoint_io;
import 'package:lddc/src/app/bootstrap/desktop_service_entrypoint_runner.dart'
    as service_entrypoint;
import 'package:lddc/src/app/bootstrap/owned_provider_container_scope.dart'
    as owned_scope;
import 'package:lddc/src/features/library_link_manager/application/library_link_manager_dependencies.dart'
    as library_link_dependencies;
import 'package:lddc/src/features/settings/presentation/widgets/settings_saf_permissions.dart'
    as saf_permissions;
import 'package:lddc/src/infra/storage/legacy_data_migration_runner.dart'
    as legacy_migration;
import 'package:lddc/src/infra/storage/local_song_lyrics_db_support.dart'
    as library_database;
import 'package:lddc/src/shared/ui/error/app_error_presenter.dart'
    as error_presentation;
import 'package:lddc/main.dart' as application_main;
import 'package:lddc/panel_embedded_main.dart' as embedded_panel_main;

void main() {
  test('production entrypoint and support libraries load in VM coverage', () {
    // 这些入口由桌面/原生宿主启动，VM 页面用例不会自然加载，显式纳入应用 LCOV。
    final List<Object> productionLibraries = <Object>[
      application_main.main,
      application_main.panelEmbeddedMain,
      application_main.runHiddenDesktopServiceEntrypoint,
      embedded_panel_main.runPanelEmbeddedMain,
      bootstrap_storage.createBootstrapConfigRepository,
      bootstrap_storage.registerBootstrapStoragePorts,
      entrypoint_stub.runAppEntrypoint,
      entrypoint_io.runAppEntrypoint,
      service_entrypoint.DesktopServiceEntrypointRunner,
      owned_scope.OwnedProviderContainerScope,
      library_link_dependencies.libraryLinkManagerDependenciesProvider,
      saf_permissions.SettingsSafPermissions,
      legacy_migration.LegacyDataMigrationRunner,
      library_database.LocalSongLyricsDbValidator,
      error_presentation.AppErrorPresenter,
    ];

    expect(productionLibraries, hasLength(15));
  });
}
