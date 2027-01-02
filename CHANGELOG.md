# Changelog

本项目（Prism / Concord，仅面向 OpenWrt / ZWRT aarch64-musl）安装包与内置 concord 核心的变更记录。
安装包版本形如 `v2.0.0-rNN-concord`（包内文件 `luci-app-prism-2.0.0-rNN.apk`），内置核心由 `ztb666ai/concord` 的 `prism-vX.Y.Z` Release 提供。

## v2.0.0-r47-concord — 2027-01-02

内置核心：`ztb666ai/concord prism-v0.1.8`（main `4a749428`，合并 `concord-net/concord` `6e7e57e`，`build-prism` run `53321089670`）。

### 核心（concord）

- 从 `prism-v0.1.7`（`aec400b`）同步上游 `concord-net/concord` 23 个提交（合并基线 `c6d556a` → `6e7e57e`），仅 2 处合并冲突：`crates/tls/src/policy.rs`（保留 P4 AES-GCM 套件偏好与 `sec_quic::wrap_provider`，合入上游 `any_cert_name` / `verify_path` 签名）和 `.github/workflows/platforms.yaml`（保留 OpenWrt-only CI，丢弃上游 Android/Windows 矩阵）。
- 与 Prism 相关的上游变更：
  - `cb05bb2` `fix(tun)`: Linux 打开持久单队列 TUN 设备；
  - `f49a59a` `fix(config)`: REALITY 默认保留后量子 key share；
  - `8cec97f` `fix(config)`: 配置键精确拼写优先于变体；
  - `851acb3` `feat(dns)`: debug 级逐条记录 DNS 查询；
  - `3acf40a` `feat(rules)`: `PROTOCOL` 按流实际承载匹配；
  - `9642aed` `refactor(transport)`: 去除重复的 sing-mux / XHTTP 实现；
  - API 连接观察可选仅返回计数器、`proxy.states` 仅返回最新结果，以及 MITM/Tailscale/mesh/easytier 等上游改进。
- fork 定制全部保留：P0 QUIC AES-GCM → `/dev/zx279133-sec`、P1 kTLS、P3 DIRECT 动态学习 + NPU `tun_direct_ht` offload、P4 AES-GCM 套件偏好、QUIC HP 默认软件 AES-128-ECB、OpenWrt-only CI 与 `build-prism`。
- 修复 fork 自带 `vision_probe` / `vision_probe_real` 诊断代码的 rustfmt、clippy 与 `wire.md` 常量依据登记，使 `ci` 的 Lint（Check format / Clippy / doc / layers / schema / deny / fuzz）、Release build、Interop、Vendored crates 全部通过；`Test` 368/369 通过，唯一失败为上游 `concord-tailscale` 的 `the_first_packet_reaches_a_relay_that_was_down_for_long`（CI 上 5.7 s > 4 s 断言，OpenWrt/Prism 未使用该模块）。

### 安装包 / 锁文件（prism）

- `core/upstream.lock [asset.stage2]` 升级到 `prism-v0.1.8`（gz 23,300,345 B，sha256 `e727b79e45715a2619153c574296de9ba7ae48fdd0a33474a649724e860165f6`，解压 46,895,768 B），`build-apk.yml` 缓存键同步为 `concord-stage2-e727b79e`，`VER="2.0.0-r47"`。
- 数据面模式（含 r46 新增的 `tproxy` 全协议模式）与硬件开关语义不变；升包后需 `/etc/init.d/prism restart`。

## v2.0.0-r46-concord — 2027-01-02

内置核心不变：`ztb666ai/concord prism-v0.1.7`（commit `aec400b`）。

### 安装包 / 数据面（prism）

