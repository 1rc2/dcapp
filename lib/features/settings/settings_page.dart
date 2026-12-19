import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/di/ai_providers.dart';
import '../../app/di/feature_providers.dart';
import '../../app/di/maintenance_providers.dart';
import '../../app/di/providers.dart';
import '../../core/app_version.dart';
import '../../core/settings_keys.dart';
import '../../domain/entities/word_definition.dart';
import '../../domain/reminder/reminder_settings.dart';
import '../../platform/files/export_saver.dart';
import '../ai/ai_tools_section.dart';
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
    await ref
        .read(settingsRepositoryProvider)
        .write(SettingKeys.boldMode, mode.dbValue);
    ref.invalidate(appSettingsProvider);
  }

  /// 从备份恢复：先给当前数据再存一份，再覆盖，避免恢复错了没有退路。
  Future<void> _restoreBackup() async {
    final database = ref.read(appDatabaseProvider);
    try {
      final backups = await database.listBackups();
      if (!mounted) return;
      if (backups.isEmpty) {
        showToast(context, '还没有可恢复的备份。每次升级数据库前会自动备份一次。');
        return;
      }
      final picked = await showModalBottomSheet<File>(
        context: context,
        showDragHandle: true,
        builder: (sheetContext) => SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text('选择要恢复的备份', style: TextStyle(fontWeight: FontWeight.w600)),
              ),
              for (final file in backups)
                ListTile(
                  title: Text(_formatDate(file.statSync().modified)),
                  subtitle: Text(file.path.split('/').last),
                  onTap: () => Navigator.pop(sheetContext, file),
                ),
            ],
          ),
        ),
      );
      if (picked == null || !mounted) return;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('恢复这份备份？'),
          content: const Text('当前数据会先自动备份一份，然后用这份备份覆盖。恢复后回到词书页查看。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('恢复'),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
      await database.backupDatabase();
      await database.restoreBackup(picked);
      ref.invalidate(booksOverviewProvider);
      ref.invalidate(studySummaryProvider);
      ref.invalidate(bookOverviewProvider);
      ref.invalidate(officialBookCardsProvider);
      ref.invalidate(appSettingsProvider);
      if (mounted) showToast(context, '已恢复备份。');
    } on Object catch (error) {
      if (mounted) showToast(context, '恢复失败：$error');
    }
  }

  Future<void> _export({bool excel = false, bool anki = false}) async {
    setState(() => _exporting = true);
    try {
      final service = ref.read(exportPortProvider);
      final outcome = anki
          ? await service.exportAnkiTsv()
          : excel
          ? await service.exportXlsx()
          : await service.exportTxt();
      final saved = await saveExportFile(
        sourcePath: outcome.path,
        fileName: outcome.fileName,
      );
      if (!mounted) return;
      if (!saved) {
        showToast(context, '已取消保存；本次导出仍可在下次重新导出。');
        return;
      }
      final settings = ref.read(settingsRepositoryProvider);
      await settings.write(
        SettingKeys.lastExportAt,
        DateTime.now().toIso8601String(),
      );
      await settings.write(
        SettingKeys.wordsAtLastExport,
        '${outcome.wordCount}',
      );
      ref.invalidate(appSettingsProvider);
      if (mounted) {
        showToast(
          context,
          '已保存 ${outcome.wordCount} 词的备份「${outcome.fileName}」',
        );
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
                onChanged: (value) =>
                    _setBoldMode(value ? BoldMode.source : BoldMode.off),
              ),
              SwitchListTile(
                title: const Text('反转加粗对象'),
                subtitle: const Text('内置词库释义加粗，用户释义不加粗；顺序不变。关闭加粗时本项不生效。'),
                value: invert && boldOn,
                onChanged: boldOn
                    ? (value) => _setBoldMode(
                        value ? BoldMode.invert : BoldMode.source,
                      )
                    : null,
              ),
              if (!boldOn)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                    '加粗已关闭，来源改用标签区分（我导入 / 内置词库 / AI）。',
                    style: TextStyle(
                      fontSize: 12,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              const Divider(height: 24),
              const _SectionTitle('学习偏好'),
              // 0.6 起发音/题型/拼写等偏好统一收进「学习偏好」页，避免两套口径。
              ListTile(
                title: const Text('学习偏好'),
                subtitle: const Text('发音、题型开关、拼写范围与提示、选项数、词序。'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => context.push('/settings/learning'),
              ),
              // 0.14：词汇量快速测评独立入口（不依赖词书，也不写学习数据）。
              ListTile(
                title: const Text('词汇量快速测评'),
                subtitle: const Text('按词频抽 30 词自我评估，给出估算区间；不影响学习进度。'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => context.push('/vocab'),
              ),
              const Divider(height: 24),
              const _SectionTitle('AI 工具'),
              const _AiToolsSlot(),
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
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.download_outlined),
                onTap: _exporting ? null : () => _export(excel: false),
              ),
              ListTile(
                title: const Text('导出全部词书（Excel）'),
                subtitle: const Text('A=单词、B=主释义、C=补充释义、D=来源；再次导入只会读 A/B 列。'),
                trailing: const Icon(Icons.table_view_outlined),
                onTap: _exporting ? null : () => _export(excel: true),
              ),
              ListTile(
                title: const Text('导出 Anki 卡片（TSV）'),
                subtitle: const Text('首列单词、次列释义，可直接导入 Anki。换 App 也能把词表带走。'),
                trailing: const Icon(Icons.memory_outlined),
                onTap: _exporting ? null : () => _export(anki: true),
              ),
              ListTile(
                title: const Text('从备份恢复'),
                subtitle: const Text('升级数据库前会自动备份；恢复前也会先备份当前数据。'),
                trailing: const Icon(Icons.restore),
                onTap: _restoreBackup,
              ),
              const Divider(height: 24),
              const _SectionTitle('提醒'),
              ListTile(
                title: const Text('每日提醒'),
                subtitle: Text(
                  _reminderSubtitle(
                    ref.watch(reminderSettingsProvider).asData?.value,
                  ),
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () async {
                  await context.push('/settings/reminder');
                  // 提醒页是 autoDispose 之外的同一进程状态，回来必须重读，
                  // 否则列表里还是「已关闭」。
                  ref.invalidate(reminderSettingsProvider);
                  ref.invalidate(reminderPermissionsProvider);
                },
              ),
              const Divider(height: 24),
              const _SectionTitle('版本与更新'),
              ListTile(
                title: const Text('检查更新'),
                subtitle: Text('当前 $appVersionLabel'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => context.push('/settings/update'),
              ),
              const Divider(height: 24),
              const _SectionTitle('关于'),
              ListTile(
                title: const Text('内置词库'),
                subtitle: dictionary.when(
                  loading: () => const Text('正在读取词库信息…'),
                  error: (error, stack) => Text(
                    '词库信息读取失败：$error',
                    style: TextStyle(color: scheme.error),
                  ),
                  data: (info) => Text(
                    'ECDICT 开源词库（MIT）· 内置 6 本官方词书\n'
                    '版本 ${info.meta?.dictVersion ?? 'v2'} · ${info.wordCount} 词\n'
                    '${info.meta?.notice ?? '词库只含单词、音标、中文释义，不含例句与音频。'}',
                  ),
                ),
              ),
              ListTile(
                title: const Text('内容数据来源'),
                subtitle: const Text('例句 Tatoeba（CC BY 2.0 FR）· 词组 ECDICT（MIT）· 词根自建'),
                onTap: () => showDialog<void>(
                  context: context,
                  builder: (context) => AlertDialog(
                    title: const Text('内容数据来源与许可'),
                    content: const SingleChildScrollView(
                      child: Text(
                        '例句：Tatoeba（https://tatoeba.org），'
                        '按 CC BY 2.0 FR 使用；数据取自 ManyThings 的中英对照校对子集，'
                        '每条例句都带句子链接与许可，未使用 Wiktionary、OpenSubtitles 或 TED 字幕。\n\n'
                        '词组：ECDICT（https://github.com/skywind3000/ECDICT），MIT License，'
                        '只取多词条目的词形与中文释义，按词头归到单词下。\n\n'
                        '词根：自建高频词根表（278 条），释义、说明与示例词均为本项目整理，'
                        '不引用许可不明的第三方词根库。\n\n'
                        '三张内容表只做展示，不参与复习调度、统计或 AI 计量；'
                        '关闭展示开关不会删除任何数据。',
                      ),
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('知道了'),
                      ),
                    ],
                  ),
                ),
              ),
              ListTile(
                title: const Text('开源许可'),
                subtitle: const Text(
                  'Ecdict（MIT License）· 见 assets/dict/LICENSE-ECDICT.txt',
                ),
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
                      TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('知道了'),
                      ),
                    ],
                  ),
                ),
              ),
              const ListTile(
                title: Text('学习日切换'),
                subtitle: Text('04:00（本地时间）'),
              ),
              ListTile(
                title: const Text('版本'),
                subtitle: Text('$appVersionLabel · 自制背单词'),
              ),
            ],
          );
        },
      ),
    );
  }

  static String _reminderSubtitle(ReminderSettings? settings) {
    if (settings == null) return '正在读取…';
    if (!settings.enabled) return '已关闭。开启后每天提醒你复习，不配也能正常背单词。';
    return '已开启 · ${settings.scheduleLabel}';
  }

  static String _formatDate(DateTime date) =>
      '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')} '
      '${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
}

/// AI 工具槽位：配置还在读时只占一行，不闪整块骨架。
class _AiToolsSlot extends ConsumerWidget {
  const _AiToolsSlot();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final availability = ref.watch(aiAvailabilityProvider).asData?.value;
    if (availability == null) {
      return const ListTile(
        leading: Icon(Icons.auto_awesome_outlined),
        title: Text('AI 工具'),
        subtitle: Text('正在读取 AI 配置…'),
      );
    }
    return AiToolsSection(availability: availability);
  }
}

/// AI 区：没有可用配置时只做引导，不发起任何请求。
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
