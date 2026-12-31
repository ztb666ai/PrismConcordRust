#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""把一份 mihomo/concord profile 按 Prism 场景做保守优化。

用法：
    python3 optimize-profile.py <input.yaml> <output.yaml>

只做「在 prism 下确实会生效」或「至少对齐默认值、避免误导」的改动；
凡是 prism 会整段重写的段（port/tun/dns/sniffer/...），只加注释说明真正该改 uci 的键。
每处改动独立匹配，命不中会打印 skip 并继续，最后汇总计数（未命中任何一项时退出码 1）。
脚本不联网、不含任何订阅信息，输出为 LF 换行。
"""
import sys

NL = chr(10)


def L(*lines):
    return NL.join(lines) + NL


# (标题, 原文, 新文, 是否必须唯一匹配)
RULES = [
    (
        "tproxy 端口对齐默认 7893 + 提示端口由 uci 覆盖",
        L("mixed-port: 7890", "redir-port: 7892", "tproxy-port: 7895"),
        L(
            "# 注意：端口/日志/ipv6/mode 由 prism 从 uci 生成，运行时会整段覆盖（这里只对齐默认值）",
            "mixed-port: 7890",
            "redir-port: 7892",
            "tproxy-port: 7893",
        ),
        True,
    ),
    ("日志级别 warning→error（少一条日志少一次锁竞争）", L("log-level: warning"), L("log-level: error"), False),
    (
        "标注 sniffer 段会被 uci 重写",
        L("sniffer: # === Sniffer 设置 ==="),
        L(
            "# sniffer 段会被 prism 按 uci（sniffer_enable / bypass_cn）整体重写，这里的值仅在独立运行时生效",
            "sniffer: # === Sniffer 设置 ===",
        ),
        False,
    ),
    (
        "标注 tun 段会被 uci 重写，并给出 tun_mtu 的正确改法",
        L(
            "tun:",
            "  enable: true # or \u2019false\u2018 Tun will have conflict with HNAT",
            "  stack: mixed",
            "  mtu: 1280 # old 1400",
        ),
        L(
            "# 无效：prism 会从 uci 重新生成整段 tun（tun_device/tun_stack/tun_mtu），且 concord 忽略 stack/mtu。",
            "# 要改 MTU 请用： uci set prism.config.tun_mtu='1280' && uci commit prism && /etc/init.d/prism restart",
            "tun:",
            "  enable: true",
            "  stack: mixed",
            "  mtu: 1280",
        ),
        False,
    ),
    (
        "DNS prefer-h3 关掉（QUIC 型 DoH 在 ZX279133 上单核 2~3%/Mbps）",
        L("  prefer-h3: true"),
        L(
            "  prefer-h3: false # H3/DoH 走 QUIC，ZX279133 上 QUIC 单核成本 2~3%/Mbps，改回 TCP DoH 更省"
        ),
        False,
    ),
    (
        "标注 dns 段会被 uci 重写（fake-ip-filter 例外）",
        NL + L("dns:", "  enable: true"),
        NL
        + L(
            "# dns 段会被 prism 用 uci 整段重写（fakeip_filter 除外：由 prism-fakeip-sync 从本文件同步回去）。",
            "# 真正生效的 DNS 设置请在 uci 上改：prism.config.cn_dns / proxy_dns / node_dns / fakeip_v4 / fakeip_v6",
            "dns:",
            "  enable: true",
        ),
        False,
    ),
    (
        "健康探测降频并加 lazy（720/800 → 1800/1500/lazy）",
        L(
            "      enable: true",
            "      url: https://www.gstatic.com/generate_204",
            "      interval: 720",
            "      timeout: 800",
        ),
        L(
            "      enable: true",
            "      url: https://www.gstatic.com/generate_204",
            "      interval: 1800 # 原 720：与 Airport1 一致，探测降频",
            "      timeout: 1500 # 原 800：避免 XHTTP/EdgeTunnel 节点被误判",
            "      lazy: true    # 原缺失：节点没被用到就不探测",
        ),
        False,
    ),
    (
        "非国内 UDP/443 由代理改为 REJECT（逼客户端回落 TCP）",
        L(
            "  - AND,((NETWORK,udp),(DST-PORT,443),(NOT,((OR,((RULE-SET,cn),(RULE-SET,cnip)))))),AIProxy"
        ),
        L(
            "  # 原为 AIProxy：非国内 UDP/443 送进代理（QUIC 2~3%/Mbps）。改为 REJECT，强制客户端回落 TCP",
            "  - AND,((NETWORK,udp),(DST-PORT,443),(NOT,((OR,((RULE-SET,cn),(RULE-SET,cnip)))))),REJECT",
        ),
        True,
    ),
    (
        "国内 IPv6 直连段补 no-resolve（避免为 IP 规则触发 DNS）",
        L(
            "  - IP-CIDR6,240e::/12,DIRECT     # 电信",
            "  - IP-CIDR6,2409::/12,DIRECT     # 联通",
            "  - IP-CIDR6,2408::/12,DIRECT     # 移动",
        ),
        L(
            "  - IP-CIDR6,240e::/12,DIRECT,no-resolve     # 电信",
            "  - IP-CIDR6,2409::/12,DIRECT,no-resolve     # 联通",
            "  - IP-CIDR6,2408::/12,DIRECT,no-resolve     # 移动",
        ),
        True,
    ),
    # --- 健康探测风暴治理：url-test 组默认 every 300s + lazy=false，会周期性对组内
    # --- 全部节点做一次真实建连探测。WARPAUTO(31)/WARPAI(83) 全是 MASQUE/QUIC 节点，
    # --- 一次全量探测就是 114 条 QUIC 握手，在 2 核 ZX279133 上直接和代理流量抢 CPU。
    (
        "WARPAUTO 组：降频 + lazy（31 个 MASQUE 节点默认每 300s 全量握手）",
        L(
            "  - name: WARPAUTO",
            "    type: url-test",
            "    proxies:",
        ),
        L(
            "  - name: WARPAUTO",
            "    type: url-test",
            "    url: https://www.gstatic.com/generate_204",
            "    interval: 1800 # 原缺失（默认 300s）",
            "    timeout: 1500",
            "    tolerance: 100",
            "    lazy: true    # 原缺失：用不到的节点不探测",
            "    proxies:",
        ),
        True,
    ),
    (
        "WARPAI 组：降频 + lazy（83 个 MASQUE 节点默认每 300s 全量握手）",
        L(
            "  - name: WARPAI",
            "    type: url-test",
            "    proxies:",
        ),
        L(
            "  - name: WARPAI",
            "    type: url-test",
            "    url: https://www.gstatic.com/generate_204",
            "    interval: 1800 # 原缺失（默认 300s）",
            "    timeout: 1500",
            "    tolerance: 100",
            "    lazy: true    # 原缺失：用不到的节点不探测",
            "    proxies:",
        ),
        True,
    ),
    (
        "AI地区兜底：探测降频 350→1800、超时 600→1500、补 lazy",
        L(
            "    interval: 350",
            "    tolerance: 50",
            "    timeout: 600",
        ),
        L(
            "    interval: 1800 # 原 350：覆盖 Airport1 筛选后的全部节点，降频",
            "    tolerance: 100 # 原 50",
            "    timeout: 1500 # 原 600",
            "    lazy: true    # 原缺失",
        ),
        True,
    ),
    (
        "AIProxy 组：探测降频 350→1800、补 timeout/lazy",
        L(
            "    interval: 350",
            "    tolerance: 50",
            "    ",
        ),
        L(
            "    interval: 1800 # 原 350",
            "    tolerance: 100 # 原 50",
            "    timeout: 1500",
            "    lazy: true    # 原缺失",
            "    ",
        ),
        True,
    ),
    (
        "FANUS 组：探测降频 450→1800、补 timeout/lazy",
        L(
            "    interval: 450",
            "    tolerance: 50",
        ),
        L(
            "    interval: 1800 # 原 450",
            "    tolerance: 100 # 原 50",
            "    timeout: 1500",
            "    lazy: true    # 原缺失",
        ),
        True,
    ),
]


def main():
    if len(sys.argv) != 3:
        print(__doc__)
        return 2
    src_path, dst_path = sys.argv[1], sys.argv[2]
    src = open(src_path, encoding="utf-8").read()
    applied = skipped = 0
    for title, old, new, unique in RULES:
        n = src.count(old)
        if n == 0:
            print("skip   :", title)
            skipped += 1
            continue
        if unique and n != 1:
            print("skip   : %s（命中 %d 次，预期 1 次）" % (title, n))
            skipped += 1
            continue
        src = src.replace(old, new)
        print("apply  :", title, "(x%d)" % n if n > 1 else "")
        applied += 1
    open(dst_path, "w", encoding="utf-8", newline=NL).write(src)
    print("done: applied=%d skipped=%d chars=%d" % (applied, skipped, len(src)))
    return 0 if applied else 1


if __name__ == "__main__":
    sys.exit(main())