- 新增补丁 `0016-tproxy-full-dataplane.patch`，在「数据面转发模式」增加第三项 **`tproxy`（TProxy 全协议模式，TCP + UDP）**，与现有 `tun`（默认）、`hybrid`（TCP TPROXY + UDP TUN）并列。
- `ztb666ai/concord` 的 `tproxy-port` 已同时支持 TCP 与 UDP（`crates/inbound/src/tproxy_udp.rs`），因此**无需改动核心**；改动全部在 `prism-ctl`、`service.js`、`prism-json.uc`。
- 参照 `user-7392/nikki-concord` 的 `hijack.ut`：nft `raw_prerouting`/`raw_output` 扩展为 `{ tcp, udp }` 且 `th dport/sport != 53`，新增 `socket transparent 1`、`iifname lo` 回环规则；TCP+UDP 均 `tproxy ip/ip6 to :7893` 并打 mark `0x163`，仅 ICMP 继续经 `prism0`（mark `0x162`）；NPU TUN V2 旁路端口改为 `tcp:1-65535,udp:1-65535`，`nft -c` 失败时自动回落 `tun`。
- 激活：`uci set prism.config.dataplane_mode='tproxy'; uci commit prism; /etc/init.d/prism restart`（或 LuCI 下拉选择），切换会短暂断网；建议与默认 `tun` 做吞吐/CPU A/B（MASQUE 节点的 QUIC AES-GCM 仍由 P0 SEC 承担，与数据面模式无关）。
- `VER="2.0.0-r46"`；`prism/patches/series` 与 `prism/patches/README.md` 同步更新。全部 16 个补丁在基线 `64c064e5` 上顺序重放通过，`sh -n` / `node --check` 通过。

## v2.0.0-r45-concord — 2027-01-01

内置核心：`ztb666ai/concord prism-v0.1.7`（commit `aec400b`，`build-prism` run `53161367153`）。

### 核心（concord）

- **P3 动态直连学习补齐 NPU 一侧**：`crates/proxy/src/direct_offload.rs` 在 `nft` 写入
  `inet prism @dynamic_direct_v4/v6` 成功后，把同一批已学习 IP 通过
  `/usr/libexec/prism/prism-mem direct-add --ttl 1800 <ip...>` 写入 NPU TUN v2
  `tun_direct_ht`（`0x0e DirectBatch`）。ZX279132（`/dev/nnp`，magic 'V'）与
  ZX279133（`/dev/zx279133-ctl`，magic 'N'）的差异由 `prism-mem` 补丁 0010
  统一处理，Concord 只依赖 `direct-add` CLI，不感知内核 UABI；工具不存在或
  ioctl 失败只记 debug 日志，`nft` 直连与已建立连接不受影响。

### 安装包 / 锁文件（prism）

- `core/upstream.lock [asset.stage2]` 升级到 `prism-v0.1.7`（gz 22,162,111 B，
  sha256 `9e6fcc7a93c72667f269ba38c7924b8250c29d8ea362afb6f548ce7535a1a5c7`，
  解压 44,470,408 B），`build-apk.yml` 缓存键同步为 `concord-stage2-9e6fcc7a`，
  `VER="2.0.0-r45"`。
- 升包后需 `/etc/init.d/prism restart`（apk upgrade 路径不执行 post-install）。

## v2.0.0-r44-concord — 2027-01-01

内置核心：`ztb666ai/concord prism-v0.1.5`（commit `dd5a401`，`build-prism` run `53090449685`；CI 5 job 全绿）。

### 核心（concord）

- **修复 MASQUE / QUIC 系协议全部握手超时**：r41 引入的 QUIC 头部保护（HP）硬件化把 16 B 单块 AES-128-ECB 下发 `/dev/zx279133-sec`（`ZX_SEC_ALG_AES_128_ECB=17`）。真机排查：
  - 硬件 ECB 原语正确：FIPS-197 向量、2000 次单线程、8 线程并发 2400 次多密钥压测均逐字节一致。
  - 但 HP 走 SEC UAPI 的同步 ioctl 路径会让 QUIC 握手超时。临时将 `AUDIT_INTERVAL` 降为 1（每次掩码与软件对拍）后仍零 mismatch、零熔断，MASQUE 依旧 `504 Timeout`；仅关闭 HP 硬件即恢复（约 150 ms）。
  - 根治：`SecHp` 保留完整硬件实现与真机向量自检，但 QUIC HP **默认使用软件 AES-128-ECB**（aarch64 AES 指令，纳秒级）；仅 `PRISM_SEC_HP_HW=1` 显式开启 HP 硬件供诊断/驱动修复后复测。
