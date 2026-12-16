/// 统一的时间入口。
///
/// 领域层禁止直接调用 `DateTime.now()`：一是不便于测试，二是复习调度强依赖
/// 「学习日边界（默认 04:00）」和时区，必须把时间作为显式入参传进算法。
abstract interface class Clock {
  DateTime now();
}

final class SystemClock implements Clock {
  const SystemClock();

  @override
  DateTime now() => DateTime.now();
}

/// 测试用时钟，可手动推进。
final class FixedClock implements Clock {
  FixedClock(this._now);

  DateTime _now;

  @override
  DateTime now() => _now;

  void advance(Duration duration) => _now = _now.add(duration);

  void set(DateTime value) => _now = value;
}
