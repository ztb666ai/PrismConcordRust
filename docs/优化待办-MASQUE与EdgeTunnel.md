# 优化待办：MASQUE 与 EdgeTunnel

> **目标平台说明**：本项目仅面向 **OpenWrt / ZWRT**（中兴 ZX279133，aarch64 Linux + musl，`/dev/zx279133-sec`）使用；Android / Windows / macOS 不是目标平台，相关 CI job 已移除。

记录 2026-12-28 的分析结论，供下次继续。所有数据来自 ZX279133 设备（192.168.2.5）实测，
测速时必须抓 `/connections` 校验 `chains`，避免落到 DIRECT 规则（`DOMAIN-SUFFIX,cloudflare.com,DIRECT`
曾导致整轮对比数据作废）。

## 已确认的基线（不要再重复测）

| 路径 | 每 Mbps 单核成本 | 备注 |
|---|---|---|
| vless+vision / trojan（机场） | 0.19~0.25% | 100 Mbps 约占 20% 单核 |
| vless+xhttp（Worker） | 相近 | 同上 |
| masque（WARP / QUIC） | **2~3%** | 22 Mbps 已占 44% 单核，是唯一 CPU 瓶颈项 |

SEC 硬件能力（secprobe 实测）：AES-256-GCM 128 B~16 KB 为 822~1832 Mbps（软件 105~110 Mbps）；
QUIC 1200 B 包 614 Mbps / 65k pkt/s；QUIC 头部保护 537k pkt/s。当前 WARP 流量约 2.3k pkt/s，
硬件能力富余 20 倍以上。

已做过但无收益、不要重做的：

- `rmem_max/wmem_max=8MB`、`netdev_max_backlog=2000`、`tcp_mtu_probing=1`、`tcp_fastopen=3`（TCP 场景）
- RPS/XPS（`rps_cpus` 按 nproc 动态计算，已验证写入正确）——对当前吞吐无影响

## P0 quinn AEAD -> SEC 接线（唯一能降低 CPU 的手段）

三步：

1. patch rustls，暴露 QUIC packet key 与 iv（`quic::PacketKey` 只给 in-place 接口）；
2. 把 `sec/src/quinn_crypto.rs` 的 `SecQuicKey` / `SecQuicHeaderKey` 包成 quinn 的
   `PacketKey` / `HeaderKey`（trait 公开，无需 fork quinn）；
3. `concord-quic` 构建 `quinn::ClientConfig` 处换 crypto backend。

前置成本（已具备）：自建静态 concord 的 CI 已跑通（`ztb666ai/concord` 的 `build-prism.yml`）；
Rust 侧 `sec/` crate 已具备 UAPI/arena/`SUBMIT_BATCH`/AEAD 门面/QUIC packet AEAD + 头部保护（`sec-ci` 通过）。
仍缺：先真机跑 `secprobe` 验证，再 patch vendored rustls/quinn 注入 `SecQuicKey`，详见
`docs/硬件加速利用评估.md` §5（P0）。

注意：SEC 只能加速 QUIC 的 AES-GCM 部分，WireGuard 的 ChaCha20 无法加速，
预计可省这条路径 30~50% 的加密 CPU。

## P1 masque MTU 三档 A/B

节点级参数（profile 里每个 masque 节点的 `mtu` 字段），不需要重新订阅。
现状 1280，试 1360 / 1400 / 1420，每档两轮，记录吞吐与丢包。
超过物理 MTU 会造成分片黑洞，逐档加。

## P2 内核 UDP 专项（上次测的是 TCP，需分开复测）

| 项 | 现状 | 建议 |
|---|---|---|
| `nf_conntrack_udp_timeout` | 30 | 120 |
| `nf_conntrack_udp_timeout_stream` | 120 | 300 |
| `net.core.rmem_max` / `wmem_max` | 2 MB | 8 MB |
| `taskset` 绑核 | 无 | concord 绑到另一核，避开网卡 softirq |
| UDP GRO | 未知 | `ethtool -k <wan>` 看 `rx-udp-gro-forwarding` |

判据用 UDP InErrors（`/proc/net/snmp`）、丢包率、吞吐抖动，不只看 Mbps。

## P3 清掉启动日志里的三个既有告警

