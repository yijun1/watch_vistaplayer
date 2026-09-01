#!/usr/bin/env python3
"""把 data/<locale>.json 导出为 App Store Connect 填写用的 txt 文件，并校验字符数限制。

输出：store/<locale>/{name,subtitle,promotional_text,description,keywords,copyright}.txt
限制：Name ≤ 30 · Subtitle ≤ 30 · Promotional Text ≤ 170 · Description ≤ 4000 · Keywords ≤ 100
"""
import json
import os
import sys

from locales import LOCALE_FOLDERS

BASE = os.path.dirname(os.path.abspath(__file__))
DATA_DIR = os.path.join(BASE, "data")
STORE_DIR = os.path.join(BASE, "store")

FIELDS = {
    "name": 30,
    "subtitle": 30,
    "promotional_text": 170,
    "description": 4000,
    "keywords": 100,
    "copyright": None,
}


def main():
    locales = sorted(f[:-5] for f in os.listdir(DATA_DIR) if f.endswith(".json"))
    problems = []
    for locale in locales:
        with open(os.path.join(DATA_DIR, locale + ".json"), encoding="utf-8") as fp:
            data = json.load(fp)
        od = os.path.join(STORE_DIR, LOCALE_FOLDERS[locale])
        os.makedirs(od, exist_ok=True)
        for field, limit in FIELDS.items():
            value = data[field].strip()
            with open(os.path.join(od, field + ".txt"), "w", encoding="utf-8") as fp:
                fp.write(value + "\n")
            if limit and len(value) > limit:
                problems.append(f"{locale}: {field} = {len(value)} chars (limit {limit})")
        shots = data.get("screenshots", [])
        if len(shots) != 6:
            problems.append(f"{locale}: screenshots has {len(shots)} entries (need 6)")
        else:
            for i, s in enumerate(shots, 1):
                if not s.get("kicker") or not s.get("title"):
                    problems.append(f"{locale}: screenshot {i} missing kicker/title")
    print(f"exported {len(locales)} locales to {STORE_DIR}")
    if problems:
        print("\n!! LIMIT / SCHEMA PROBLEMS:")
        for p in problems:
            print("  -", p)
        sys.exit(1)
    print("all fields within App Store Connect limits ✓")


if __name__ == "__main__":
    main()
