/// 版本清单与更新判定（纯 Dart，可单测）。
///
/// 口径见 06 文档 §B：
///   * 比较只用 `versionCode`，`versionName` 只给人看；
///   * `schema` 不认识就当没有更新；
///   * 服务端版本低于本地不提示、不降级；
///   * 渠道不一致视为无更新，避免官网包推给商店包。
library;

enum UpdateUrgency { none, optional, forced }

class UpdateManifest {
  const UpdateManifest({
    required this.versionName,
    required this.versionCode,
    required this.minSupportedCode,
    required this.url,
    required this.size,
    required this.sha1,
    required this.notes,
    this.minOs,
    this.force = false,
    this.channel,
    this.storeUrl,
    this.publishedAt,
    this.mirrors = const [],
    this.variants = const [],
  });

  static const int supportedSchema = 1;
  static const int maxNotesLength = 500;

  final String versionName;
  final int versionCode;
  final int minSupportedCode;
  final String url;
  final int size;
  final String sha1;
  final String notes;
  final String? minOs;
  final bool force;
  final String? channel;
  final String? storeUrl;
  final DateTime? publishedAt;

  /// 通用包的备用下载源（ghproxy 等）；顶层 url 仍是通用包主链。
  final List<String> mirrors;

  /// 按 ABI 拆分的安装包；解析不合法的那一条直接跳过，不影响整份清单。
  final List<UpdateVariant> variants;

  /// 通用包（老客户端只认这一份）。
  UpdatePackage get universal => UpdatePackage(
        url: url,
        size: size,
        sha1: sha1,
        mirrors: mirrors,
      );

  /// 按设备 ABI 选包：设备首选 ABI 优先，都没有匹配再退回通用包。
  UpdatePackage packageForAbis(Iterable<String> deviceAbis) {
    for (final abi in deviceAbis) {
      for (final variant in variants) {
        if (variant.abi == abi) return variant.toPackage();
      }
    }
    return universal;
  }

  /// 严格解析：任何必填字段缺失/类型不对都返回 null（视为无更新，不崩溃）。
  static UpdateManifest? tryParse(Object? json) {
    if (json is! Map) return null;
    final schema = _int(json['schema']);
    if (schema != supportedSchema) return null;

    final versionName = json['versionName'];
    final versionCode = _int(json['versionCode']);
    final minSupportedCode = _int(json['minSupportedCode']);
    final url = json['url'];
    final size = _int(json['size']);
    final sha1 = json['sha1'];
    final notes = json['notes'];

    if (versionName is! String || versionName.trim().isEmpty) return null;
    if (versionCode == null || versionCode <= 0) return null;
    if (minSupportedCode == null || minSupportedCode < 0) return null;
    if (url is! String || !_isHttpUrl(url)) return null;
    if (size == null || size <= 0) return null;
    if (sha1 is! String || !RegExp(r'^[0-9a-fA-F]{40}$').hasMatch(sha1)) {
      return null;
    }

    final notesText = notes is String ? notes : '';
    return UpdateManifest(
      versionName: versionName.trim(),
      versionCode: versionCode,
      minSupportedCode: minSupportedCode,
      url: url,
      size: size,
      sha1: sha1.toLowerCase(),
      notes: notesText.length > maxNotesLength
          ? notesText.substring(0, maxNotesLength)
          : notesText,
      minOs: json['minOs'] is String ? json['minOs'] as String : null,
      force: json['force'] == true,
      channel: json['channel'] is String ? json['channel'] as String : null,
      storeUrl: json['storeUrl'] is String ? json['storeUrl'] as String : null,
      publishedAt: json['publishedAt'] is String
          ? DateTime.tryParse(json['publishedAt'] as String)
          : null,
      mirrors: _parseUrls(json['mirrors']),
      variants: _parseVariants(json['variants']),
    );
  }

  String get sizeLabel {
    if (size <= 0) return '';
    final mb = size / (1024 * 1024);
    return '${mb.toStringAsFixed(1)} MB';
  }

  /// 更新说明只显示前 6 行。
  String get notesPreview {
    final lines = notes
        .split('\n')
        .where((line) => line.trim().isNotEmpty)
        .take(6);
    return lines.join('\n');
  }

