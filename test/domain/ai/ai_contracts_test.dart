import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/domain/ai/ai_contracts.dart';

void main() {
  const quiz = AiQuizContract();
  const mastery = AiMasteryContract();

  test('中文题型别名可识别，非法题只丢单题', () {
    final result = quiz.parse([
      {
        'type': '选择题',
        'question': 'abandon 的意思是？',
        'options': ['放弃', '吸收', '提高'],
        'answer': '放弃',
      },
      {
        'type': '选择题',
        'question': '缺选项',
        'options': ['只有一个'],
        'answer': 'x',
      },
      {'type': '外星题型', 'question': 'q', 'answer': 'a'},
    ]);
    expect(result.items.length, 1);
    expect(result.items.first.type, QuizType.choice);
    expect(result.rejections.length, 2);
  });

  test('单词不在词表内被拒绝', () {
    final result = quiz.parse(
      [
        {
          'type': 'fill',
          'question': '___',
          'answer': 'abandon',
          'word': 'abandon',
        },
        {
          'type': 'fill',
          'question': '___',
          'answer': 'unknown',
          'word': 'unknown',
        },
      ],
      allowedWords: {'abandon'},
    );
    expect(result.items.length, 1);
    expect(result.rejections.single.reason, contains('不在本次词表'));
  });

  test('掌握分越界被拒绝，level 可自动补齐', () {
    final result = mastery.parse(
      [
        {'word': 'abandon', 'score': 85},
        {'word': 'absorb', 'score': 120},
        {'word': 'unknown', 'score': 50},
      ],
      allowedWords: {'abandon', 'absorb'},
    );
    expect(result.items.length, 1);
    expect(result.items.single.level, 'productive');
    expect(result.rejections.length, 2);
  });

  test('中文掌握等级映射', () {
    final result = mastery.parse(
      [
        {'word': 'abandon', 'score': 10, 'level': '眼熟'},
      ],
      allowedWords: {'abandon'},
    );
    expect(result.items.single.level, 'familiar');
  });
}
