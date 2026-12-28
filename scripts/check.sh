#!/bin/bash
# 回归检查：同一参数在“着色器冷启动 + 异步编译”下必须与正常渲染逐字节一致。用法：check.sh 人像照片
set -euo pipefail; cd "$(dirname "$0")/.."; B=.build/release/qxcli; W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
r(){ env QX_SALT="$2" $B grid "$IN" "$W/$1.png" 0,0,1,1 "妆:lipstick=60,blush=30,smooth=50" "光:light=auto,hairColor=40,whiten=20" >/dev/null 2>&1; }
IN="$1"; r base 0.0; for i in 1 2 3 4; do r c$i "${RANDOM}${i}e-30" & done; wait
for i in 1 2 3 4; do cmp "$W/base.png" "$W/c$i.png" || { echo "不一致"; exit 1; }; done; echo "通过：4 次冷启动渲染与基准一致"
