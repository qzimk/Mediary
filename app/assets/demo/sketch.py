"""把文件夹里的素材按天归堆，输出一份可读的时间轴文本。

用法: python sketch.py ~/Pictures
"""

from __future__ import annotations

import argparse
import datetime as dt
import pathlib
from collections import defaultdict

PHOTO = {".jpg", ".jpeg", ".png", ".webp", ".gif"}
VIDEO = {".mp4", ".mov", ".webm"}
DOC = {".pdf", ".md", ".txt", ".csv"}


def classify(path: pathlib.Path) -> str:
    suffix = path.suffix.lower()
    if suffix in PHOTO:
        return "photo"
    if suffix in VIDEO:
        return "video"
    if suffix in DOC:
        return "doc"
    return "other"


def human(n: int) -> str:
    for unit in ("B", "KB", "MB", "GB"):
        if n < 1024:
            return f"{n:.1f}{unit}"
        n /= 1024
    return f"{n:.1f}TB"


def walk(root: pathlib.Path) -> dict[str, list[pathlib.Path]]:
    buckets: dict[str, list[pathlib.Path]] = defaultdict(list)
    for path in root.rglob("*"):
        if not path.is_file() or path.name.startswith("."):
            continue
        mtime = dt.date.fromtimestamp(path.stat().st_mtime)
        buckets[mtime.isoformat()].append(path)
    return buckets


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("root", type=pathlib.Path)
    args = parser.parse_args()

    buckets = walk(args.root)
    for day in sorted(buckets, reverse=True):
        items = buckets[day]
        total = sum(p.stat().st_size for p in items)
        print(f"\n{day}  ·  {len(items)} 个文件  ·  {human(total)}")
        for path in sorted(items)[:8]:
            print(f"  [{classify(path):>5}] {path.name}")


if __name__ == "__main__":
    main()
