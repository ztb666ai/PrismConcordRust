#!/bin/sh
# r44+ 核心 / APK 升级后的一键真机验收（只读，不改任何配置）。
#
# 用法：
#   sh -s < scripts/device-acceptance.sh          # 基础验收
#   PROBE_MASQUE=3 sh -s < scripts/device-acceptance.sh   # 附带 MASQUE 抽样延迟
#
# 兼容 OpenWrt / BusyBox ash：不依赖 python3 / timeout / base64 / jq。

CTL="${PRISM_CTL:-/usr/libexec/prism/prism-ctl}"
API="${PRISM_API:-http://127.0.0.1:9090}"
SEC_STATS="/sys/kernel/debug/zx279133-ipsec/stats"

hr() { printf '\n===== %s =====\n' "$*"; }

hr "1. 版本"
printf '  /usr/libexec/prism/version : %s\n' "$(cat /usr/libexec/prism/version 2>/dev/null || echo '(absent)')"
printf '  API /version               : %s\n' "$(wget -qO- -T 5 "$API/version" 2>/dev/null || echo '(unreachable)')"
if [ -x "$CTL" ]; then
	"$CTL" status 2>/dev/null | tr ',' '\n' | tr -d '"{}' |
		sed 's/^ *//' | grep -E '^(core_type|core_version|core_bin|running|pid)' || true
fi

hr "2. 核心进程与环境变量"
PIDS="$(pidof concord 2>/dev/null || true)"
if [ -z "$PIDS" ]; then
	echo "  [FAIL] 未找到 concord 进程"
else
	for p in $PIDS; do
		printf '  pid=%s exe=%s\n' "$p" "$(readlink -f "/proc/$p/exe" 2>/dev/null)"
		tr '\0' '\n' < "/proc/$p/environ" 2>/dev/null |
			grep -E '^(CONCORD_KTLS|PRISM_NO_HW|PRISM_SEC_HP_HW)=' | sed 's/^/    /' || true
		printf '    SEC fd: '
		ls -l "/proc/$p/fd" 2>/dev/null | grep -c 'zx279133-sec' || true
	done
fi

hr "3. SEC 硬件统计"
if [ -r "$SEC_STATS" ]; then
	grep -E 'pd1_dev_sec|pd1_hw_fifo|cdev_crypto' "$SEC_STATS" | sed 's/^/  /'
else
	echo "  [WARN] $SEC_STATS 不可读"
fi

hr "4. kTLS 统计"
if [ -r /proc/net/tls_stat ]; then
	grep -E 'TlsTxSw|TlsRxSw|TlsTxDevice|TlsRxDevice|TlsDecryptError|TlsRxRekeyError|TlsTxRekeyError' /proc/net/tls_stat | sed 's/^/  /'
fi

hr "5. DIRECT 动态集合"
for set in dynamic_direct_v4 dynamic_direct_v6; do
	n=$(nft list set inet prism "$set" 2>/dev/null | grep -c 'timeout ' || true)
	printf '  %-20s %s elements\n' "$set" "$n"
done

hr "6. 面板与 API"
if command -v curl >/dev/null 2>&1; then
	printf '  /ui/  HTTP %s\n' "$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$API/ui/")"
	printf '  /proxies HTTP %s\n' "$(curl -s -o /dev/null -w '%{http_code}' --max-time 8 "$API/proxies")"
fi

hr "7. 存储"
df -h /overlay /tmp 2>/dev/null | sed 's/^/  /'

probe_masque() {
	[ "${PROBE_MASQUE:-0}" -gt 0 ] 2>/dev/null || return 0
	command -v curl >/dev/null 2>&1 || return 0
	hr "8. MASQUE 抽样延迟（$PROBE_MASQUE 个节点）"
	# 用 hex 转义匹配 Masque 节点名，避免依赖 python3/jq
	names=$(
		wget -qO- -T 10 "$API/proxies" 2>/dev/null |
		tr '{' '\n' | grep '"type":"Masque"' | head -n "$PROBE_MASQUE" |
		sed -n 's/.*"name":"\([^"]*\)".*/\1/p'
	)
	[ -n "$names" ] || { echo "  (未取到 Masque 节点名)"; return 0; }
	printf '%s\n' "$names" | while IFS= read -r name; do
		[ -n "$name" ] || continue
		enc=$(printf '%s' "$name" | sed 's/ /%20/g')
		r=$(curl -sS --max-time 12 -G --data-urlencode "timeout=4000" \
			--data-urlencode "url=http://www.gstatic.com/generate_204" \
			"$API/proxies/$enc/delay" 2>/dev/null)
		printf '  %-24s %s\n' "$r" "$name"
	done
}
probe_masque

printf '\n验收完成：请确认 SEC fd >= 1、pd1_hw_fifo enq 与 TlsTxSw 随流量增长、TlsDecryptError=0、/ui/ HTTP 200。\n'
