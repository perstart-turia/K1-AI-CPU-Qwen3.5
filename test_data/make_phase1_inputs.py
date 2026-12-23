#!/usr/bin/env python3
"""确定性地重建 tests/phase1_M.txt 与 tests/phase1_L.txt：tier 文本 + "\\n\\n" + 问题文本；字节数或 sha256 不符即报错退出，不落盘。"""
import argparse, hashlib, sys
from pathlib import Path
CASES = {"phase1_M.txt": ("longctx_tier_4k.txt", 19328, "cf13e6b79ae09b3d7e30b111fa55cb2ea0a758e983eadefdc6563c342a69e23c"),
         "phase1_L.txt": ("longctx_tier_10k.txt", 48128, "c683fee11c6934947c8c1ffd648dfe192cd0e1057e6eb541ce0e718606a4c96e")}

def main():
    ap = argparse.ArgumentParser(description="重建 phase1_M / phase1_L 输入")
    ap.add_argument("--tests-dir", type=Path, default=Path(__file__).resolve().parent / "tests", help="含 longctx_tier_*.txt 的目录")
    a = ap.parse_args()
    q = (a.tests_dir / "longctx_question.txt").read_bytes()
    for out, (tier, n, sha) in CASES.items():
        data = (a.tests_dir / tier).read_bytes() + b"\n\n" + q
        got = hashlib.sha256(data).hexdigest()
        if len(data) != n or got != sha:
            sys.exit(f"FAIL {out}: {len(data)} B / {got}")
        (a.tests_dir / out).write_bytes(data)
        print(f"OK {out}: {len(data)} B {got}")
if __name__ == "__main__": main()
