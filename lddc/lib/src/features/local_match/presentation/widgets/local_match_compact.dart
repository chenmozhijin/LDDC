import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/i18n/i18n.dart';
import '../../application/local_match_page_controller.dart';
import '../../application/local_match_page_state.dart';
import 'local_match_queue.dart';
import 'local_match_rules.dart';

class LocalMatchCompactLayout extends StatelessWidget {
  const LocalMatchCompactLayout({super.key, required this.controller});

  final LocalMatchPageController controller;

  @override
  Widget build(BuildContext context) {
    final double queueHeight = math.max(
      320,
      MediaQuery.of(context).size.height * 0.42,
    );
    return ListView(
      children: <Widget>[
        Consumer(
          builder: (BuildContext context, WidgetRef ref, Widget? child) {
            final LocalMatchPageState state = ref.watch(
              localMatchPageControllerProvider,
            );
            return LocalMatchHeaderCard(
              state: state,
              controller: controller,
              showInlineStartAction: false,
            );
          },
        ),
        const SizedBox(height: 12),
        const LocalMatchErrorDetailsPanel(),
        Consumer(
          builder: (BuildContext context, WidgetRef ref, Widget? child) {
            final LocalMatchPageState state = ref.watch(
              localMatchPageControllerProvider,
            );
            return LocalMatchRuleCard(
              state: state,
              controller: controller,
              collapseAdvanced: false,
              collapseCard: true,
              // 窄屏的校验信息统一由页面底部启动栏和问题清单抽屉展示，
              // 卡片内不再重复渲染，避免同一句话出现两次。
              includeValidation: false,
            );
          },
        ),
        const SizedBox(height: 12),
        SizedBox(
          height: queueHeight,
          child: LocalMatchQueueCard(
            controller: controller,
            desktopMode: false,
            showEmbeddedStatusSummary: true,
          ),
        ),
      ],
    );
  }
}

class LocalMatchHeaderCard extends StatelessWidget {
  const LocalMatchHeaderCard({
    super.key,
    required this.state,
    required this.controller,
    required this.showInlineStartAction,
  });

  final LocalMatchPageState state;
  final LocalMatchPageController controller;
  final bool showInlineStartAction;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              // 安卓端没有"添加文件/文件夹"入口，标题不能沿用桌面端的「导入与执行」，
              // 否则用户会去找一个并不存在的导入按钮。
              state.isAndroidMode
                  ? context.l10n.localMatchAndroidImportAndRunTitle
                  : context.l10n.localMatchImportAndRunTitle,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 12),
            LocalMatchImportActions(
              state: state,
              controller: controller,
              showInlineStartAction: showInlineStartAction,
            ),
            const SizedBox(height: 12),
            LocalMatchPathNotice(state: state),
          ],
        ),
      ),
    );
  }
}
