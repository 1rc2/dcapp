import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/di/maintenance_providers.dart';
import '../../domain/reminder/reminder_controller.dart';
import '../../domain/reminder/reminder_settings.dart';
import '../../platform/reminder/reminder_channel.dart';
import '../common/status_views.dart';

/// P35 每日提醒：普通通知 / 闹钟两种方式，权限申请与降级，测试提醒。
class ReminderSettingsPage extends ConsumerStatefulWidget {
  const ReminderSettingsPage({super.key});

  @override
  ConsumerState<ReminderSettingsPage> createState() =>
      _ReminderSettingsPageState();
}

class _ReminderSettingsPageState extends ConsumerState<ReminderSettingsPage>
    with WidgetsBindingObserver {
  ReminderSettings? _settings;
  ReminderPermissionInfo? _permissions;
  bool _busy = false;
  String? _notice;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 从系统「闹钟和提醒」授权页返回后要重新读权限，否则页面还显示未授权。
    if (state == AppLifecycleState.resumed) _load();
  }

  Future<void> _load() async {
    final service = ref.read(reminderServiceProvider);
    final settings = await service.load();
    final permissions = await service.permissions();
    if (!mounted) return;
    setState(() {
      _settings = settings;
      _permissions = permissions;
    });
  }

  Future<void> _apply(ReminderSettings next) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _notice = null;
    });
    final result = await ref.read(reminderServiceProvider).apply(next);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _settings = result.settings;
    });
    await _load();
    if (!mounted) return;
    switch (result.status) {
      case ReminderApplyStatus.scheduled:
        showToast(
          context,
          result.exactUsed
              ? '已开启，每天 ${result.settings.timeLabel} 准点响铃'
              : '已开启，每天约 ${result.settings.timeLabel} 提醒',
        );
      case ReminderApplyStatus.disabled:
        showToast(context, '已关闭每日提醒');
      case ReminderApplyStatus.notificationDenied:
        setState(() => _notice = '通知权限未授予，提醒不会生效。可以到系统设置里打开通知。');
      case ReminderApplyStatus.downgraded:
        setState(() => _notice = '精确闹钟权限未开启，已改为普通通知，可能延迟十几分钟。');
      case ReminderApplyStatus.unsupported:
        setState(() => _notice = '当前平台暂不支持每日提醒，后续版本会补上。');
    }
  }

  Future<void> _toggle(bool value) async {
    final settings = _settings;
    if (settings == null) return;
    await _apply(settings.copyWith(enabled: value));
  }

  Future<void> _pickTime() async {
    final settings = _settings;
    if (settings == null) return;
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: settings.hour, minute: settings.minute),
      helpText: '选择每天提醒的时间',
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
        child: child!,
      ),
    );
    if (picked == null) return;
    final (hour, minute) = ReminderSettings.roundToStep(
      picked.hour,
      picked.minute,
    );
    await _apply(settings.copyWith(hour: hour, minute: minute));
  }

  Future<void> _switchMode(ReminderMode mode) async {
    final settings = _settings;
    if (settings == null || mode == settings.mode) return;
    if (mode == ReminderMode.notification) {
      await _apply(settings.copyWith(mode: mode));
      return;
    }
    final go = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('切到闹钟方式？'),
        content: Text(
          '闹钟方式需要「闹钟和提醒」权限，才能在 ${settings.timeLabel} 准点响铃。'
          '不需要准点可以继续用普通通知（系统可能延迟十几分钟）。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('保持普通通知'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('去授权'),
          ),
        ],
      ),
    );
    if (go != true) return;
    await ref.read(reminderServiceProvider).requestExactAlarmPermission();
    if (!mounted) return;
    await _apply(settings.copyWith(mode: mode));
  }

  Future<void> _sendTest() async {
    try {
      await ref.read(reminderServiceProvider).sendTest();
      if (mounted) showToast(context, '已发出一条测试提醒');
    } on ReminderUnsupported {
      if (mounted) setState(() => _notice = '当前平台暂不支持每日提醒，后续版本会补上。');
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final settings = _settings;
    return Scaffold(
      appBar: AppBar(title: const Text('每日提醒')),
      body: settings == null
          ? const ListSkeleton(count: 4)
          : ListView(
              padding: const EdgeInsets.only(bottom: 32),
              children: [
                SwitchListTile(
                  title: const Text('每日提醒'),
                  subtitle: const Text('默认关闭；只发学习提醒，不发广告。'),
                  value: settings.enabled,
                  onChanged: _busy ? null : _toggle,
                ),
                if (_notice != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        NoticeBar(
                          message: _notice!,
                          severity: NoticeSeverity.warning,
                        ),
                        const SizedBox(height: 4),
                        TextButton(
                          onPressed: () async {
                            await ref
                                .read(reminderServiceProvider)
                                .openNotificationSettings();
                          },
                          child: const Text('去系统设置'),
                        ),
                      ],
                    ),
                  ),
                const Divider(height: 24),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        '提醒方式',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 8),
                      SegmentedButton<ReminderMode>(
                        segments: const [
                          ButtonSegment(
                            value: ReminderMode.notification,
                            label: Text('普通通知'),
                          ),
                          ButtonSegment(
                            value: ReminderMode.alarm,
                            label: Text('闹钟（准点）'),
                          ),
                        ],
                        selected: {settings.mode},
                        onSelectionChanged: _busy
                            ? null
                            : (value) {
                                _switchMode(value.first);
                              },
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '普通通知不需要特殊权限，可能有十几分钟误差；闹钟方式需要「闹钟和提醒」权限。',
                        style: TextStyle(
                          fontSize: 11,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                ListTile(
                  title: const Text('提醒时间'),
                  subtitle: Text(
                    settings.timeLabel,
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  trailing: const Icon(Icons.schedule),
                  onTap: _busy ? null : _pickTime,
                ),
                SwitchListTile(
                  title: const Text('只在有任务时提醒'),
                  subtitle: const Text('开启后，已完成当天任务就不打扰；关闭则每天固定提醒一次。'),
                  value: settings.onlyWhenPending,
                  onChanged: _busy
                      ? null
                      : (value) =>
                            _apply(settings.copyWith(onlyWhenPending: value)),
                ),
                const Divider(height: 24),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHighest.withValues(
                        alpha: 0.6,
                      ),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          '提醒预览',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          settings.preview(reviews: 46, newWords: 20),
                          style: const TextStyle(fontSize: 13, height: 1.5),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: OutlinedButton.icon(
                    onPressed: _busy ? null : _sendTest,
                    icon: const Icon(Icons.notifications_active_outlined),
                    label: const Text('发一条测试提醒'),
                  ),
                ),
                const SizedBox(height: 16),
                if (_permissions != null && !_permissions!.notifications)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: const NoticeBar(
                      message: '通知权限未授予，提醒不会生效。到系统设置里允许通知后再打开开关。',
                      severity: NoticeSeverity.warning,
                    ),
                  ),
                if (_permissions != null &&
                    settings.mode == ReminderMode.alarm &&
                    !_permissions!.exactAlarms)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: const NoticeBar(
                      message: '精确闹钟权限未开启，已改为普通通知，可能延迟十几分钟。',
                      severity: NoticeSeverity.warning,
                    ),
                  ),
                const SizedBox(height: 12),
                ExpansionTile(
                  title: const Text('收不到提醒？', style: TextStyle(fontSize: 13)),
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                      child: Text(
                        '1. 系统设置里允许「背单词」发通知；\n'
                        '2. 电池优化 / 自启动白名单里允许本应用后台运行；\n'
                        '3. 闹钟方式还需要「闹钟和提醒」权限；\n'
                        '4. 国产系统可能限制后台任务，普通通知本身也有十几分钟误差。',
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.6,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                    '提醒里的数字与计划页同源，按 04:00 学习日计算；通知内容不包含任何单词，避免锁屏泄露词表。',
                    style: TextStyle(
                      fontSize: 11,
                      height: 1.5,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}
