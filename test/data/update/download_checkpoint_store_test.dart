import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:wordbook/data/update/download_checkpoint_store.dart';
import 'package:wordbook/domain/update/update_port.dart';

/// 断点存档：进程被杀后重新进入要能捡回「下到哪儿了」。
void main() {
  late Directory root;
  late DownloadCheckpointStore store;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('wordbook_ckpt_');
    store = DownloadCheckpointStore(root);
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  DownloadSnapshot sample({
    UpdateDownloadStatus status = UpdateDownloadStatus.paused,
    int received = 3000,
    int total = 10000,
  }) {
    return DownloadSnapshot(
      status: status,
      received: received,
      total: total,
      speed: 0,
      sourceIndex: 1,
      sourceCount: 3,
      sha1: 'a' * 40,
      path: p.join(root.path, 'wordbook-aaaaaaaa-universal.apk'),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(1700000000000),
    );
  }

  test('首次启动没有存档：返回 null，不抛错', () async {
    expect(await store.load(), isNull);
  });

  test('存了能读回：状态、字节数、来源、路径都不丢', () async {
    final snapshot = sample();
    await store.save(snapshot);
    expect(await (await store.resolveFile()).exists(), isTrue);

    final loaded = await store.load();
    expect(loaded, isNotNull);
    expect(loaded!.status, UpdateDownloadStatus.paused);
    expect(loaded.received, 3000);
    expect(loaded.total, 10000);
    expect(loaded.sourceIndex, 1);
    expect(loaded.sourceCount, 3);
    expect(loaded.sha1, 'a' * 40);
    expect(loaded.path, snapshot.path);
  });

  test('后写的存档覆盖前面的，不会保留旧进度', () async {
    await store.save(sample(received: 3000));
    await store.save(sample(received: 7000));
    expect((await store.load())!.received, 7000);
  });

  test('存档被写坏（半截 JSON）时当作没有断点，不影响重新下载', () async {
    await store.save(sample());
    await (await store.resolveFile()).writeAsString('{"status":"paused","received":');
    expect(await store.load(), isNull);
  });

  test('字段合法但状态不认识：宁可当作没有断点', () async {
    await store.save(sample());
    await (await store.resolveFile()).writeAsString('{"status":"还在下","received":1,"total":2}');
    expect(await store.load(), isNull);
  });

  test('clear 之后读不到，重新进入按从头下载处理', () async {
    await store.save(sample());
    await store.clear();
    expect(await (await store.resolveFile()).exists(), isFalse);
    expect(await store.load(), isNull);
  });

  test('lazy 目录（path_provider 异步）也能正常落盘', () async {
    final lazy = DownloadCheckpointStore.lazy(() async => root);
    await lazy.save(sample(received: 1234));
    expect((await lazy.load())!.received, 1234);
  });

  test('目录不存在时 save 会自己建目录', () async {
    final nested = Directory(p.join(root.path, 'nested', 'deep'));
    final lazy = DownloadCheckpointStore(nested);
    await lazy.save(sample());
    expect(await (await lazy.resolveFile()).exists(), isTrue);
  });
}
