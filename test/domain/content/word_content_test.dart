import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/domain/content/word_content.dart';

void main() {
  const roots = [
    WordRoot(root: 'ab-/abs-', meaning: '离开', variants: ['ab', 'abs']),
    WordRoot(root: 'struct', meaning: '建造', variants: ['struct']),
    WordRoot(root: 'un-', meaning: '不', variants: ['un']),
    WordRoot(root: 'act', meaning: '做', variants: ['act']),
    WordRoot(root: 'port', meaning: '携带', variants: ['port']),
  ];

  test('短变体不做前缀匹配，避免 un- 命中 under', () {
    expect(matchRoots(roots, 'under'), isEmpty);
    expect(matchRoots(roots, 'unhappy'), isEmpty);
  });

  test('长变体允许出现在词中：construct 命中 struct', () {
    final matched = matchRoots(roots, 'construct');
    expect(matched.map((root) => root.root), ['struct']);
  });

  test('contains 不会把 exactly 误判成 act', () {
    expect(matchRoots(roots, 'exactly'), isEmpty);
    expect(matchRoots(roots, 'action').map((root) => root.root), ['act']);
  });

  test('4 个字母的 port 不做 contains，important 不会被误判', () {
    expect(matchRoots(roots, 'important'), isEmpty);
    expect(matchRoots(roots, 'portable').map((root) => root.root), ['port']);
  });

  test('最多返回 3 条词根', () {
    const many = [
      WordRoot(root: 'aa', meaning: '', variants: ['aaaa']),
      WordRoot(root: 'bb', meaning: '', variants: ['aaaa']),
      WordRoot(root: 'cc', meaning: '', variants: ['aaaa']),
      WordRoot(root: 'dd', meaning: '', variants: ['aaaa']),
    ];
    expect(matchRoots(many, 'aaaa-word'), hasLength(3));
  });
}
