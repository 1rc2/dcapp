import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/domain/update/update_port.dart';

/// 状态口径与「谁覆盖谁」的规则都收在这层，页面只管照着画。
void main() {
  DownloadSnapshot snapshot({
    UpdateDownloadStatus status = UpdateDownloadStatus.downloading,
    int received = 0,
    int total = 1000,
    double speed = 0,
    String sha1 = 'aaaa',
    String? message,
    String? path,
    int updatedAtMs = 1,
  }) {
    return DownloadSnapshot(
      status: status,
      received: received,
      total: total,
      speed: speed,
      sha1: sha1,
      message: message,
      path: path,
      updatedAt: DateTime.fromMillisecondsSinceEpoch(updatedAtMs),
    );
  }

  group('状态词', () {
    test('状态文案与需求一致：下载中/已暂停/已失败/校验中/待安装', () {
      expect(UpdateDownloadStatus.downloading.label, '下载中');
      expect(UpdateDownloadStatus.paused.label, '已暂停');
      expect(UpdateDownloadStatus.failed.label, '已失败');
      expect(UpdateDownloadStatus.verifying.label, '校验中');
      expect(UpdateDownloadStatus.readyToInstall.label, '待安装');
    });

    test('区分「在跑」「可继续」「已完成」', () {
      expect(UpdateDownloadStatus.downloading.isActive, isTrue);
      expect(UpdateDownloadStatus.verifying.isActive, isTrue);
      expect(UpdateDownloadStatus.paused.isActive, isFalse);
      expect(UpdateDownloadStatus.paused.isResumable, isTrue);
      expect(UpdateDownloadStatus.failed.isResumable, isTrue);
      expect(UpdateDownloadStatus.cancelled.isResumable, isTrue);
      expect(UpdateDownloadStatus.readyToInstall.isDone, isTrue);
      expect(UpdateDownloadStatus.readyToInstall.isResumable, isFalse);
    });

    test('未知状态字符串解析成 null，不会误判成某个真实状态', () {
      expect(UpdateDownloadStatus.tryParse('downloading'), UpdateDownloadStatus.downloading);
      expect(UpdateDownloadStatus.tryParse('后台下载'), isNull);
      expect(UpdateDownloadStatus.tryParse(null), isNull);
    });
  });

  group('进度计算', () {
    test('比例夹在 0~1，总长为 0 时不除零', () {
      expect(snapshot(received: 500, total: 1000).fraction, 0.5);
      expect(snapshot(received: 2000, total: 1000).fraction, 1.0);
      expect(snapshot(received: 10, total: 0).fraction, 0);
    });

    test('速度已知才给剩余时间', () {
      final withSpeed = snapshot(received: 500, total: 1000, speed: 250);
      expect(withSpeed.remaining, const Duration(seconds: 2));
      expect(snapshot(received: 500, total: 1000).remaining, isNull);
      expect(
        snapshot(received: 1000, total: 1000, speed: 100).remaining,
        isNull,
      );
    });
  });

  group('序列化', () {
    test('存档能原样读回（含失败类型与本地路径）', () {
      final original = DownloadSnapshot(
        status: UpdateDownloadStatus.failed,
        received: 4096,
        total: 8192,
        speed: 1024.5,
        sourceIndex: 1,
        sourceCount: 3,
        sha1: 'deadbeef',
        path: '/tmp/wordbook.apk',
        message: '下载中断，已保留进度，可以重试。',
        kind: 'network',
        updatedAt: DateTime.fromMillisecondsSinceEpoch(1700000000000),
      );
      final restored = DownloadSnapshot.tryParse(original.toJson())!;
      expect(restored.status, UpdateDownloadStatus.failed);
      expect(restored.received, 4096);
      expect(restored.total, 8192);
      expect(restored.speed, 1024.5);
      expect(restored.sourceIndex, 1);
      expect(restored.sourceCount, 3);
      expect(restored.sha1, 'deadbeef');
      expect(restored.path, '/tmp/wordbook.apk');
      expect(restored.message, '下载中断，已保留进度，可以重试。');
      expect(restored.kind, 'network');
      expect(restored.updatedAt, DateTime.fromMillisecondsSinceEpoch(1700000000000));
    });

    test('原生 map 里的数字类型不统一也能解析（int/double/String）', () {
      final parsed = DownloadSnapshot.tryParse({
        'status': 'downloading',
        'received': '512',
        'total': 1024.0,
        'speed': 0,
        'updatedAt': '1700000000000',
      })!;
      expect(parsed.received, 512);
      expect(parsed.total, 1024);
      expect(parsed.speed, 0);
      expect(parsed.updatedAt.millisecondsSinceEpoch, 1700000000000);
    });

    test('缺字段/类型不对直接判为没有断点', () {
      expect(DownloadSnapshot.tryParse({'status': 'downloading'}), isNull);
      expect(DownloadSnapshot.tryParse({'status': 'weird', 'received': 1, 'total': 2}), isNull);
      expect(
        DownloadSnapshot.tryParse({'status': 'downloading', 'received': -1, 'total': 2}),
        isNull,
      );
      expect(DownloadSnapshot.tryParse('not a map'), isNull);
    });
  });

  group('状态流转', () {
    test('正常一轮：下载中 → 校验中 → 待安装', () {
      final reducer = DownloadStateReducer();
      expect(
        reducer.apply(snapshot(status: UpdateDownloadStatus.downloading, received: 100, updatedAtMs: 1)),
        isTrue,
      );
      expect(
        reducer.apply(snapshot(status: UpdateDownloadStatus.verifying, received: 1000, updatedAtMs: 2)),
        isTrue,
      );
      expect(
        reducer.apply(
          snapshot(
            status: UpdateDownloadStatus.readyToInstall,
            received: 1000,
            path: '/tmp/a.apk',
            updatedAtMs: 3,
          ),
        ),
        isTrue,
      );
      expect(reducer.current!.status, UpdateDownloadStatus.readyToInstall);
      expect(reducer.current!.path, '/tmp/a.apk');
    });

    test('暂停后的旧进度事件不会把状态顶回「下载中」', () {
      final reducer = DownloadStateReducer();
      reducer.apply(snapshot(status: UpdateDownloadStatus.downloading, received: 300, updatedAtMs: 50));
      reducer.apply(snapshot(status: UpdateDownloadStatus.paused, received: 400, updatedAtMs: 60));
      // 乱序到达：时间戳更早的进度事件必须被丢掉。
      expect(
        reducer.apply(snapshot(status: UpdateDownloadStatus.downloading, received: 350, updatedAtMs: 40)),
        isFalse,
      );
      expect(reducer.current!.status, UpdateDownloadStatus.paused);
      expect(reducer.current!.received, 400);
    });

    test('重复的相同状态不触发刷新', () {
      final reducer = DownloadStateReducer();
      final first = snapshot(status: UpdateDownloadStatus.downloading, received: 300, updatedAtMs: 10);
      expect(reducer.apply(first), isTrue);
      expect(reducer.apply(first.copyWith(updatedAt: DateTime.fromMillisecondsSinceEpoch(11))), isFalse);
    });

    test('换了安装包（sha1 不同）时直接覆盖，不受时间戳约束', () {
      final reducer = DownloadStateReducer();
      reducer.apply(
        snapshot(status: UpdateDownloadStatus.readyToInstall, sha1: 'old', updatedAtMs: 999),
      );
      expect(
        reducer.apply(
          snapshot(status: UpdateDownloadStatus.downloading, sha1: 'new', updatedAtMs: 1),
        ),
        isTrue,
      );
      expect(reducer.current!.sha1, 'new');
      expect(reducer.current!.status, UpdateDownloadStatus.downloading);
    });

    test('reset 之后重新接受第一份快照', () {
      final reducer = DownloadStateReducer();
      reducer.apply(snapshot(status: UpdateDownloadStatus.failed, updatedAtMs: 100));
      reducer.reset();
      expect(reducer.current, isNull);
      expect(reducer.apply(snapshot(status: UpdateDownloadStatus.downloading, updatedAtMs: 1)), isTrue);
    });
  });

  group('下载结果', () {
    test('取消与暂停是两种结果，页面要分开提示', () {
      expect(const DownloadOutcome.cancelled().cancelled, isTrue);
      expect(const DownloadOutcome.cancelled().paused, isFalse);
      expect(const DownloadOutcome.paused().paused, isTrue);
      expect(const DownloadOutcome.paused().cancelled, isFalse);
      expect(const DownloadOutcome.completed('/tmp/a.apk').path, '/tmp/a.apk');
    });
  });
}
