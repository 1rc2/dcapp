/// 版本号的唯一来源。
///
/// 06 文档 B1：`versionName` 给人看，`versionCode` 给机器比，比较只用 versionCode。
/// 版本号不写死在多处，页面统一读这里的常量；发布时同步改 `pubspec.yaml`。
library;

const String appVersionName = '0.10.0';
const int appVersionCode = 1000;

/// 渠道：官网 / 应用商店。更新清单按渠道隔离，避免官网包推给商店包。
const String appChannel = 'official';

String get appVersionLabel => '$appVersionName（build $appVersionCode）';

/// 版本检查清单地址（放在官网静态目录）。
const String updateManifestUrl = 'https://1rc2.github.io/latest.json';

/// 下载失败或安装器拉不起来时，降级到浏览器打开的下载页。
const String downloadPageUrl = 'https://1rc2.github.io/#app';
