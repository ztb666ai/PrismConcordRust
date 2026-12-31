#!/bin/sh
# 设备侧只读体检：Prism（任意内核，默认 concord）到底吃到了哪些 ZX279133 硬件加速。
#
# 用法：sh accel-report.sh          （只读，不改任何配置/内核参数）
#
# 输出四段：
#   1) Prism 侧硬件开关（uci + SEC 模块参数）
#   2) NPU 配置面与运行计数（prism-mem status / tun-stat / nft 动态直连集）
#   3) 当前内核是否真的在用 SEC 硬件加密（/proc/<pid>/fd）与 kTLS（/proc/net/tls_stat）
#   4) 结论提示：哪些路径已硬件化、哪些还是 CPU 软件路径

CFG_CORE="$(uci -q get prism.config.core_type 2>/dev/null || echo unknown)"
[ -n "$CFG_CORE" ] || CFG_CORE=unknown

say()  { printf '%s\n' "$*"; }
head1() { printf '\n===== %s =====\n' "$*"; }

head1 "1. Prism 硬件开关 (core_type=$CFG_CORE)"
for k in dataplane_mode npu_offload sec_offload ktls_tx bypass_cn bypass_quic \
         dport_mode ppu_dport dl_direct sqm_tunnel_qos tun_device tun_mtu; do
    v="$(uci -q get "prism.config.$k" 2>/dev/null)"
    printf '  %-18s %s\n' "$k" "${v:-<未设置>}"
done
SECPARAM=/sys/module/zx279133_ipsec/parameters
if [ -d "$SECPARAM" ]; then
    for k in cached_arena spin_us coal_pkts coal_ticks; do
        [ -r "$SECPARAM/$k" ] && printf '  sec.%-14s %s\n' "$k" "$(cat "$SECPARAM/$k" 2>/dev/null)"
    done
else
    say "  [WARN] 没有 $SECPARAM（kmod-tls / zx279133_ipsec 未加载？）"
fi
say "  SEC 设备节点: $([ -c /dev/zx279133-sec ] && echo '/dev/zx279133-sec 存在' || echo '缺失')"
say "  NPU 控制节点: $([ -c /dev/nnp ] && echo -n '/dev/nnp '; [ -c /dev/zx279133-ctl ] && echo -n '/dev/zx279133-ctl '; echo)"

head1 "2. NPU 配置面与运行计数"
if [ -x /usr/libexec/prism/prism-mem ]; then
    say "-- prism-mem status --"
    /usr/libexec/prism/prism-mem status 2>/dev/null | head -c 1200; echo
    say "-- prism-mem tun-stat --"
    /usr/libexec/prism/prism-mem tun-stat 2>/dev/null | head -c 1200; echo
else
    say "  [WARN] 找不到 /usr/libexec/prism/prism-mem"
fi
if command -v nft >/dev/null 2>&1; then
    for s in dynamic_direct_v4 dynamic_direct_v6 cn_v4 cn_v6; do
        setout="$(nft list set inet prism "$s" 2>/dev/null || true)"
        if [ -n "$setout" ]; then
            n="$(printf '%s\n' "$setout" | grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}|([0-9a-fA-F]{0,4}:){2,}[0-9a-fA-F:]+' | wc -l | tr -d ' ')"
            printf '  nft set %-18s 元素约 %s 个\n' "$s" "$n"
        fi
    done
fi
# 是否有 NPU direct_ht 统计可读（不同机型路径不同，尽力而为）
for p in /sys/kernel/debug/npu*/direct* /sys/class/net/prism0/statistics/*npu*; do
    [ -e "$p" ] && say "  found: $p"
done

head1 "3. 内核进程是否真的用到 SEC / kTLS"
# 取核心进程：优先按 core_type，找不到再 pgrep 候选
PIDS=""
case "$CFG_CORE" in
    concord|mihomo) PIDS="$(pidof "$CFG_CORE" 2>/dev/null || true)" ;;
    singbox|sing-box) PIDS="$(pidof sing-box 2>/dev/null || pidof singbox 2>/dev/null || true)" ;;
esac
[ -n "$PIDS" ] || PIDS="$(pgrep -f 'prism0|/etc/prism/core' 2>/dev/null | head -5 || true)"
if [ -z "$PIDS" ]; then
    say "  [WARN] 找不到正在运行的核心进程"
else
    for pid in $PIDS; do
        cmd="$(tr '\0' ' ' < "/proc/$pid/cmdline" 2>/dev/null | cut -c1-90)"
        say "  pid=$pid cmd=$cmd"
        fds="$(ls -l "/proc/$pid/fd" 2>/dev/null | grep -c 'zx.*-sec' || true)"
        tunfds="$(ls -l "/proc/$pid/fd" 2>/dev/null | grep -c '/dev/net/tun' || true)"
        say "    /dev/zx279133-sec 打开句柄数: ${fds:-0}   /dev/net/tun 句柄数: ${tunfds:-0}"
        if [ "${fds:-0}" -gt 0 ]; then
            say "    [OK]   该内核正在直接调用 SEC 硬件加密"
        else
            say "    [WARN] 该内核没有打开 /dev/zx279133-sec：隧道加密仍是 CPU 软件实现"
        fi
    done
fi
if [ -r /proc/net/tls_stat ]; then
    say "-- /proc/net/tls_stat（非零项；kTLS 全为 0 说明没有内核 TLS 卸载在跑） --"
    grep -vE ' 0$' /proc/net/tls_stat 2>/dev/null | grep -E 'Tls|TLS' | head -12 || say "  (全 0)"
else
    say "-- 没有 /proc/net/tls_stat（kmod-tls 未加载或内核未启用 CONFIG_TLS） --"
fi

head1 "4. 结论提示"
say "  · NPU/NNP 流表卸载只作用于「转发的旁路流量」（nft return 的 CN/直连/端口/ACL）：LAN→WAN 直连不经过内核代理进程。"
say "  · 进入 TUN(prism0) 的代理流量由 NPU TUN V2 做 FakeIP/分流/端口旁路/下行直连，但最终仍需内核进程在 CPU 上终结并加密。"
say "  · 只有 /proc/<pid>/fd 里出现 zx279133-sec（或 kTLS 计数增长）才代表「代理隧道加密」用上了 SEC 硬件；"
say "    仅凭 npu_offload=1 / sec_offload=1 不能推出代理加密已硬件化。"
say "  · dynamic_direct_v4/v6 元素为 0 且直连规则较多时，非 CN 的 DIRECT 流量会退回 TUN/CPU（mihomo-zte 会自动学习填充，Concord 目前不会）。"
