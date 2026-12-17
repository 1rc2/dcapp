import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/di/feature_providers.dart';
import '../../app/di/providers.dart';
import '../../core/settings_keys.dart';
import '../../domain/entities/word_definition.dart';
import '../common/status_views.dart';

/// P09 设置：释义加粗、AI（置灰）、备份、词库许可与关于。
class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  bool _exporting = false;

  Future<void> _setBoldMode(BoldMode mode) async {
    await ref.read(settingsRepositoryProvider).write(SettingKeys.boldMode, mode.dbValue);
    ref.invalidate(appSettingsProvider);
  }

  Future<void> _export({required bool excel}) async {
    setState(() => _exporting = true);
    try {
      final service = ref.read(exportPortProvider);
      final outcome = excel
          ? await service.exportXlsx()
          : await service.exportTxt();
      final settings = ref.read(settingsRepositoryProvider);
      await settings.write(SettingKeys.lastExportAt, DateTime.now().toIso8601String());
      await settings.write(SettingKeys.wordsAtLastExport, '${outcome.wordCount}');
      ref.invalidate(appSettingsProvider);
      if (mounted) {
        showToast(context, '已导出 ${outcome.wordCount} 词到「${outcome.fileName}」');
      }
    } on Object catch (error) {
      if (mounted) showToast(context, '导出失败，可能是存储空间不足：$error');
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(appSettingsProvider);
    final dictionary = ref.watch(dictionaryInfoProvider);
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: settings.when(
        loading: () => const ListSkeleton(count: 3),
        error: (error, stack) => ErrorBlock(
          message: '设置读取失败。',
          details: error,
          onRetry: () => ref.invalidate(appSettingsProvider),
        ),
        data: (snapshot) {
          final boldOn = snapshot.boldMode != BoldMode.off;
          final invert = snapshot.boldMode == BoldMode.invert;
          return ListView(
            padding: const EdgeInsets.only(bottom: 32),
            children: [
              const _SectionTitle('释义展示'),
              SwitchListTile(
                title: const Text('加粗区分来源'),
                subtitle: const Text('用户导入的释义加粗；内置词库与 AI 释义常规字重。'),
                value: boldOn,
                onChanged: (value) => _setBoldMode(value ? BoldMode.source : BoldMode.off),
              ),
              SwitchListTile(
                title: const Text('反转加粗对象'),
                subtitle: const Text('内置词库释义加粗，用户释义不加粗；顺序不变。关闭加粗时本项不生效。'),
                value: invert && boldOn,
                onChanged: boldOn
                    ? (value) => _setBoldMode(value ? BoldMode.invert : BoldMode.source)
                    : null,
              ),
              if (!boldOn)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                    '加粗已关闭，来源改用标签区分（我导入 / 内置词库 / AI）。',
                    style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                  ),
                ),
              const Divider(height: 24),
              const _SectionTitle('AI 检验'),
              ListTile(
                enabled: false,
                leading: const Icon(Icons.auto_awesome_outlined),
                title: const Text('AI 出题 / 掌握度 / 诊断'),
                subtitle: const Text('AI 检验暂不可用：还没有配置 API Key。不配也能正常背单词。'),
                trailing: TextButton(
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (context) => AlertDialog(
                      title: const Text('AI 检验暂不可用'),
                      content: const Text('需要先配置 AI 服务商才能用。配好之后可以出题、评分、诊断；不配也能正常背单词。'),
                      actions: [
                        TextButton(onPressed: () => Navigator.pop(context), child: const Text('知道了')),
                      ],
                    ),
                  ),
                  child: const Text('去配置'),
                ),
              ),
              const Divider(height: 24),
              const _SectionTitle('备份与恢复'),
              ListTile(
                title: const Text('上次备份'),
                subtitle: Text(
                  snapshot.lastExportAt == null
                      ? '还没有导出过。数据只存在这台设备，卸载会丢失。'
                      : _formatDate(snapshot.lastExportAt!),
                ),
              ),
              ListTile(
                title: Text(_exporting ? '正在导出…' : '导出全部词书（TXT）'),
                subtitle: const Text('每行「单词|主释义」，UTF-8。'),
                trailing: _exporting
                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.download_outlined),
                onTap: _exporting ? null : () => _export(excel: false),
              ),
              ListTile(
                title: const Text('导出全部词书（Excel）'),
                subtitle: const Text('A=单词、B=主释义、C=补充释义、D=来源；再次导入只会读 A/B 列。'),
                trailing: const Icon(Icons.table_view_outlined),
                onTap: _exporting ? null : () => _export(excel: true),
              ),
              const Divider(height: 24),
              const _SectionTitle('关于'),
              ListTile(
                title: const Text('内置词库'),
                subtitle: dictionary.when(
                  loading: () => const Text('正在读取词库信息…'),
                  error: (error, stack) =>
                      Text('词库信息读取失败：$error', style: TextStyle(color: scheme.error)),
                  data: (info) => Text(
                    'ECDICT 开源词库（MIT）· 内置 6 本官方词书\n'
                    '版本 ${info.meta?.dictVersion ?? 'v2'} · ${info.wordCount} 词\n'
                    '${info.meta?.notice ?? '词库只含单词、音标、中文释义，不含例句与音频。'}',
                  ),
                ),
              ),
              ListTile(
                title: const Text('开源许可'),
                subtitle: const Text('Ecdict（MIT License）· 见 assets/dict/LICENSE-ECDICT.txt'),
                onTap: () => showDialog<void>(
                  context: context,
                  builder: (context) => AlertDialog(
                    title: const Text('开源许可'),
                    content: const SingleChildScrollView(
                      child: Text(
                        '本 App 内置词库来自 Ecdict 开源项目，按 MIT License 使用，只取单词、音标与中文释义字段。\n\n'
                        '完整许可见应用资源 assets/dict/LICENSE-ECDICT.txt。\n\n'
                        '本 App 不提供账号、登录或云端同步，所有词书与学习记录只保存在本机。',
                      ),
                    ),
                    actions: [
                      TextButton(onPressed: () => Navigator.pop(context), child: const Text('知道了')),
                    ],
                  ),
                ),
              ),
              const ListTile(
                title: Text('学习日切换'),
                subtitle: Text('04:00（本地时间）'),
              ),
              const ListTile(
                title: Text('版本'),
                subtitle: Text('0.1.0 · 自制背单词'),
              ),
            ],
          );
        },
      ),
    );
  }

  static String _formatDate(DateTime date) =>
      '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')} '
      '${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: Theme.of(context).colorScheme.primary,
        ),
      ),
    );
  }
}
