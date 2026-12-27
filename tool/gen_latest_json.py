#!/usr/bin/env python3
"""生成应用内更新清单 latest.json（官网静态目录）。

结构固定为 schema 1：
  顶层通用包（兼容旧客户端）+ variants 三条 ABI 直链，
  每个包各带 ghproxy.net / gh-proxy.com 两个镜像。

用法示例：
  python3 tool/gen_latest_json.py \\
    --version 0.14.3 --code 1403 \\
    --universal wordbook-0.14.3.apk \\
    --arm64 wordbook-0.14.3-arm64-v8a.apk \\
    --v7a wordbook-0.14.3-armeabi-v7a.apk \\
    --x86_64 wordbook-0.14.3-x86_64.apk \\
    --notes-file /tmp/release-notes.md \\
    --out ../1rc2.github.io/latest.json
"""

from __future__ import annotations

import argparse
import hashlib
import json
import sys
from datetime import datetime, timedelta, timezone
from pathlib import Path

# 镜像前缀（顺序与历史清单保持一致）
MIRROR_PREFIXES = ("https://ghproxy.net/", "https://gh-proxy.com/")
DEFAULT_REPO = "1rc2/dcapp"
RELEASE_BASE = "https://github.com/{repo}/releases/download/v{version}/{name}"
DEFAULT_MIN_OS = "Android 7.0+（minSdk 24）"
CST = timezone(timedelta(hours=8))


def sha1_of(path: Path) -> str:
    digest = hashlib.sha1()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def asset_block(path: Path, version: str, repo: str) -> dict:
    """直链 + 大小 + sha1 + 两镜像。文件名即 Release 资产名。"""
    if not path.is_file():
        sys.exit(f"安装包不存在：{path}")
    url = RELEASE_BASE.format(repo=repo, version=version, name=path.name)
    return {
        "url": url,
        "size": path.stat().st_size,
        "sha1": sha1_of(path),
        "mirrors": [prefix + url for prefix in MIRROR_PREFIXES],
    }


def main() -> None:
    parser = argparse.ArgumentParser(description="生成 latest.json")
    parser.add_argument("--version", required=True, help="版本名，如 0.14.3")
    parser.add_argument("--code", required=True, type=int, help="versionCode，如 1403")
    parser.add_argument("--universal", required=True, type=Path, help="通用包路径")
    parser.add_argument("--arm64", required=True, type=Path, help="arm64-v8a 包路径")
    parser.add_argument("--v7a", required=True, type=Path, help="armeabi-v7a 包路径")
    parser.add_argument("--x86_64", required=True, type=Path, help="x86_64 包路径")
    parser.add_argument("--notes-file", required=True, type=Path, help="更新说明（Markdown）")
    parser.add_argument("--out", required=True, type=Path, help="输出 latest.json 路径")
    parser.add_argument("--repo", default=DEFAULT_REPO, help="GitHub 仓库 owner/name")
    parser.add_argument("--min-supported-code", type=int, default=300)
    parser.add_argument("--min-os", default=DEFAULT_MIN_OS)
    parser.add_argument("--channel", default="official")
    parser.add_argument("--published-at", default=None, help="默认取当前 +08:00 时间")
    args = parser.parse_args()

    notes = args.notes_file.read_text(encoding="utf-8").rstrip() + "\n"
    published_at = args.published_at or datetime.now(CST).replace(microsecond=0).isoformat()

    universal = asset_block(args.universal, args.version, args.repo)
    variants = []
    for abi, path in (
        ("arm64-v8a", args.arm64),
        ("armeabi-v7a", args.v7a),
        ("x86_64", args.x86_64),
    ):
        block = asset_block(path, args.version, args.repo)
        variants.append({"abi": abi, **block})

    # 键顺序与历史清单完全一致，客户端按 schema 严格解析。
    manifest = {
        "schema": 1,
        "versionName": args.version,
        "versionCode": args.code,
        "minSupportedCode": args.min_supported_code,
        **universal,
        "variants": variants,
        "notes": notes,
        "minOs": args.min_os,
        "force": False,
        "channel": args.channel,
        "publishedAt": published_at,
    }

    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(
        json.dumps(manifest, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )

    print(f"已写入 {args.out}")
    print(f"version={args.version} code={args.code} 通用包 {universal['size']}B sha1={universal['sha1']}")
    for variant in variants:
        print(f"  {variant['abi']}: {variant['size']}B sha1={variant['sha1']}")


if __name__ == "__main__":
    main()
