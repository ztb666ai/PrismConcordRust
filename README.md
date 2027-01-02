# PrismConcordRust

> **目标平台说明**：本项目仅面向 **OpenWrt / ZWRT**（中兴 ZX279133，aarch64 Linux + musl，`/dev/zx279133-sec`）使用；Android / Windows / macOS 不是目标平台，相关 CI job 已移除。

在 ZWRT（中兴 ZX279133 平台 OpenWrt）上，用 **Prism 的 LuCI 界面**驱动 **Concord（Rust/mihomo 兼容内核）**，
并给它接上 **中兴 SEC 硬件加密引擎**（`/dev/zx279133-sec`）的项目。

目标产物：一个比 mihomo-zte 更省内存、加密吞吐接近的软路由代理方案。

## 上游依赖

| 上游 | 用途 | 我们的关系 |
|---|---|---|
| [fxfall/ZWRT](https://github.com/fxfall/ZWRT/tree/next/package/fxfall/luci-app-prism) `package/fxfall/luci-app-prism` | 控制器 + LuCI 界面（双内核可插拔） | 打补丁，增加第三种内核 `concord` |
| [user-7392/nikki-concord](https://github.com/user-7392/nikki-concord) | Concord 的 OpenWrt 打包与构建经验 | 复用其 vendor 依赖集与交叉编译方式；补面板静态服务 |
| [v62p7w24s9-pixel/mihomo-zte](https://github.com/v62p7w24s9-pixel/mihomo-zte) | SEC 硬件加密的参考实现（Go，零 cgo） | 照抄其 ioctl/arena 设计，用 Rust 重写 |

前置事实（已核对源码，不是推测）：

- ZWRT 内核侧已具备：`/dev/zx279133-sec`（UAPI：`package/zte/zx-sec-ctl/src/zx279133_sec.h`）、
  `target/linux/zte/patches-7.3/257-crypto-zx279133-ipsec.patch`、`/sys/module/zx279133_ipsec/parameters`。
- prism 已经把 nft/TPROXY/TUN/NPU 调参做完，内核只负责「读配置 + 说 Clash API」。
- Concord CLI 是 `concord run -d <home> -c <file>`；`--version` 可用（输出 `0.1.1`），但 **`-v`/`-h` 会被当成宿主进程名进入 embedded 模式并阻塞在 stdin**（探测必须先试 `--version` 再试 `run -h`）；配置校验用 `concord -t -c <file>`；`external-ui`/provider 路径**不接受符号链接**且必须在 home 内——这几点是必须改的地方（见补丁 0002/0004/0012）。

## 目录结构

```
PrismConcordRust/
├── .github/workflows/
│   ├── sec-ci.yml          CI：host 单测 + aarch64-musl 硬件路径类型检查
│   └── build-apk.yml       出 apk（zig cc 编 prism-mem + apk mkpkg）+ 覆盖式安装树 tar.gz
├── docs/                  设计与调研
│   ├── 可行性方案.md       三仓库契约对照、分档路线、8 处补丁、验证路径
│   ├── ADR-0001-地基决策.md 上游版本 pin、二进制来源、体积预算、许可合规
│   ├── 硬件加速利用评估.md  哪些流量吃到 NPU/SEC、Concord 现状与接入路线（2026-12-31）
│   ├── 代理配置优化建议.md  profile 可改/不可改、optimize-profile.py 的 14 条变换
│   ├── 优化待办-MASQUE与EdgeTunnel.md 设备实测基线与待办
│   └── M0-M1-上机清单.md    设备侧逐步操作、判据、失败对照、回滚
├── prism/                 对 luci-app-prism 的改动
│   ├── patches/           *.patch 与 series（0001-... 按顺序）
│   └── scripts/           optimize-profile.py / accel-report.sh / fakeip-sync / metrics / ui-config
├── core/                  对 Concord 源码的改动
│   ├── upstream.lock      上游 commit / 资产 / sha256 的唯一真源
│   └── patches/
├── sec/                   Rust crate：SEC 硬件 AES-GCM（concord-sec）
│   └── src/
├── scripts/               上机与构建脚本
│   ├── m0-smoke.sh         设备侧：依赖/空间检查 → 装二进制 → 切内核 → 验证
│   ├── m1-apply-patches.sh 构建机：对 ZWRT 源码树打 6 个补丁
│   ├── m1-overlay-files.sh 设备侧：覆盖式安装（纯脚本包，秒级回滚，替代装 apk）
│   └── device-check.sh     设备侧：只读采集状态，判断 M0/M1 是否通过
└── dist/                  ipk / 二进制产物（不入库）
```

## 里程碑

| 编号 | 内容 | 判定标准 |
|---|---|---|
| **M0** | 手工用 Concord 二进制替换 prism 的 mihomo 槽位 | `:9090/version`、`/proxies` 有响应，设备能上网 |
| **M1** | prism 增加 `core_type=concord`（uci / init.d / prism-run / prism-ctl / service.js） | LuCI 切到 concord 后 `prism-ctl status` 正常、nft 与 ip rule 生效 |
| **M2** | 面板可用（上游 `external-ui` 已支持，只需软链 `ui` 进 concord home） | `http://<router>:9090/ui/` 能看到节点并切换 |
| **M3** | `concord-sec` 接入 `shadowsocks-crypto` | 开/关 `PRISM_NO_HW_SEC` 的吞吐与 CPU 有可复现差异，KAT 通过 |

## 已定的地基（ADR-0001）

| 项 | 结论 |
|---|---|
| 上游版本 | pin `fcd534e`（tag `v0.1.1+3`，2026-12-20），不跟 main |
| 起始二进制 | 官方 `concord-v0.1.1.3-aarch64-unknown-linux-musl`（sha256 `05bb3193…`，需 `libstdcpp`+`libgcc`，**无需 glibc**） |
| 正式二进制 | 自建静态裁剪版，目标 ≤ 15 MiB（`xtask dist` + musl-cross，musl 必带 `jemalloc`） |
| 部署方式 | 核心**不进固件**（官方产物 32.3 MiB > 48 MiB 的 kernel 槽位），走 prism 上传/下载或 `/tmp` |
| 许可证 | GPL-3.0：再分发须附 LICENSE 与源码获取方式，我们的补丁同样以 GPL-3.0 发布 |

## 关于产物格式（OpenWrt 25.12 用 apk）

| 东西 | 是不是 apk | 怎么上机 |
|---|---|---|
| concord 内核 | 不是，裸 ELF | `scp` 到 `/etc/prism/core/concord`（M0） |
| 本项目的 6 个 prism 补丁 | 纯脚本改动 | ① 覆盖文件，秒级回滚（`m1-overlay-files.sh`）② 装 apk（正式） |
| luci-app-prism | 是 | `apk add --allow-untrusted` |

apk 里的 `src/prism-mem.c` 是一个纯 POSIX 的 C 文件，CI 用 zig cc 交叉编译为
`aarch64-linux-musl` 静态二进制，再用 Alpine 的 `apk-tools-static`（`apk mkpkg`）打包，
不再依赖 480 MB 的 OpenWrt SDK；打包后会把 apk 装进空 rootfs 自检。
详见 `.github/workflows/build-apk.yml`。
profile 侧的保守优化可复用 `prism/scripts/optimize-profile.py <in.yaml> <out.yaml>`。

## 当前状态

- [x] 三仓库源码核对、接口契约梳理（见 `docs/可行性方案.md`）
- [x] 项目骨架
- [x] 地基：上游 commit 与二进制来源（见 `docs/ADR-0001-地基决策.md`、`core/upstream.lock`）
- [x] M0 冒烟：2026-12-27 在 ZX279133 实机通过（musl 兼容、`concord run -h` 正常、API 200）
- [x] M1 上机验证：`core_type=concord`、`running=true`、`tun_up=true`、`api=200`，代理实测出口日本东京
- [x] M2 面板：metacubexd 8.2 MB 装入 `/etc/prism/ui`，`/ui/` 返回 200
- [x] CI 出包：`build-apk.yml` 约 90 秒完成（zig cc 交叉编译 + apk mkpkg + 空 rootfs 自检），
      最新产物 `luci-app-prism-2.0.0-r47.apk`（约 25.1 MB）/ `luci-app-prism-full.tar.gz`（约 25.2 MB），
      内置静态 concord `prism-v0.1.8`（44.7 MiB）与面板，无运行库依赖；见 Release `v2.0.0-r47-concord` 与 `CHANGELOG.md`
- [x] 安装树完整：`prism-mem` 已交叉编译并部署（CI 必须在 .config 里选中包，否则 compile 静默跳过）
- [x] 稳定性基线：12 分钟采样 RSS 42 MB ±1 MB、线程 3、系统可用内存稳定，无泄漏迹象
- [x] 硬件加速利用评估：Prism 层（nft 旁路 + NPU TUN V2）+ fork 核心的 P0 QUIC→SEC、P1 kTLS、P3 动态直连已接入；
      `r40` 真机确认 `/dev/zx279133-sec` 打开、MASQUE 流量走 SEC 硬件（详见 `docs/硬件加速利用评估.md` §7）
- [x] `sec/` crate：UAPI/ioctl/arena mmap/`SUBMIT_BATCH`/AEAD 门面/QUIC packet AEAD 与头部保护/`secprobe`，
      `sec-ci` 通过（host test + aarch64-musl check + secprobe artifact）
- [x] M3 接入 Concord（fork `ztb666ai/concord`，已进 `main`）：P0 QUIC 载荷 → SEC（`70f4563`）、
      P3 dynamic DIRECT 写 nft 集合（`70f4563`）、P1 kTLS（`feabc12`，`CONCORD_KTLS=1` 开启）、
      环境开关对齐 prism（`e3a2bb7`）；`0011-concord-tuning.patch` 令 UCI `ktls_tx` 联动 `CONCORD_KTLS`（`40f92f9`）；
      OpenWrt 目标 CI 已精简并全绿（Lint / Test / Release build / Interop / Vendored crates / `build-prism` aarch64-musl 构建；netstack 2 个基线用例已随上游修复，详见 `docs/硬件加速利用评估.md` §7）；已同步上游 `concord-net/concord`（HEAD `df29cc11`，保留 OpenWrt-only CI）
- [x] M3 真机验收（部分）：`luci-app-prism-2.0.0-r40.apk` 已装机，API `/version=v0.1.2`，
      `/proc/<pid>/fd` 出现 `/dev/zx279133-sec`，3 次 MASQUE 延迟测试使 SEC `pd1_hw_fifo` +131 ops / +91,903 B（0 新增错误），
      `CONCORD_KTLS=1` 下 `/proc/net/tls_stat` 的 `TlsTxSw`/`TlsRxSw` 增长（18）；
      [ ] 待补：`dynamic_direct_v4` 元素增长与 `PRISM_NO_HW_SEC=1` / kTLS 开关的吞吐 A/B
- [x] r41 出包：核心重新构建为 `prism-v0.1.3`（`concord @ df29cc11`，含 P4/kTLS 整记录写/QUIC HP 硬件化与上游同步；
      HP 硬件化后经真机证实会拖垮 QUIC 握手，r44 已默认改回软件 AES-ECB），
      安装包 `luci-app-prism-2.0.0-r41.apk` 已发布 `v2.0.0-r41-concord`
- [x] r42 修复并已装机：修复「打开控制面板」跳到只剩 `config.js` 的目录列表空白页（补丁 0013/0014：面板目录原子替换 +
      Concord 无密钥时直接打开 `/ui/`），发布 `v2.0.0-r42-concord`（`luci-app-prism-2.0.0-r42.apk`）；真机已升 r42，
      `prism-run`/`concord` 重启后运行 `Concord 0.1.3`（`/proc/<pid>/exe` 未删除），`/ui/` 与 `/ui/?hostname=…` 均返回 200 index.html
      [ ] 待补：P4 套件、HP 硬件计数、kTLS 大文件压测的真机复测数据
- [x] r43 修复并已装机：核心重新构建为 `prism-v0.1.4`（`concord @ 560c84a9`），修复 DIRECT 动态直连学习不生效
      （direct offload worker 启动探测 `inet prism` 表失败即退出，学习全部丢失；改为每批懒探测、add 失败重探），
      真机验证 `dynamic_direct_v4/v6` 能学到直连域名 IP；补丁 0015 不再给 concord 写 `external-ui-url`；
      发布 `v2.0.0-r43-concord`（`luci-app-prism-2.0.0-r43.apk`）
- [x] r44 修复并已装机：核心升级为 `prism-v0.1.5`（`concord @ dd5a401`），修复 MASQUE / QUIC 系协议全部握手超时
      （r41 的 HP 16 B 单块走 SEC ioctl 路径导致握手失败，即便每次掩码对拍正确也仍 504 Timeout；改为 HP 默认软件
      AES-128-ECB，P0 GCM / P1 kTLS / P3 DIRECT 保持硬件优先；新增真机向量自检与分路径熔断），
      真机验证 MASQUE 10/10 + IPv6 8/8 节点恢复（144–170 ms 为主），发布 `v2.0.0-r44-concord`
- [x] r46 数据面扩展（核心仍为 `prism-v0.1.7`）：补丁 `0016` 新增第三项「TProxy 全协议模式 (TCP + UDP)」（UCI `dataplane_mode=tproxy`），
      TCP/UDP 均经 nftables TPROXY 直达 Concord `tproxy-port: 7893`（核心已内置 UDP TPROXY），跳过 TUN 与 NPU TUN 分流；
      ICMP 仍走 `prism0`、DNS 53 排除、`nft -c` 失败自动回落 `tun`。发布 `v2.0.0-r46-concord`（待真机 A/B）
- [x] r47 核心升级为 `prism-v0.1.8`（`ztb666ai/concord @ 4a749428`）：合并 `concord-net/concord` 23 个提交（Linux 持久单队列 TUN、
      REALITY 默认保留 PQ key share、配置键精确拼写优先、DNS debug 查询日志、PROTOCOL 按流匹配、sing-mux/XHTTP 去重等），
      P0/P1/P3/P4 硬件路径与 r46 数据面模式（含 `tproxy`）全部保留；`ci` Lint / Release build / Interop / Vendored crates 全绿，
      发布 `v2.0.0-r47-concord`

## 能力与路线文档

- `docs/当前能力与未来优化方向.md`：r44 能力矩阵、真机实测证据、BoringSSL 指纹伪装路径的能力边界与后续优化优先级
- `docs/完成说明与后续待办.md`：r40–r44 完整变更时间线与剩余待办
- `scripts/device-acceptance.sh`：核心 / APK 升级后的一键只读真机验收（`PROBE_MASQUE=3` 附带节点抽样）

## 非目标

- 不 fork ZWRT 主仓库（走 overlay / 补丁方式接入其构建）。
- 不改 prism 的数据面逻辑（nft / TPROXY / NPU 保持原样）。
- `r41` 起发布包已内置 fork 核心（`r40` 为 `prism-v0.1.2`；`r41`/`r42` 为 `prism-v0.1.3`；`r43` 升 `prism-v0.1.4` 修 DIRECT 动态直连学习；`r44` 升 `prism-v0.1.5` 修 MASQUE/QUIC 握手超时，HP 默认软件 AES、P0 GCM/kTLS/DIRECT 硬件优先）；UCI `ktls_tx` 即为总开关（concord 核自动注入 `CONCORD_KTLS=1`），
  也可用 `list concord_env` 覆盖；`CONCORD_DYNAMIC_DIRECT=0` 关 P3、`PRISM_NO_HW_SEC=1` 全关、`PRISM_NO_HW_QUIC_GCM=1` 单独关 QUIC 载荷 GCM、`PRISM_SEC_HP_HW=1` 显式开启 HP 硬件诊断（路线见 `docs/硬件加速利用评估.md` §7）。