```
tun.inet4-address: unknown key
tun.inet6-address: key is not supported ... TUN captures other traffic than the profile says
the external controller at 0.0.0.0:9090 has no secret
```

**前两条已在 r32 修掉**：`prism-ctl` 生成配置时硬编码写这两个 mihomo 专属字段，与 profile 无关
（改 profile 无效），现在构建阶段整段删除。注意 r31 是坏包：只删了 `printf` 留下一空 `if` 块，
ash 报 `unexpected "fi"`，`prism-ctl` 生成配置失败导致核心起不来；r32 改为连同 `if/fi` 整块删除。

**第三条按用户决定保持现状**：`prism-ctl` 支持 `uci prism.config.ctrl_secret`（非空即写
`secret: "..."`），但设置后面板必须先填密钥才能连后端，而 `config.js` 只注入了
`defaultBackendURL`，会失去"打开即用"。要做得先确认 metacubexd 能否在
`__METACUBEXD_CONFIG__` 里预置 secret。

## P4 长效指标采样

定时记录「Mbps / concord 单核% / UDP 错误」趋势，用于区分“线路变化”与“配置退化”。

## EdgeTunnel（vless + xhttp + xudp）待办

节点现状（用户 2026-12-28 提供）：`mode=stream-one`、`alpn=`（空）、`fp=chrome`、
`path=/proxyip=ProxyIP.US.CMLiussss.net`、server 为 CF 优选 IP、端口 443/2083/8443/2096、
`xmux.maxConnections=4`、xPadding(tokenish/queryInHeader)。

按影响排序：

1. **`alpn` 显式设 `h2`**（或 `[h2, http/1.1]`）：空值时可能协商到 h1.1，XHTTP 退化为逐 POST，
   `xmux` 也失效；这是零成本改动。写 `h3` 是错的——Worker 侧只按 h2/h1.1 处理。
2. **对比 `mode=packet-up`**：stream-one 全部流量挤在单条 h2 流上，受单流窗口限制；
   packet-up 多 POST 并发，大流量通常更快，代价是首包略慢。需要重新生成订阅。
3. **换端口**：443 / 2083 / 8443 / 2096 在同 worker 上分别测（运营商 QoS 与 DPI 待遇不同）。
4. **`proxyip` 是结构性瓶颈**：`ProxyIP.US.CMLiussss.net` 是公共共享出口，
   所有使用者共用带宽且可能被风控。自建 proxyip（小 VPS + socks5）可独占出口。
5. 注意 CF 免费额度：每 worker 10 万请求/天 + CPU 限额，XHTTP 请求数偏高，触顶后突然变慢。

节点优选（endpoint/优选 IP）由用户自行完成，不在本待办范围。

## 交付与运维备忘

- 升级 apk 后必须补 `/etc/init.d/prism restart`：apk 在 upgrade 路径不执行 `post-install`。
- **全新安装后 LuCI 报 `RPC call to luci.prism/... failed with error -32000: Object not found`**：
  rpcd 只在启动/reload 时扫描 `/usr/libexec/rpcd`，装完不 reload 就没有 `luci.prism` 对象。
  r30 起 `post-install` 会自己 `/etc/init.d/rpcd reload`；但 upgrade 路径不跑 post-install，
  升级后仍需手动 reload 一次。
- 首次安装时 `post-install` 里的 `restart` 会打印
  `Command failed: ubus call service delete {"name":"prism"} (Not found)`：procd 里还没有实例，
  属无害噪音，r30 起已静默并兜底 `start`。
- `ui_installed: false`（面板没下载）时，可直接把 metacubexd 的 `compressed-dist.tgz`
  解压到 `/etc/prism/ui`（根目录就是 `index.html` + `_nuxt/`），重启后 prism-run 会自动
  复制到 concord home 并生成 `config.js`。
- 面板（metacubexd）默认后端已由 0004 补丁改写为跟随访问地址，配置在
  `<concord home>/ui/config.js`，重装/重启都不会丢失。
- 构建产物：`luci-app-prism-<ver>.apk`（含 concord 核心，架构 `aarch64_cortex-a53`，
  依赖 `libc` + `libstdcpp6`），安装需 `--allow-untrusted`。