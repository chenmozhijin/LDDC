import 'package:material_ui/material_ui.dart';

import '../../../../core/accessibility/app_action_semantics.dart';
import '../../../../core/i18n/i18n.dart';
import '../../application/settings_page_controller.dart';
import '../../application/settings_page_models.dart';

/// 系统授权直接显示在现有设置分区，不保存另一份授权数据库。
class SettingsSafPermissions extends StatelessWidget {
  const SettingsSafPermissions({
    required this.payload,
    required this.controller,
    super.key,
  });
  final SettingsPagePayload payload;
  final SettingsPageController controller;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final isReleasing = payload.releasingTreeUri != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          l10n.settingsSafPermissionsTitle,
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 8),
        Text(l10n.settingsSafPermissionsDescription),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          key: const ValueKey('settings_saf_refresh'),
          onPressed: payload.isLoadingTrees || isReleasing
              ? null
              : controller.reloadPersistedTrees,
          icon: const Icon(Icons.refresh),
          label: Text(l10n.settingsSafPermissionsRefresh),
        ),
        if (payload.isLoadingTrees) const LinearProgressIndicator(),
        if (payload.hasTreesError) Text(l10n.settingsSafPermissionsLoadFailed),
        if (!payload.isLoadingTrees &&
            !payload.hasTreesError &&
            payload.persistedTrees.isEmpty)
          Text(l10n.settingsSafPermissionsEmpty),
        if (payload.persistedTrees.isNotEmpty)
          // 授权数量由系统决定；固定可视区域惰性构建，不截断列表也不一次展开全部行。
          SizedBox(
            height: (payload.persistedTrees.length * 88.0).clamp(88, 352),
            child: ListView.builder(
              key: const ValueKey('settings_saf_permissions'),
              itemCount: payload.persistedTrees.length,
              itemBuilder: (context, index) {
                final tree = payload.persistedTrees[index];
                final releasing = payload.releasingTreeUri == tree.uri;
                // 刷新可能排在在途的文件读取之后。允许对已显示的授权请求释放，
                // 由控制器先取消作业，等资源归还后再撤销系统授权。
                final VoidCallback? release = isReleasing
                    ? null
                    : () => controller.releaseTreePermission(tree.uri);
                return ListTile(
                  title: Text(
                    tree.displayName ?? tree.uri,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    [
                      if (tree.readable) l10n.safPermissionRead,
                      if (tree.writable) l10n.safPermissionWrite,
                    ].join(' · '),
                  ),
                  trailing: AppActionSemantics(
                    actionKey: ValueKey('settings_saf_release_${tree.uri}'),
                    identifier: AppSemanticsIdentifiers.settingsSafRelease,
                    label: l10n.settingsSafPermissionsRelease,
                    onTap: release,
                    child: IconButton(
                      tooltip: l10n.settingsSafPermissionsRelease,
                      onPressed: release,
                      icon: releasing
                          ? const SizedBox.square(
                              dimension: 24,
                              child: CircularProgressIndicator(),
                            )
                          : const Icon(Icons.link_off),
                    ),
                  ),
                );
              },
            ),
          ),
        if (payload.releasingTreeUri != null)
          Text(
            l10n.settingsSafPermissionsReleasing,
            key: const ValueKey('settings_saf_releasing'),
          ),
      ],
    );
  }
}
