#!/usr/bin/env python
# -*- coding: utf-8 -*-
"""make_package.py —— 把分发内容打成可直接拷走的 zip

产物：dist/<本目录名>-<日期>.zip
zip 内顶层是一个 <本目录名>/ 目录，解压不会散落文件。

排除：开发过程中的中间目录（_work / _test / dist）、测试日志、备份文件。
"""
import json
import os
import sys
import zipfile
from datetime import datetime

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
# 顶层目录名 = 本包所在目录名：换个包目录就自动换名，不用改代码
TOP = os.path.basename(ROOT.rstrip("\\/"))

# 只在根目录排除的目录（_test/pkgcheck、dist 产物等）
ROOT_SKIP_DIRS = {"_work", "_test", "dist"}
# 任意层级都排除的目录
ANY_SKIP_DIRS = {".git", "__pycache__", "node_modules_cache"}
SKIP_FILES = {"build_test_log.txt"}
SKIP_SUFFIX = (".bak",)


def collect():
    out = []
    for dirpath, dirnames, filenames in os.walk(ROOT):
        at_root = os.path.normcase(os.path.abspath(dirpath)) == os.path.normcase(ROOT)
        dirnames[:] = sorted(
            d for d in dirnames
            if d not in ANY_SKIP_DIRS and not (at_root and d in ROOT_SKIP_DIRS)
        )
        for fn in sorted(filenames):
            abs_path = os.path.join(dirpath, fn)
            rel = os.path.relpath(abs_path, ROOT).replace("\\", "/")
            # 只按"文件名"排除根目录的日志；子目录里同名文件照常打包
            if at_root and fn in SKIP_FILES:
                continue
            if ".bak." in fn or fn.endswith(SKIP_SUFFIX):
                continue
            out.append((abs_path, rel))
    return out


def main():
    files = collect()
    if not files:
        print("没有可打包的文件", file=sys.stderr)
        return 1

    stamp = datetime.now().strftime("%Y%m%d")
    dist = os.path.join(ROOT, "dist")
    os.makedirs(dist, exist_ok=True)
    zip_path = os.path.join(dist, f"{TOP}-{stamp}.zip")

    total = 0
    with zipfile.ZipFile(zip_path, "w", zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
        for abs_path, rel in files:
            zf.write(abs_path, f"{TOP}/{rel}")
            total += os.path.getsize(abs_path)

    size = os.path.getsize(zip_path)
    info = {
        "zip": zip_path.replace("\\", "/"),
        "files": len(files),
        "rawBytes": total,
        "zipBytes": size,
    }
    print(json.dumps(info, ensure_ascii=False))
    print(f"已打包 {len(files)} 个文件，原始 {total / 1048576:.1f} MB → 压缩后 {size / 1048576:.1f} MB")
    return 0


if __name__ == "__main__":
    sys.exit(main())
