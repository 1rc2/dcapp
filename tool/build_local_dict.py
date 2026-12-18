#!/usr/bin/env python3
"""从 ECDICT 构建内置词库与六本官方词书（assets/dict/dict_v2.db）。

用法：
    python3 tool/build_local_dict.py --input /tmp/ecdict.csv \
        --out assets/dict/dict_v2.db --verify

口径（与 05 文档 §3 一致）：
  * 只收英文词条：单词以 ASCII 字母开头，仅含字母、空格、连字符、撇号、点；
  * 释义为空的词条不进入词库，也不进入任何官方词书；
  * 词库 = 词频前 20000 ∪ 五类考试标签词条（去重后约 2.2 万）；
  * 六本官方词书：四级 / 六级 / 考研 / 托福 / 雅思按标签命中，高频核心取词频前 5000；
  * 每本书内按 word_key 去重，按词频升序（并列按字母序），词频缺失排最后；
  * 词条与释义只存一份 entry，官方词书通过 official_book_entry 引用。
"""
from __future__ import annotations

import argparse
import csv
import json
import os
import re
import sqlite3
import sys
from datetime import date

csv.field_size_limit(10**9)

WORD_RE = re.compile(r"^[A-Za-z][A-Za-z' \-.]{0,63}$")
INVISIBLE_RE = re.compile("[\u200b-\u200d\ufeff]")
WHITESPACE_RE = re.compile(r"\s+")
FULLWIDTH_RE = re.compile("[\uff01-\uff5e]")
MISSING_RANK = 10**9

TAG_BOOKS = [
    ("official_cet4", "四级核心", "cet4", 1),
    ("official_cet6", "六级核心", "cet6", 2),
    ("official_ky", "考研核心", "ky", 3),
    ("official_toefl", "托福核心", "toefl", 4),
    ("official_ielts", "雅思核心", "ielts", 5),
]
HIGH_FREQ_BOOK = ("official_highfreq", "高频核心", "freq_rank <= 5000", 6)
HIGH_FREQ_LIMIT = 5000
TOP_WORD_LIMIT = 20000

CREATE_SQL = """
CREATE TABLE meta (
  key   TEXT PRIMARY KEY,
  value TEXT NOT NULL
);

CREATE TABLE entry (
  word_key  TEXT PRIMARY KEY,   -- 检索键：小写、全角转半角、合并空白
  word      TEXT NOT NULL,      -- 展示用原形
  word_norm TEXT NOT NULL,      -- 去空格/连字符的小写键，用于忽略空格的匹配
  phonetic  TEXT,
  defs_json TEXT NOT NULL,      -- ["adj.严重的","v.使适应"]
  freq_rank INTEGER,            -- 词频排名，越小越高频；NULL 表示未收录排名
  license   TEXT
);
CREATE INDEX ix_entry_norm ON entry(word_norm);
CREATE INDEX ix_entry_freq ON entry(freq_rank);

CREATE TABLE official_book (
  id          TEXT PRIMARY KEY,
  title       TEXT NOT NULL,
  tag_rule    TEXT NOT NULL,
  sort_order  INTEGER NOT NULL,
  word_count  INTEGER NOT NULL,
  dict_version TEXT NOT NULL,
  license     TEXT NOT NULL,
  source      TEXT NOT NULL,
  notice      TEXT
);

CREATE TABLE official_book_entry (
  book_id  TEXT NOT NULL REFERENCES official_book(id),
  word_key TEXT NOT NULL,
  seq      INTEGER NOT NULL,
  word     TEXT,                           -- 该词书的展示拼写（用户导入词表用）
  unit_index    INTEGER NOT NULL DEFAULT 0, -- 0.9：单元/小节（官方书默认单单元）
  unit_title    TEXT,
  section_index INTEGER NOT NULL DEFAULT 0,
  section_title TEXT,
  defs_json     TEXT,                      -- 该词书自己的释义（用户导入词表用）
  PRIMARY KEY (book_id, word_key)
);
CREATE INDEX ix_obe_book_seq ON official_book_entry(book_id, seq);
"""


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
    text = WHITESPACE_RE.sub(" ", "".join(out)).strip()
    return text


def word_key(raw: str) -> str:
    return normalize_display(raw).lower()