- **硬件优先策略保持不变**：P0 QUIC 载荷 AES-GCM（NIST 向量真机自检）、P1 kTLS、P3 DIRECT 动态学习、P4 AES-GCM 套件偏好均继续硬件优先；新增 `PRISM_NO_HW_QUIC_GCM` / `PRISM_NO_HW_HP` 独立开关，`PRISM_NO_HW_SEC=1` 仍可一键全关。
- 真机验证（默认配置 `CONCORD_KTLS=1`）：MASQUE 10/10 + IPv6 8/8 节点恢复（144–170 ms 为主），VLESS 正常；启动日志仅见 `SEC GCM ... hardware enabled`，`pd1_dev_sec open_fds=1` 且 `pd1_hw_fifo enq` 随连接增长。

### 安装包 / 锁文件（prism）

- `core/upstream.lock [asset.stage2]` 升级到 `prism-v0.1.5`（gz 22,158,160 B，sha256 `04f568b73db75b9928df16ed390bd855de4e402250ac5ef65ed4efdc218279b7`，解压 44,470,344 B），`build-apk.yml` 缓存键同步为 `concord-stage2-04f568b7`，`VER="2.0.0-r44"`。
- 升包后需 `/etc/init.d/prism restart`（apk upgrade 路径不执行 post-install）。

## v2.0.0-r43-concord — 2027-01-01

内置核心：`ztb666ai/concord prism-v0.1.4`（commit `560c84a9`，`build-prism` run `53008507026`）。

### 核心（concord）

- **修复 DIRECT 动态直连学习不生效**：`direct_offload` worker 启动时一次性探测 `nft list table inet prism`，失败即退出。核心启动阶段（TUN 就绪、prism-ctl 装表前）就会有 DIRECT 拨号，所以探测必然失败，之后所有 `note()` 学习都进了已关闭的通道（`try_send` 报 closed），`dynamic_direct_v4/v6` 集合恒为空。修复后 worker 常驻：每批懒探测，表未就绪就等下一批；`nft add` 失败则丢弃本批记忆并重新探测（应对表被重建）。真机验证：microsoft / live.com 等直连域名 IP 已进入集合。
- 该修复的分支 CI（run `53003327124`）Lint / Test / Release build / Vendored crates / Interop 5 job 全绿后合入 main（`560c84a9`）。

### 安装包（prism）

- 补丁 0015：`prism-ctl` 生成配置时不再给 concord 写 `external-ui-url`（concord 启动报 WARNING 并忽略；面板由 prism 自维护，只对 mihomo 系核心写该键）。
- `core/upstream.lock` / 缓存键升级到 `prism-v0.1.4`（gz sha256 `b0ae35e2…f238`，22,154,823 B；解压 44,470,216 B）。
- 升包后需 `/etc/init.d/prism restart`（apk upgrade 路径不执行 post-install）。

## v2.0.0-r42-concord — 2026-12-31

内置核心：仍为 `ztb666ai/concord prism-v0.1.3`（未重新构建，commit `df29cc11`）。

### 安装包（prism）

- **修复“打开控制面板”进入 `config.js` 空白页**：
  - 原因：点击按钮打开 `/ui/?hostname=…&port=…` 时，concord 的 `/var/run/prism/concord/ui` 面板目录曾处于被替换中的半拷贝状态（只剩 `config.js`），`file_server` 回退到目录列表页（115 B，`<a href="config.js">`）；响应没有 `Cache-Control`，浏览器按 `Last-Modified` 做了启发式缓存，后续点击一直重放这个坏页面，而手工改到 `/ui/` 是另一个缓存键所以能进面板。
  - `prism-run`（concord 分支）与 `prism-ctl`（`extract_ui_archive`）改为“先复制到临时目录、写好 `config.js`，再原子换入”面板目录，不再暴露半拷贝目录（补丁 0013）。
  - `api.js` 的 `buildDashboardUrl`：Concord 且未设置 `ctrl_secret` 时直接返回 `http://<host>:<port>/ui/`（面板后端由 `prism-run` 写入的 `config.js` 提供），避开查询串 URL 上已缓存的旧响应；设置密钥时仍带 `?hostname&port&secret` 以自动登录（补丁 0014）。
- 升包后需 `/etc/init.d/prism restart`（apk upgrade 路径不执行 post-install）。

## v2.0.0-r41-concord — 2026-12-31

