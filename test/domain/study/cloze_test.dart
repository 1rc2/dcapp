import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/domain/study/cloze.dart';

void main() {
  test('挖空：整词替换成占位符，保留其余语境', () {
    final blanked = buildClozeSentence('I had to abandon the plan.', 'abandon');
    expect(blanked, isNotNull);
    expect(blanked, 'I had to $clozeBlank the plan.');
  });

  test('大小写不敏感，允许常见词形变化', () {
    expect(
      buildClozeSentence('She abandons old habits.', 'abandon'),
      'She $clozeBlank old habits.',
    );
    expect(
      buildClozeSentence('They abandoned the car.', 'abandon'),
      'They $clozeBlank the car.',
    );
  });

  test('句中找不到目标词返回 null（不出没有空的题）', () {
    expect(buildClozeSentence('Nothing to see here.', 'abandon'), isNull);
  });

  test('只命中词的一部分不算命中（cat 不能挖出 concatenate）', () {
    expect(buildClozeSentence('We concatenate strings.', 'cat'), isNull);
  });

  test('空句子 / 空词返回 null；整句只有目标词也返回 null', () {
    expect(buildClozeSentence('', 'abandon'), isNull);
    expect(buildClozeSentence('abandon', 'abandon'), isNull);
    expect(buildClozeSentence('Abandon!!!', 'abandon'), isNull);
  });
}
