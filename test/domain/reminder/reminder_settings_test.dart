import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/domain/reminder/reminder_settings.dart';

void main() {
  test('默认值：关闭、普通通知、20:30、只在有任务时提醒', () {
    const settings = ReminderSettings.defaults;
    expect(settings.enabled, isFalse);
    expect(settings.mode, ReminderMode.notification);
    expect(settings.timeLabel, '20:30');
    expect(settings.onlyWhenPending, isTrue);
    expect(settings.scheduleLabel, '每天约 20:30 提醒');
  });

  test('时间步进 5 分钟，跨小时/跨天正确进位', () {
    expect(ReminderSettings.roundToStep(20, 32), (20, 30));
    expect(ReminderSettings.roundToStep(20, 33), (20, 35));
    expect(ReminderSettings.roundToStep(20, 58), (21, 0));
    expect(ReminderSettings.roundToStep(23, 58), (0, 0));
  });

  test('提醒文案按任务情况变化', () {
    const settings = ReminderSettings();
    expect(
      settings.message(reviews: 46, newWords: 20),
      '今天还有 46 个词要复习、20 个新词没学',
    );
    expect(settings.message(reviews: 8, newWords: 0), '今天还有 8 个词要复习');
    expect(settings.message(reviews: 0, newWords: 5), '今天还有 5 个新词没学');
    expect(settings.message(reviews: 0, newWords: 0), contains('已完成'));
  });

  test('闹钟方式文案强调准点', () {
    const settings = ReminderSettings(enabled: true, mode: ReminderMode.alarm);
    expect(settings.scheduleLabel, '每天 20:30 准点响铃');
    expect(
      settings.preview(reviews: 2, newWords: 3),
      '每天 20:30 准点响铃：今天还有 2 个词要复习、3 个新词没学',
    );
  });

  test('存储映射互逆', () {
    const settings = ReminderSettings(
      enabled: true,
      mode: ReminderMode.alarm,
      hour: 7,
      minute: 5,
      onlyWhenPending: false,
    );
    final stored = settings.toStored();
    expect(stored['enabled'], '1');
    expect(stored['mode'], 'alarm');
    expect(stored['hour'], '7');
    expect(stored['minute'], '5');
    expect(stored['onlyWhenPending'], '0');
    expect(ReminderMode.fromDb(stored['mode']), ReminderMode.alarm);
    expect(ReminderMode.fromDb('unknown'), ReminderMode.notification);
  });
}
