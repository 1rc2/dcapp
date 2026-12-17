import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/di/ai_providers.dart';

/// AI 入口统一闸门：没有可用配置时只做引导，绝不发请求，也不影响主功能。
Future<bool> requireAiConfigured(
  BuildContext context,
  WidgetRef ref, {
  required String action,
}) async {
  AiAvailability availability;
  try {
    availability = await ref.read(aiAvailabilityProvider.future);
  } on Object catch (error) {
    availability = AiAvailability(keyError: '配置读取失败：$error');
  }
  if (availability.configured) return true;
  if (!context.mounted) return false;

  final message = availability.needsReentry
      ? availability.keyError ?? '密钥读取失败，请重新填写 Key。'
      : '还没有配置 AI。配置后可以用 AI 出题、评分、诊断；不配置也能正常背单词。';
  final goConfigure = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(availability.needsReentry ? '需要重新填写 Key' : '还不能$action'),
      content: Text(message),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: const Text('知道了'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext, true),
          child: Text(availability.needsReentry ? '重新填写' : '去配置'),
        ),
      ],
    ),
  );
  if (goConfigure == true && context.mounted) {
    await context.push('/settings/ai');
  }
  return false;
}