  static List<String> _parseUrls(Object? raw) {
    if (raw is! List) return const [];
    return raw.whereType<String>().where(_isHttpUrl).toList(growable: false);
  }

  static List<UpdateVariant> _parseVariants(Object? raw) {
    if (raw is! List) return const [];
    final result = <UpdateVariant>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final abi = item['abi'];
      final url = item['url'];
      final size = _int(item['size']);
      final sha1 = item['sha1'];
      if (abi is! String || abi.trim().isEmpty) continue;
      if (url is! String || !_isHttpUrl(url)) continue;
      if (size == null || size <= 0) continue;
      if (sha1 is! String || !RegExp(r'^[0-9a-fA-F]{40}$').hasMatch(sha1)) continue;
      result.add(
        UpdateVariant(
          abi: abi.trim(),
          url: url,
          size: size,
          sha1: sha1.toLowerCase(),
          mirrors: _parseUrls(item['mirrors']),
        ),
      );
    }
    return List.unmodifiable(result);
  }

  static int? _int(Object? value) {
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }

  static bool _isHttpUrl(String value) {
    final uri = Uri.tryParse(value);
    return uri != null &&
        (uri.scheme == 'https' || uri.scheme == 'http') &&
        uri.host.isNotEmpty;
  }
}

/// 一份可下载的安装包（通用包或某个 ABI 变体）。
class UpdatePackage {
  const UpdatePackage({
    required this.url,
    required this.size,
    required this.sha1,
    this.abi,
    this.mirrors = const [],
  });

  final String? abi;
  final String url;
  final int size;
  final String sha1;
  final List<String> mirrors;

  bool get isUniversal => abi == null;

  /// 候选下载源：直链优先，然后镜像；顺序即换源顺序。
  List<String> get sources => [url, ...mirrors];

  String get label => abi == null ? '通用包' : abi!;

  String get sizeLabel => '${(size / (1024 * 1024)).toStringAsFixed(1)} MB';
}

class UpdateVariant {
  const UpdateVariant({
    required this.abi,
    required this.url,
    required this.size,
    required this.sha1,
    this.mirrors = const [],
  });

  final String abi;
  final String url;
  final int size;
  final String sha1;
  final List<String> mirrors;

  UpdatePackage toPackage() => UpdatePackage(
        abi: abi,
        url: url,
        size: size,
        sha1: sha1,
        mirrors: mirrors,
      );
}

class UpdateCheck {
  const UpdateCheck({
    required this.manifest,
    required this.urgency,
    required this.currentCode,
  });

  const UpdateCheck.none({required this.currentCode})
    : manifest = null,
      urgency = UpdateUrgency.none;

  final UpdateManifest? manifest;
  final UpdateUrgency urgency;
  final int currentCode;

  bool get hasUpdate => manifest != null && urgency != UpdateUrgency.none;
  bool get isForced => urgency == UpdateUrgency.forced;
}

/// 判定当前清单相对本地版本是什么状态。
UpdateCheck evaluateUpdate(
  UpdateManifest? manifest, {
  required int currentCode,
  required String currentChannel,
}) {
  if (manifest == null) return UpdateCheck.none(currentCode: currentCode);
  if (manifest.channel != null && manifest.channel != currentChannel) {
    return UpdateCheck.none(currentCode: currentCode);
  }
  if (manifest.versionCode <= currentCode) {
    return UpdateCheck.none(currentCode: currentCode);
  }
  final forced = manifest.force || currentCode < manifest.minSupportedCode;
  return UpdateCheck(
    manifest: manifest,
    urgency: forced ? UpdateUrgency.forced : UpdateUrgency.optional,
    currentCode: currentCode,
  );
}

/// 自动提示频率：同一 versionCode 24 小时内只弹一次；强制更新不受限制。
bool shouldPromptUpdate({
  required UpdateCheck check,
  required int? lastPromptCode,
  required DateTime? lastPromptAt,
  required DateTime now,
}) {
  if (!check.hasUpdate) return false;
  if (check.isForced) return true;
  if (lastPromptCode != check.manifest!.versionCode) return true;
  if (lastPromptAt == null) return true;
  // 系统时间被往回调时按「未提示过」处理，避免永远不提示。
  final elapsed = now.difference(lastPromptAt);
  if (elapsed.isNegative) return true;
  return elapsed >= const Duration(hours: 24);
}
