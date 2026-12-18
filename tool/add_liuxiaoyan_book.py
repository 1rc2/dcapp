#!/usr/bin/env python3
"""把「28考研刘晓燕」词表并入内置词库，生成 assets/dict/dict_v3.db。

用法：
    python3 tool/add_liuxiaoyan_book.py \
        --base assets/dict/dict_v2.db \
        --txt /path/单词表_U1-U18_带单元.txt \
        --out assets/dict/dict_v3.db --verify

口径：
  * 词条按 TXT 文件顺序入库，保留 `# U1`~`# U18` 单元与 `##` 小节；
  * 这本词的释义写在 official_book_entry.defs_json 上，不改 ECDICT 的 entry，
    避免影响另外六本官方书的释义；
  * 词表里 ECDICT 没有收录的词补进 entry（释义取自词表），保证搜索/补全命中；
  * 词条 5059、单元 18、U18 600。
"""
from __future__ import annotations

import argparse
import json
import re
import shutil
import sqlite3
from datetime import date

BOOK_ID = "official_liuxiaoyan28"
BOOK_TITLE = "28考研刘晓燕"
BOOK_TAG_RULE = "liuxiaoyan_28"
BOOK_SORT_ORDER = 7
BOOK_SOURCE = "用户导入 · 刘晓燕 28考研"
BOOK_LICENSE = "非官方授权"
BOOK_NOTICE = "用户导入词表，非官方授权；保留原表单元与小节，释义取自词表原文"

INVISIBLE_RE = re.compile("[\u200b-\u200d\ufeff]")
WHITESPACE_RE = re.compile(r"\s+")
DEF_SPLIT_RE = re.compile(r"[;；]")


def normalize_display(raw: str) -> str:
    text = INVISIBLE_RE.sub("", raw or "")
    out = []
    for ch in text:
        code = ord(ch)
        if code == 0x3000:
            out.append(" ")
        elif 0xFF01 <= code <= 0xFF5E:
            out.append(chr(code - 0xFEE0))
        else:
            out.append(ch)
    return WHITESPACE_RE.sub(" ", "".join(out)).strip()


def word_key(raw: str) -> str:
    return normalize_display(raw).lower()


def word_norm(raw: str) -> str:
    return word_key(raw).replace(" ", "").replace("-", "")


def parse_txt(path: str) -> list[dict]:
    records: list[dict] = []
    unit_index = -1
    unit_title = None
    section_index = 0
    section_title = None
    with open(path, encoding="utf-8") as handle:
        for lineno, line in enumerate(handle, 1):
            text = line.strip()
            if not text:
                continue
            if text.startswith("##"):
                section_index += 1
                section_title = text[2:].strip() or None
                continue
            if text.startswith("#"):
                unit_index += 1
                unit_title = text[1:].strip() or None
                section_index = 0
                section_title = None
                continue
            if "|" not in text:
                raise SystemExit(f"第 {lineno} 行缺少释义：{text!r}")
            word, definition = text.split("|", 1)
            word = word.strip()
            definition = definition.strip()
            if not word:
                raise SystemExit(f"第 {lineno} 行单词为空")
            defs = [part.strip() for part in DEF_SPLIT_RE.split(definition) if part.strip()]
            records.append(
                {
                    "line": lineno,
                    "word": word,
                    "key": word_key(word),
                    "defs": defs or [definition],
                    "unit_index": max(unit_index, 0),
                    "unit_title": unit_title,
                    "section_index": section_index,
                    "section_title": section_title,
                }
            )
    return records


def ensure_schema(conn: sqlite3.Connection) -> None:
    columns = {row[1] for row in conn.execute("PRAGMA table_info(official_book_entry)")}
    additions = [
        ("word", "TEXT"),
        ("unit_index", "INTEGER NOT NULL DEFAULT 0"),
        ("unit_title", "TEXT"),
        ("section_index", "INTEGER NOT NULL DEFAULT 0"),
        ("section_title", "TEXT"),
        ("defs_json", "TEXT"),
    ]
    for name, ddl in additions:
        if name not in columns:
            conn.execute(f"ALTER TABLE official_book_entry ADD COLUMN {name} {ddl}")


