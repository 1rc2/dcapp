import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/di/ai_providers.dart';
import '../../domain/ai/ai_availability.dart';

/// AI 入口统一闸门：没有可用配置时只做引导，绝不发请求，也不影响主功能。
///
/// 三态文案分开说清楚缺什么，不把「没配置」显示成故障。
Future<bool> requireAiConfigured(
  BuildContext context,
  WidgetRef ref, {
  required String action,
}) async {
  AiAvailability availability;
  try {
    availability = await ref.read(aiAvailabilityProvider.future);
  } on Object catch (error) {
    availability = AiAvailability(
      state: AiConfigState.keyUnreadable,
      keyError: '配置读取失败：$error',
    );
  }
  if (availability.ready) return true;
  if (!context.mounted) return false;

  final goConfigure = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(
        availability.needsReentry ? '需要重新填写 Key' : '还不能$action',
      ),
      content: Text(availability.missingReason),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: const Text('知道了'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext, true),
          child: Text(availability.actionLabel),
        ),
      ],
    ),
  );
  if (goConfigure == true && context.mounted) {
    await context.push('/settings/ai');
  }
  return false;
}

/// 未配置时整页替换的引导卡（06 文档 A1.6）。
class AiGuideCard extends StatelessWidget {
  const AiGuideCard({
    super.key,
    required this.availability,
    this.onConfigure,
    this.onBack,
  });

  final AiAvailability availability;
  final VoidCallback? onConfigure;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 72,
              height: 72,
              decoration: BoxDecoration(
                color: scheme.primaryContainer.withValues(alpha: 0.5),
                shape: BoxShape.circle,
              ),
              child: Icon(
                availability.needsReentry
                    ? Icons.key_off_outlined
                    : Icons.auto_awesome_outlined,
                size: 34,
                color: scheme.primary,
              ),
            ),
            const SizedBox(height: 18),
            Text(
              availability.needsReentry ? '需要重新填写 AI Key' : '还没有配置 AI',
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            Text(
              availability.needsReentry
                  ? '${availability.missingReason}\n重新填写后即可继续使用 AI 对话与阅读测试。'
                  : '配置后可以用 AI 对话、生成阅读测试；不配置也能正常背单词、刷题和复习。',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13,
                height: 1.5,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 20),
            FilledButton(
              onPressed: onConfigure,
              child: Text(availability.actionLabel),
            ),
            if (onBack != null) ...[
              const SizedBox(height: 8),
              TextButton(onPressed: onBack, child: const Text('返回')),
            ],
          ],
        ),
      ),
    );
  }
}
