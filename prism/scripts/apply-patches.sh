#!/bin/sh
# 把 prism/patches/series 里的补丁按顺序打到 ZWRT 的 luci-app-prism 上。
#
# 用法：
#   sh prism/scripts/apply-patches.sh /path/to/ZWRT          # 正式应用
#   sh prism/scripts/apply-patches.sh /path/to/ZWRT --check  # 在临时副本上试跑，不写原树
#
# 补丁是相对 package/fxfall/luci-app-prism 生成的，且后面的补丁依赖前面的改动
# （例如 0008 的上下文含 0005 改过的 service.js），所以必须严格按 series 顺序逐个应用。
set -eu

ZWRT=${1:-}
MODE=${2:-}
[ -n "$ZWRT" ] || { echo "用法: $0 /path/to/ZWRT [--check]" >&2; exit 1; }
[ -d "$ZWRT/package/fxfall/luci-app-prism" ] || {
    echo "ERROR: $ZWRT 下找不到 package/fxfall/luci-app-prism" >&2
    exit 1
}

HERE=$(cd "$(dirname "$0")" && pwd)
PATCHES="$HERE/../patches"
SERIES="$PATCHES/series"
[ -f "$SERIES" ] || { echo "ERROR: 找不到 $SERIES" >&2; exit 1; }

if [ "$MODE" = "--check" ]; then
    # 在临时副本上真打一遍：逐补丁依赖决定了不能对原始树逐个 --check。
    TMP=$(mktemp -d)
    trap 'rm -rf "$TMP"' EXIT
    cp -a "$ZWRT/package/fxfall/luci-app-prism" "$TMP/pkg"
    n=0
    while IFS= read -r name; do
        name=$(printf '%s' "$name" | tr -d '\r')
        case "$name" in ''|\#*) continue ;; esac
        p="$PATCHES/$name"
        [ -f "$p" ] || { echo "ERROR: series 里的 $name 不存在" >&2; exit 1; }
        (cd "$TMP/pkg" && git -c core.autocrlf=false apply --whitespace=nowarn "$p") || {
            echo "ERROR: $name 应用失败（上游改版导致上下文失配，需重新基线）" >&2
            exit 1
        }
        n=$((n + 1))
    done < "$SERIES"
    echo "check OK: $n 个补丁可顺序应用"
    exit 0
fi

while IFS= read -r name; do
    name=$(printf '%s' "$name" | tr -d '\r')
    case "$name" in ''|\#*) continue ;; esac
    echo "==> apply $name"
    # -c core.autocrlf=false：Windows 上全局 autocrlf=true 时 git apply 会把结果写成 CRLF，
    # 设备端 busybox ash 会直接语法报错，必须强制按 LF 落盘。
    git -C "$ZWRT" -c core.autocrlf=false apply --directory=package/fxfall/luci-app-prism "$PATCHES/$name" < /dev/null
done < "$SERIES"

echo "all applied: $(grep -cv '^#\|^$' "$SERIES") 个补丁"
