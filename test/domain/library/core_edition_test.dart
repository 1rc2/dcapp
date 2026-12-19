import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/domain/library/official_library.dart';

void main() {
  test('核心版词量：30%，至少 500 词，且不超过书本身', () {
    expect(coreEditionWordCount(5059), 1518);
    expect(coreEditionWordCount(3849), 1155);
    expect(coreEditionWordCount(1000), 500, reason: '30% 不足 500 时按 500');
    expect(coreEditionWordCount(400), 400, reason: '小书不能超过总词量');
    expect(coreEditionWordCount(0), 0);
  });

  test('只有 ECDICT 考试词书提供核心版：高频核心书与用户导入词表不拆', () {
    expect(
      supportsCoreEdition(id: 'official_cet4', source: 'ECDICT (MIT)'),
      isTrue,
    );
    expect(
      supportsCoreEdition(id: 'official_highfreq', source: 'ECDICT'),
      isFalse,
    );
    expect(
      supportsCoreEdition(
        id: 'official_liuxiaoyan28',
        source: '用户导入 · 刘晓燕 28考研',
      ),
      isFalse,
    );
  });
}