def word_norm(raw: str) -> str:
    return word_key(raw).replace(" ", "").replace("-", "")


def parse_rank(row: dict) -> int | None:
    for field in ("frq", "bnc"):
        value = (row.get(field) or "").strip()
        if value.isdigit() and int(value) > 0:
            return int(value)
    return None


def definitions(row: dict) -> list[str]:
    text = (row.get("translation") or "").replace("\r", "")
    # ECDICT 里两种写法并存：真实换行，以及字面量 "\n"（反斜杠 + n）。
    text = text.replace("\\r", "\n").replace("\\n", "\n")
    lines = []
    for line in text.split("\n"):
        cleaned = normalize_display(line)
        if not cleaned:
            continue
        # 与 v1 词库一致：丢弃 [网络] 释义行（来源不稳定、噪声多）
        if cleaned.startswith("[网络]"):
            continue
        lines.append(cleaned)
    return lines


def load_rows(path: str) -> tuple[dict[str, dict], int]:
    rows: dict[str, dict] = {}
    total = 0
    with open(path, encoding="utf-8", errors="replace", newline="") as handle:
        for row in csv.DictReader(handle):
            total += 1
            word = normalize_display(row.get("word") or "")
            defs = definitions(row)
            if not WORD_RE.fullmatch(word) or not defs:
                continue
            key = word_key(word)
            if key in rows:
                continue
            rank = parse_rank(row)
            rows[key] = {
                "word_key": key,
                "word": word,
                "word_norm": word_norm(word),
                "phonetic": normalize_display(row.get("phonetic") or "") or None,
                "defs_json": json.dumps(defs, ensure_ascii=False),
                "freq_rank": rank,
                "license": "MIT",
                "tags": set((row.get("tag") or "").split()),
            }
    return rows, total


def sort_entries(entries: list[dict]) -> list[dict]:
    return sorted(
        entries,
        key=lambda e: (e["freq_rank"] if e["freq_rank"] is not None else MISSING_RANK, e["word_key"]),
    )


def build_books(rows: dict[str, dict]) -> list[dict]:
    books = []
    for book_id, title, tag, order in TAG_BOOKS:
        matched = [entry for entry in rows.values() if tag in entry["tags"]]
        books.append(
            {
                "id": book_id,
                "title": title,
                "tag_rule": tag,
                "sort_order": order,
                "entries": sort_entries(matched),
            }
        )

    ranked = [entry for entry in rows.values() if entry["freq_rank"] is not None]
    ranked.sort(key=lambda e: (e["freq_rank"], e["word_key"]))
    high_freq = ranked[:HIGH_FREQ_LIMIT]
    books.append(
        {
            "id": HIGH_FREQ_BOOK[0],
            "title": HIGH_FREQ_BOOK[1],
            "tag_rule": HIGH_FREQ_BOOK[2],
            "sort_order": HIGH_FREQ_BOOK[3],
            "entries": high_freq,
        }
    )
    return books


