#!/bin/bash
# 检查 Core Image 是否把不同的着色器认成同一个程序（会导致画面变黑或错色）。用法：collide.sh 照片 [输出目录 全景三张 同机位多张…]
set -euo pipefail; cd "$(dirname "$0")/.."; CI_PRINT_TREE=4 .build/release/qxcli every "$@" 2>&1 | python3 -c '
import re,sys
d={}
for l in sys.stdin:
    m=re.search(r"program=([0-9A-F]{8}) type=\S+ (.*?) (?:format=|digest=)",l)
    if m: d.setdefault(m[1],set()).add(m[2])
bad={k:v for k,v in d.items() if len(v)>1}
print("程序",len(d),"个，撞号",len(bad)); [print(k,sorted(v)) for k,v in bad.items()]; sys.exit(bool(bad))'