内置核心：`ztb666ai/concord prism-v0.1.3`（commit `df29cc11`；`concord-linux-arm64.gz` 22,149,909 B，sha256 `dc5ffb5da3c9372373fc709e5575bc9a00219743a4954344a7de3e3704a39872`，解压 44,470,168 B；静态 musl + jemalloc，4 KiB 页）。

### 核心（concord）

- **重新构建**：基于同步上游后的 main `df29cc11` 产出 `prism-v0.1.3`（`build-prism` run `52991409117`）。
- **P4 套件偏好**：TLS 优先 AES-GCM（TLS1.3 `TLS_AES_128/256_GCM`、TLS1.2 ECDHE AES-GCM 排在 ChaCha20 / CBC 之前且不删套件），避免 P0/P1 因协商到 ChaCha20 而静默落空。
- **P1 kTLS 正确性**：TX 强制整记录写，拒绝部分写与 writev 合批；收到 KeyUpdate 时快速失败而非静默忽略。
- **P0 QUIC 头部保护硬件化**：HP 改走 SEC `AES_128_ECB`（`ZX_SEC_ALG_AES_128_ECB=17`），设备/ECB 不可用时回退软件 AES。
- **上游同步**：合并 `concord-net/concord` 7 个提交，包括 socks5 close-all 应答修复、Windows 路径检查、netstack 关闭连接测试修复（消除 `link did not settle` 基线失败）、ShadowTLS v2 测试修复、xtask 私有名单逻辑等；保留 fork 的 OpenWrt-only `ci.yaml`。
- **合并后门禁修复**：`concord-sec` 继承 workspace lints 并为 `unsafe_code` / `dead_code` / `disallowed_methods` 补 `reason`；`direct_offload` worker 改走 `Tasks::spawn_to_end`；补齐 SEC 与 direct offload 的 tunables / wire 依据。
- **测试稳定性**：Interop `udp_round_trip` 忽略与期望回显不符的杂包并在超时报出来源/长度；mesh 测试修复 `ClaimRig` 桥登记竞态。

### 安装包

- 版本号 `2.0.0-r41`，核心缓存键更新为 `concord-stage2-dc5ffb5d`。
- 安装树、补丁、`CONCORD_KTLS=1` / `CONCORD_DYNAMIC_DIRECT=0` / `PRISM_NO_HW_SEC=1` 等开关与此前一致；仍为无运行库依赖的静态 musl 二进制。
- 产物：`luci-app-prism-2.0.0-r41.apk`（24,634,197 B）、`luci-app-prism-full.tar.gz`（24,711,201 B），见 GitHub Release `v2.0.0-r41-concord`。

### CI

- `ztb666ai/concord`：`ci` run `52979191392`（PR #2）与 `52985707998`（main push）的 Lint / Test / Release build / Vendored crates / Interop 5 个 job 全绿；`build-prism` run `52991409117` 成功发布 `prism-v0.1.3`。
- `ztb666ai/PrismConcordRust`：`build-apk` run `52993535760`（push）与 `52993565232`（workflow_dispatch，发布 Release）均成功，apk 自检通过。

## v2.0.0-r40-concord — 2026-12-31

- 内置核心 `prism-v0.1.2`（`concord @ 0bdd63e`）：P0 QUIC 载荷 → `/dev/zx279133-sec`、P1 kTLS（UCI `ktls_tx=1` 自动注入 `CONCORD_KTLS=1`）、P3 DIRECT 出站 IP 写 `inet prism dynamic_direct_v4/v6`。
- 安装包内置 MetaCubeXD 控制面板到 `/etc/prism/ui`，post-install 自动 `rpcd reload` 并配置默认面板后端；`prism-mem` 兼容 ZX279132 独立 `nnp.ko` 的 TUN V2 接口。
- 真机验证：`/proc/<pid>/fd` 出现 `/dev/zx279133-sec`，SEC `pd1_hw_fifo` 计数增长、`TlsTxSw/TlsRxSw` 增长、`TlsDecryptError=0`（详见 `docs/硬件加速利用评估.md` §8）。

## 更早版本

`v2.0.0-r30` … `v2.0.0-r39` 的增量说明见 GitHub Releases 与 `docs/变更说明-硬件加速与kTLS联动.md`。