def build(base: str, txt: str, out: str) -> dict:
    shutil.copyfile(base, out)
    records = parse_txt(txt)
    conn = sqlite3.connect(out)
    try:
        ensure_schema(conn)
        # 可重复执行：先清掉旧版本
        conn.execute("DELETE FROM official_book_entry WHERE book_id = ?", (BOOK_ID,))
        conn.execute("DELETE FROM official_book WHERE id = ?", (BOOK_ID,))

        existing = {
            row[0] for row in conn.execute("SELECT word_key FROM entry")
        }
        added_entries = 0
        for record in records:
            if record["key"] in existing:
                continue
            conn.execute(
                "INSERT INTO entry(word_key, word, word_norm, phonetic, defs_json, freq_rank, license) "
                "VALUES(?,?,?,?,?,?,?)",
                (
                    record["key"],
                    record["word"],
                    word_norm(record["word"]),
                    None,
                    json.dumps(record["defs"], ensure_ascii=False),
                    None,
                    "用户导入（非官方授权）",
                ),
            )
            existing.add(record["key"])
            added_entries += 1

        conn.execute(
            "INSERT INTO official_book(id, title, tag_rule, sort_order, word_count, "
            "dict_version, license, source, notice) VALUES(?,?,?,?,?,?,?,?,?)",
            (
                BOOK_ID,
                BOOK_TITLE,
                BOOK_TAG_RULE,
                BOOK_SORT_ORDER,
                len(records),
                "3",
                BOOK_LICENSE,
                BOOK_SOURCE,
                BOOK_NOTICE,
            ),
        )
        for seq, record in enumerate(records):
            conn.execute(
                "INSERT INTO official_book_entry(book_id, word_key, seq, word, unit_index, "
                "unit_title, section_index, section_title, defs_json) "
                "VALUES(?,?,?,?,?,?,?,?,?)",
                (
                    BOOK_ID,
                    record["key"],
                    seq,
                    record["word"],
                    record["unit_index"],
                    record["unit_title"],
                    record["section_index"],
                    record["section_title"],
                    json.dumps(record["defs"], ensure_ascii=False),
                ),
            )

        total_entries = conn.execute("SELECT COUNT(*) FROM entry").fetchone()[0]
        meta = {
            "dict_version": "3",
            "word_count": str(total_entries),
            "built_at": date.today().isoformat(),
            "source": "ECDICT + 用户导入词表",
            "notice": BOOK_NOTICE,
        }
        for key, value in meta.items():
            conn.execute(
                "INSERT INTO meta(key, value) VALUES(?,?) "
                "ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                (key, value),
            )
        conn.commit()
    finally:
        conn.close()
    return {
        "words": len(records),
        "added_entries": added_entries,
        "units": len({r["unit_index"] for r in records}),
        "sections": len({(r["unit_index"], r["section_index"]) for r in records if r["section_index"] or r["section_title"]}),
        "u18": sum(1 for r in records if r["unit_title"] == "U18"),
    }


def verify(path: str) -> None:
    conn = sqlite3.connect(path)
    try:
        row = conn.execute(
            "SELECT word_count, source, license FROM official_book WHERE id = ?",
            (BOOK_ID,),
        ).fetchone()
        assert row is not None, "新词书不存在"
        count = conn.execute(
            "SELECT COUNT(*) FROM official_book_entry WHERE book_id = ?", (BOOK_ID,)
        ).fetchone()[0]
        assert count == 5059, f"词条数不对：{count}"
        assert row[0] == 5059, f"word_count 不对：{row[0]}"
        units = conn.execute(
            "SELECT COUNT(DISTINCT unit_index) FROM official_book_entry WHERE book_id = ?",
            (BOOK_ID,),
        ).fetchone()[0]
        assert units == 18, f"单元数不对：{units}"
        u18 = conn.execute(
            "SELECT COUNT(*) FROM official_book_entry WHERE book_id = ? AND unit_title = 'U18'",
            (BOOK_ID,),
        ).fetchone()[0]
        assert u18 == 600, f"U18 词数不对：{u18}"
        seqs = [r[0] for r in conn.execute(
            "SELECT seq FROM official_book_entry WHERE book_id = ? ORDER BY seq", (BOOK_ID,)
        )]
        assert seqs == list(range(5059)), "seq 不连续"
        duplicated = conn.execute(
            "SELECT COUNT(*) FROM (SELECT word_key FROM official_book_entry "
            "WHERE book_id = ? GROUP BY word_key HAVING COUNT(*) > 1)",
            (BOOK_ID,),
        ).fetchone()[0]
        assert duplicated == 0, "存在重复词条"
        print(
            f"verify ok：{count} 词 / {units} 单元 / U18 {u18} 词 / "
            f"source={row[1]} license={row[2]}"
        )
    finally:
        conn.close()


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--base", default="assets/dict/dict_v2.db")
    parser.add_argument("--txt", required=True)
    parser.add_argument("--out", default="assets/dict/dict_v3.db")
    parser.add_argument("--verify", action="store_true")
    args = parser.parse_args()

    stats = build(args.base, args.txt, args.out)
    print(f"built {args.out}: {stats}")
    if args.verify:
        verify(args.out)


if __name__ == "__main__":
    main()