def build_database(rows: dict[str, dict], books: list[dict], out_path: str) -> None:
    if os.path.exists(out_path):
        os.remove(out_path)
    os.makedirs(os.path.dirname(os.path.abspath(out_path)), exist_ok=True)

    rank_sorted = sort_entries(list(rows.values()))
    top_keys = {entry["word_key"] for entry in rank_sorted[:TOP_WORD_LIMIT]}
    tagged_keys = {entry["word_key"] for entry in rows.values() if entry["tags"] & {b[2] for b in TAG_BOOKS}}
    keep_keys = top_keys | tagged_keys
    kept = [entry for entry in rank_sorted if entry["word_key"] in keep_keys]

    conn = sqlite3.connect(out_path)
    try:
        conn.executescript(CREATE_SQL)
        conn.executemany(
            """INSERT INTO entry(word_key, word, word_norm, phonetic, defs_json, freq_rank, license)
               VALUES(?,?,?,?,?,?,?)""",
            [
                (
                    e["word_key"],
                    e["word"],
                    e["word_norm"],
                    e["phonetic"],
                    e["defs_json"],
                    e["freq_rank"],
                    e["license"],
                )
                for e in kept
            ],
        )

        today = date.today().isoformat()
        conn.executemany(
            """INSERT INTO official_book
               (id, title, tag_rule, sort_order, word_count, dict_version, license, source, notice)
               VALUES(?,?,?,?,?,?,?,?,?)""",
            [
                (
                    b["id"],
                    b["title"],
                    b["tag_rule"],
                    b["sort_order"],
                    len(b["entries"]),
                    "2",
                    "MIT",
                    "ECDICT (https://github.com/skywind3000/ECDICT)",
                    "MIT；字段裁剪，释义仅保留中文义项，不含例句/音频",
                )
                for b in books
            ],
        )

        for book in books:
            conn.executemany(
                "INSERT INTO official_book_entry(book_id, word_key, seq) VALUES(?,?,?)",
                [(book["id"], entry["word_key"], index) for index, entry in enumerate(book["entries"])],
            )

        meta = {
            "schema_version": "2",
            "dict_version": "2",
            "word_count": str(len(kept)),
            "license": "MIT",
            "built_at": today,
            "source": "ECDICT (https://github.com/skywind3000/ECDICT)",
            "notice": "MIT；已裁剪字段，释义仅保留中文义项，不含例句/音频；官方词书按标签与词频切分",
        }
        conn.executemany("INSERT INTO meta(key, value) VALUES(?,?)", list(meta.items()))
        conn.commit()
    finally:
        conn.close()


def verify(out_path: str, rows: dict[str, dict], books: list[dict]) -> None:
    conn = sqlite3.connect(out_path)
    try:
        entry_count = conn.execute("SELECT COUNT(*) FROM entry").fetchone()[0]
        if entry_count <= 20000:
            raise SystemExit(f"词库词条过少：{entry_count}")
        if conn.execute("SELECT COUNT(*) FROM entry WHERE defs_json IS NULL OR defs_json = ''").fetchone()[0]:
            raise SystemExit("存在空释义词条")
        for book in books:
            db_count = conn.execute(
                "SELECT word_count FROM official_book WHERE id = ?", (book["id"],)
            ).fetchone()[0]
            actual = conn.execute(
                "SELECT COUNT(*) FROM official_book_entry WHERE book_id = ?", (book["id"],)
            ).fetchone()[0]
            duplicates = conn.execute(
                """SELECT COUNT(*) FROM (
                     SELECT word_key FROM official_book_entry WHERE book_id = ? GROUP BY word_key HAVING COUNT(*) > 1
                   )""",
                (book["id"],),
            ).fetchone()[0]
            if db_count != len(book["entries"]) or actual != db_count or duplicates:
                raise SystemExit(f"{book['title']} 校验失败：声明 {db_count}，实际 {actual}，重复 {duplicates}")
            missing_defs = conn.execute(
                """SELECT COUNT(*) FROM official_book_entry obe
                   JOIN entry e ON e.word_key = obe.word_key
                   WHERE obe.book_id = ? AND (e.defs_json IS NULL OR e.defs_json = '')""",
                (book["id"],),
            ).fetchone()[0]
            if missing_defs:
                raise SystemExit(f"{book['title']} 有 {missing_defs} 条空释义")
        print(f"校验通过：词库 {entry_count} 条；" + "；".join(f"{b['title']} {len(b['entries'])}" for b in books))
    finally:
        conn.close()


def main() -> None:
    parser = argparse.ArgumentParser(description="构建 ECDICT 内置词库与官方词书")
    parser.add_argument("--input", required=True, help="ECDICT ecdict.csv 路径")
    parser.add_argument("--out", required=True, help="输出 sqlite 路径")
    parser.add_argument("--verify", action="store_true", help="构建后做完整性校验")
    args = parser.parse_args()

    rows, total = load_rows(args.input)
    if not rows:
        raise SystemExit("没有解析出任何词条")
    books = build_books(rows)
    for book in books:
        if len(book["entries"]) == 0:
            raise SystemExit(f"{book['title']} 没有匹配到词条")
    build_database(rows, books, args.out)
    print(f"输入 {total} 行，有效去重词条 {len(rows)} 条，输出 {args.out}")
    for book in books:
        print(f"  {book['title']}: {len(book['entries'])} 词")
    if args.verify:
        verify(args.out, rows, books)


if __name__ == "__main__":
    main()
