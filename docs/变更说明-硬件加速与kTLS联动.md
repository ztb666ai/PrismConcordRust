# 变更说明：Prism / Concord 硬件加速（SEC + kTLS + 动态直连）

> 日期：2026-12-31
> 更正（2027-01-01）：本文中“P1 为纯软件 kTLS”的表述不准确——`TlsTxDevice=0` 仅指未走 `tls_device` 网卡卸载；内核 `tls_sw` 的 `gcm(aes)` 经 CryptoAPI 选到 `gcm-aes-zx279133`（SEC 硬件）。以 `docs/当前能力与未来优化方向.md` 为准。
> 涉及仓库：`ztb666ai/concord`、`ztb666ai/PrismConcordRust`
> 目标平台：**仅 OpenWrt / ZWRT（aarch64 Linux + musl，中兴 ZX279133 / `/dev/zx279133-sec`）**；Android / Windows / macOS 不是目标平台，相关 CI job 已移除
> 目标设备：ZWRT 25.12-SNAPSHOT-261231-0833 / `zte/zx279132`（aarch64，398 MiB，内核 7.3.10，`/dev/zx279133-sec`）
> 约束：直接 commit 到 main（不走 PR）；构建/测试只在 GitHub Actions；**未修改任何 YAML / 订阅文件**

---

## 总览：P0 / P1 / P3 路径与仓库改动

| 路径 | 命中流量 / 节点类型 | 加速机制 | `ztb666ai/concord` 改动 | `ztb666ai/PrismConcordRust` 改动 | 开关与真机证据 |
|---|---|---|---|---|---|
| **P0** QUIC→SEC | 114 个 MASQUE，及 tuic / doq / doh3 / shadowquic | `concord_tls::provider()` 优先 AES-GCM 套件（P4），替换 TLS1.3 QUIC `Algorithm` 为 `SecPacketKey`，载荷经 `/dev/zx279133-sec` `IOC_SUBMIT_BATCH`；头部保护 AES-128-ECB 单块 r41 曾走 SEC（`ZX_SEC_ALG_AES_128_ECB=17`），但真机证实该 16 B 单块 ioctl 路径会拖垮 QUIC 握手，**r44 起 HP 默认软件 AES-128-ECB**（`PRISM_SEC_HP_HW=1` 可显式开启硬件诊断），载荷 GCM 仍硬件优先并带真机向量自检与分路径熔断 | 新增 `crates/sec`（`uapi`/`device`/`aead`/`quic`/`ktls`/`hp`）；改 `tls/src/{policy,sec_quic}.rs`、`proxy/src/shadowquic/jls.rs`（`70f4563`、`7923169`、`8d1361b`，及第二轮 `d732ada`、`6231054`、`dd6ce01`、`d728fda`、`46bc472`、`a4a6544`、`9726850`） | `core/upstream.lock` 升级到 `prism-v0.1.2`（`d73e04a`），`build-apk.yml` 缓存键同步；r40 内置该核心 | `PRISM_NO_HW_SEC=1` 全关；进程 fd 指向 `/dev/zx279133-sec`；3 次 MASQUE 延迟测试使 SEC `pd1_hw_fifo enq +131 / +91,903 B`、`active_sess=51/256`、`sw=0/0` |
| **P1** TCP TLS→kTLS | 6 个 HTTP，及 Vless / Trojan 等 TCP+TLS（AES-GCM 套件） | `RecordStream::new` 尝试 `SOL_TLS` `setsockopt`（`TCP_ULP="tls"`、`TLS_TX/RX`、AES-GCM 128/256），成功后写 5 字节头+明文 / 直读明文；TX 强制整记录写、拒绝部分写与 writev 合批，收到 KeyUpdate 时快速失败；失败回退用户态记录层 | 新增 `tls/src/ktls.rs`；改 `record/{keys,mod,send,recv}.rs`、`ciphers.rs`（`feabc12`、`e3a2bb7`、`eba5518`，及第二轮 `41a84fc`、`6787e62`） | `prism/patches/0011-concord-tuning.patch` 令 UCI `ktls_tx=1` 在 `core_type=concord` 时自动注入 `CONCORD_KTLS=1`（`40f92f9`）；文档 `1836bf1`/`e18bfab` | UCI `ktls_tx`（总开关）、`list concord_env` 可覆盖、`PRISM_NO_KTLS`；删掉手工 `concord_env` 后仍自动生效，`TlsTxSw/TlsRxSw` 0→35，`TlsDecryptError=0`，`TlsTxDevice=0`（软件 kTLS） |
| **P3** DIRECT→nft | DIRECT 出站的公网非 CN 流量 | 直连 `connect` 成功后单 worker 批量 `nft -f -` 写 `inet prism dynamic_direct_v4/v6`（LRU 4096、1800s 超时、每批 64），后续流量首跳绕过 TUN | `proxy/src/direct.rs` 调 `note(peer.ip())`；新增 `proxy/src/direct_offload.rs`（`70f4563`、`64fa79c` 过滤 link-local/ULA/IPv4-mapped 私网） | 复用 Prism 已有 `inet prism` 表与动态集合，无需新补丁 | `CONCORD_DYNAMIC_DIRECT=0` 或 `PRISM_NO_DIRECT_OFFLOAD=1` 关闭（亦随 `npu_offload=0`）；集合已建立，元素增长待补验 |
| **共性** 开关 / 构建 / 验收 | 全路径 | `sec_offload=0` 或 `npu_offload=0` 自动置 `PRISM_NO_HW_SEC=1` 并把 `ktls_tx` 归零；无 SEC 设备自动软件兜底 | `ci.yaml` 新增独立 `Run hardware acceleration tests`；fmt/clippy/doc/layers/fuzz 与硬件单测（HEAD `9726850`） | `README.md`、`docs/硬件加速利用评估.md` §7/§8、`ADR-0001` §9；`build-apk` run `52941466606` / `52946880132` 成功 | 所有改动直接 commit 到 main、未改 YAML/订阅；设备 `/tmp/concord.r39.bak` 可回滚；SEC `err` 已定位为 PD1 解密 GCM tag 校验失败（互联网非法/过期 QUIC 包），映射 `DecryptError` 丢弃，属预期 |

---

## 一、背景与范围

订阅节点类型统计：**114 个 MASQUE、6 个 HTTP**。按"只参考 YAML 节点类型"的要求，优先落地 P0/P1/P3，并让 Prism 侧 UCI 开关与 Concord 侧环境开关完全对齐：

| 编号 | 路径 | 对应节点 | 实现 |
|---|---|---|---|
| **P0** | QUIC 载荷 AES-GCM → ZX279133 SEC | 114 个 MASQUE（及 tuic / doq / doh3 / shadowquic） | `concord_tls::provider()` 替换 TLS1.3 QUIC `Algorithm` 为 `SecPacketKey` |
| **P1** | TCP TLS 记录层 → 内核 kTLS | 6 个 HTTP（及 Vless / Trojan 等 TCP+TLS） | rustls `RecordStream` 尝试 `SOL_TLS` `setsockopt`，成功则内核加解密 |
| **P3** | DIRECT 出站 IP → Prism nft 动态集合 | 直连规则 | 直连 `connect` 成功后写 `inet prism dynamic_direct_v4/v6`，首跳绕过 TUN |

---

## 二、仓库改动清单

### 2.1 `ztb666ai/concord`（HEAD `9726850`）

新增 `crates/sec/`（`concord-sec` crate，纳入 workspace）：
- `src/uapi.rs`、`src/device.rs`：从 `PrismConcordRust/sec/src/` 迁入 SEC UAPI、arena mmap 与 `IOC_SUBMIT_BATCH`（`INIT_ARENA`、`ZxOp`、`AAD_OFF=0`、`DATA_OFF=64`、`MIN_HW_BYTES=128`、256 会话槽）
- `src/aead.rs`：`SoftAead` / `SecAead` / `AeadCipher`，硬件优先、无设备自动软件兜底，`Drop` 释放会话
- `src/quic.rs`：`nonce_for()` 与 `PacketCipher`（TLS1.3 nonce = 静态 IV XOR seq）
- `src/ktls.rs`：`TrafficKey`、`crypto_info()`、`enable()`（`SOL_TLS=282`、`TCP_ULP=31`、`TLS_TX=1/TLS_RX=2`、`TLS_CIPHER_AES_GCM_128/256`）

改造现有 crate：
- `crates/tls/src/sec_quic.rs`：`wrap_provider()` 仅替换 AES-GCM TLS1.3 suite 的 `quic::Algorithm`，`packet_key()` 在 `concord_sec::available()` 时返回 `SecPacketKey`
- `crates/tls/src/policy.rs`：`provider()` 统一经 `wrap_provider(rustls_aws_lc::default_provider())`
- `crates/tls/src/ktls.rs` 与 `crates/tls/src/record/{keys,mod,send,recv}.rs`、`src/ciphers.rs`：`Material` 从 `ExtractedSecrets` 取 AES-GCM 密钥与序号；`RecordStream::new` 尝试 `enable_ktls`，成功后写 5 字节头+明文 / 直读明文，失败回退用户态
- `crates/proxy/src/direct.rs` + `src/direct_offload.rs`：直连成功后 `note(peer.ip())`，单 worker 批量 `nft -f -` 写 `add element inet prism {dynamic_direct_v4|_v6} { <ip> timeout 1800s }`；LRU 4096、25 min 去重续期、每批 64；仅公网单播非 CN 保留地址入集合
- `crates/proxy/src/shadowquic/jls.rs`：改用 `(*concord_tls::provider()).clone()`
- `.github/workflows/ci.yaml`：新增独立 `Run hardware acceleration tests`（`cargo test --locked -p concord-sec -p concord-tls -p concord-proxy`）

关键提交：
`70f4563`（P0 + P3）、`feabc12`（P1）、`e3a2bb7`（开关对齐）、`7923169` / `4584849` / `eba5518` / `9cd8a12` / `ecd9c3d` / `8d1361b` / `00e714d` / `5e6daa0` / `6f3b254` / `64fa79c` / `0bdd63e`（fmt/clippy/doc/layers/fuzz/lock/单测修复）。

第二轮优化与正确性修复（HEAD `9726850`）：
- `d732ada` + `6231054`（P4）：`tls/src/policy.rs` 新增 `prefer_aes_gcm()`，把 TLS1.3 `TLS_AES_128/256_GCM` 与 TLS1.2 ECDHE AES-GCM 套件稳定排到 ChaCha20 / CBC 之前且不删套件，保证 P0/P1 不会因协商到 ChaCha20 而静默落空；新增单测。
- `41a84fc` + `6787e62`（kTLS 正确性）：`tls/src/record/send.rs` 抽出 `drain_records()`，kTLS 模式每次只写一条完整记录，拒绝部分写与 writev 合批（内核 kTLS TX 不能从记录中间续写）；`answer_key_update` 在 kTLS 下快速失败而非静默忽略，避免对端换密钥后 RX 失效；用户态合批路径与 3 个新单测保持不变。
- `dd6ce01` → `d728fda` → `46bc472` → `a4a6544` → `9726850`（QUIC HP 硬件化）：新增 `concord-sec::hp::SecHp`（`ZX_SEC_ALG_AES_128_ECB=17`，16 B sample / 0 IV / 0 tag，符合驱动 skcipher `tag_len=0,aad_len=0,16 B 对齐` 约束），`SecAlgorithm::header_protection_key` 在设备可用时返回 `SecHpKey`，否则回退内层 aws-lc-rs；新增 FIPS-197 向量单测；同步 `crates/sec/Cargo.toml` 的 `aes` 依赖与 `Cargo.lock` / `fuzz/Cargo.lock`。64 包合批暂缓：rustls `PacketKey` 为逐包 API，低负载下后台合批线程的同步开销大于收益。

### 2.2 上游同步与合并后门禁修复（fork main HEAD `df29cc11`）

- `5089e2cc` 合并上游 `concord-net/concord` 的 7 个新提交：`818fa055` socks5 close-all 后不再回 connected、`be7821a7` Windows 拒绝经过普通文件的路径、`e47edaa7` netstack 关闭连接测试（修掉 2 个 `link did not settle` 基线用例）、`73720715` Android arm64 库体积预算 55 MB、`0140eccb` `.agents` 文档精简、`9f42c6c2` xtask 私有名单只读 git-ignored 列表、`c6d556a1` ShadowTLS v2 测试不再发 session ticket。合并时保留 fork 的 OpenWrt-only `ci.yaml`（`git checkout --ours`）。
- 合并带入了上游新增的 xtask 门禁（每个 workspace member 继承 workspace lints、`allow` 必须带 `reason`、crate 任务必须走 `Tasks`、所有数字常量需有 tunables/wire 依据）：`c86426ce` / `5a214003` / `df29cc11` 让 `concord-sec` 继承 workspace lints，并为 `device.rs` / `ktls.rs` / `uapi.rs` / `aead.rs` 的 `allow(unsafe_code)`、`allow(dead_code)`、`allow(clippy::disallowed_methods)` 补 `reason`，`xtask/src/unsafe_policy.rs` 的 `ALLOWED` 加入 `crates/sec/`；`41d86d7a` 把 `direct_offload` worker 改为 `Tasks::spawn_to_end`（`note(ip, &self.tasks)`）；`0f4f6742` 新增 `.agents/reference-choices/tunables/sec.md` 并补 `proxy.md` 的 `direct_offload` 5 项与 `wire.md` 的 `sec::uapi::*` / `sec::ktls::*` / `tls::sec_quic::*`。
- 测试稳定性：`e5b926a4` 让 `udp_round_trip` 的 `udp_expect` 在 10 s 内忽略与期望回显不符的杂包，超时报错带上杂包来源、长度与首个差异字节（25 次 debug 循环未复现原始串包，根因未确证，属测试侧加固）；`a3586632` 让 mesh 测试 `ClaimRig` 先 `push` 桥再 `shows(CLAIMED_NETMAP)`，修掉 `bring_stack_up` 读到空 `bridges` 的竞态。
- 同步本身不改硬件路径与环境开关；随后用 `build-prism` run `52991409117` 重新构建核心 `prism-v0.1.3`（commit `df29cc11`；`concord-linux-arm64.gz` 22,149,909 B，sha256 `dc5ffb5d…9872`，解压 44,470,168 B），`core/upstream.lock [asset.stage2]` 升级到该版本，`build-apk` run `52993565232` 产出 `luci-app-prism-2.0.0-r41.apk`（Release `v2.0.0-r41-concord`）。

### 2.3 `ztb666ai/PrismConcordRust`（HEAD `e18bfab`）

| 提交 | 内容 |
|---|---|
| `23371ff` … `ca76ee9` | `docs/硬件加速利用评估.md` 与 `README.md` 同步 P0/P1/P3、开关与 CI 状态 |
| `d73e04a` | `core/upstream.lock [asset.stage2]` 升级到 `ztb666ai/concord prism-v0.1.2`（`concord-linux-arm64.gz` 22,148,786 B，sha256 `27ebb25b…31409e`），同步 `build-apk.yml` 缓存键与 `ADR-0001` 第九节 |
| `40f92f9` | `prism/patches/0011-concord-tuning.patch`：`init.d/prism` 在 `core_type=concord` 且 `ktls_tx=1` 时自动 `procd_append_param env CONCORD_KTLS=1`（置于 `concord_env` 透传前，允许 UCI 覆盖） |
| `1836bf1` / `e18bfab` | 更新 `README.md` 与评估文档 §8，记录 r40 真机验收数据与 `ktls_tx` 联动 |
| `34d2ee7` | `core/upstream.lock [asset.stage2]` 升级到 `prism-v0.1.3`（`dc5ffb5d…9872`），`build-apk.yml` 缓存键改为 `concord-stage2-dc5ffb5d`、包版本升到 `2.0.0-r41` 并更新 Release 说明，新增 `CHANGELOG.md` |

---

## 三、开关与回退

| 开关 | 作用 |
|---|---|
| UCI `option ktls_tx '1'`（默认 1） | Go 核：不设 `PRISM_NO_KTLS`；**Concord 核：自动注入 `CONCORD_KTLS=1`**（`40f92f9` 起） |
| UCI `option sec_offload` / `npu_offload` | 任一为 0 时自动置 `PRISM_NO_HW_SEC=1` 并把 `ktls_tx` 归零 |
| UCI `list concord_env 'CONCORD_KTLS=0'` | 单独覆盖 Rust 核 kTLS（不影响 Go 核） |
| `PRISM_NO_HW_SEC=1` | QUIC 回落 aws-lc-rs，P3 停止写 nft |
| `CONCORD_DYNAMIC_DIRECT=0` | 单独关闭 P3 |
| `PRISM_NO_DIRECT_OFFLOAD=1` | 关闭 P3（由 `npu_offload=0` 自动设置） |

无 `/dev/zx279133-sec` 的设备（CI / 桌面 / 非 ZX279133）自动软件兜底；kTLS 在非 AES-GCM 套件、非裸 TCP、握手有 leftover/early data、`setsockopt` 失败时回落用户态记录层。

回退方式：设备 `/tmp/concord.r39.bak` 保留旧核心（md5 `3b70d51b…`）；`core/upstream.lock` 指回 `v0.1.1` 后重跑 `build-apk` 即可恢复旧包。

---

## 四、构建与真机验收

### 4.1 CI 产物
- `ztb666ai/concord` run `52939282697`：`prism-v0.1.2`，核心解压后 44,470,168 B，sha256 `e40cfa4f…0b57e`
- `ztb666ai/PrismConcordRust` run `52941466606`（r40 首包）与 `52946880132`（`ktls_tx` 联动后）均成功，产物 `luci-app-prism-2.0.0-r40.apk`（约 24.6 MB）与 `luci-app-prism-full.tar.gz`
- `concord` 第二轮优化 run `52957174511`（HEAD `9726850`）：Lint / Release build / Interop / Vendored crates 全绿；`concord-sec` 18 项、`concord-tls` 393 项单测全过（含 P4 套件偏好、kTLS 整记录写 / 部分写拒绝、HP FIPS-197 向量）
- 上游同步后的 `concord` main HEAD `df29cc11`：PR #2 run `52979191392` 与 main push run `52985707998` 的 Lint / Test / Release build / Vendored crates / Interop 5 个 job 全绿；Test 内的硬件加速测试、完整 workspace 单测、无默认 feature 测试、TUN root 测试、kernel-peer TCP 测试全部通过（netstack 2 个 `link did not settle` 基线用例已由上游 `e47edaa7` 修复）
- `concord` `build-prism` run `52991409117`（main `df29cc11`）：重新构建静态 musl 核心并发布 `prism-v0.1.3`（`concord-linux-arm64.gz` 22,149,909 B，sha256 `dc5ffb5d…9872`，解压 44,470,168 B）
- `PrismConcordRust` `build-apk` run `52993535760`（push）与 `52993565232`（workflow_dispatch）：产出并发布 `v2.0.0-r41-concord` — `luci-app-prism-2.0.0-r41.apk`（24,634,197 B）与 `luci-app-prism-full.tar.gz`（24,711,201 B），apk 自检通过（内置核心 `prism-v0.1.3`）
- 基线 `359684e` 遗留红项：netstack 2 个 `link did not settle`（`crates/netstack/src/tests.rs:450`）已随上游 `e47edaa7` 修复；Android×3 `runs_as_root`、Windows clippy `lan_prefixes` 属非目标平台，不再纳入验收口径（本软件仅面向 OpenWrt / aarch64 Linux）

### 4.2 真机结果
- 升级 `luci-app-prism` r39 → r40，核心与 `prism-v0.1.2` 逐字节一致，API `/version` = `v0.1.2`，`/etc/config/prism` 无变更
- **P0 硬件实证**：`/proc/<pid>/fd` 出现 `/dev/zx279133-sec`（r39 为 0）；`/sys/kernel/debug/zx279133-ipsec/stats` 显示 `open_fds=1 active_sess=51/256 sw=0/0`。切 `MSProxy=AUTO`（仅运行时选择器，未改 YAML）后 3 次 MASQUE 延迟测试（42/49/52 ms），`pd1_hw_fifo` `enq +131`、`cmp +131`、`bytes +91,903`，无新增解密错误
- **P1 kTLS 实证**：`CONCORD_KTLS=1` 下 `/proc/net/tls_stat` 的 `TlsTxSw`/`TlsRxSw` 由 0 → 35，`TlsDecryptError=0`，`TlsTxDevice=0`（内核软件 kTLS，尚未启用设备卸载）
- **联动闭环**：装机新 APK 并删除手工 `concord_env` 后，仅靠 `ktls_tx=1` 即自动获得 `CONCORD_KTLS=1`
- **稳定性**：核心 State S、CPU 0%、VmRSS 约 31 MiB、5 线程；TUN / FW4 / NPU ZFP4 TUN v2 均正常
- r41（内置 `prism-v0.1.3`，含 P4/kTLS 整记录写/HP 硬件化/上游同步）已发布 `v2.0.0-r41-concord`；r42（`v2.0.0-r42-concord`，核心不变）修复「打开控制面板」空白页并已装机重启，真机运行 `Concord 0.1.3`；以上硬件真机数据仍来自 r40 / `prism-v0.1.2`；r43（核心 `prism-v0.1.4`）修复 DIRECT 动态直连学习（P3），真机已验证 `dynamic_direct_v4/v6` 生效；r44（核心 `prism-v0.1.5`，`dd5a401`）修复 MASQUE / QUIC 系全部握手超时：真机全量对拍（每次 HP 掩码与软件逐字节比对）证明硬件 ECB 算法正确但 HP 走 SEC 同步 ioctl 仍致 504 Timeout，故 HP 默认软件 AES-128-ECB、P0 GCM/kTLS/DIRECT 保持硬件优先，MASQUE 10/10 + IPv6 8/8 节点已恢复（144–170 ms 为主）；r44 APK 已装机，并完成 P4 抓包 / kTLS 握手实证：49 个 `client-fingerprint: chrome` 的 Vless 走 BoringSSL，绕过 P4 与 kTLS，无指纹 rustls 节点则 kTLS 命中（`TlsTxSw/RxSw +8`、零错误），详见 `docs/当前能力与未来优化方向.md`；kTLS 大记录吞吐压测仍待把规则指向无指纹节点后补做

---

## 五、已知限制与后续

1. kTLS 当前走软件路径（`TlsTxDevice=0`）；整记录写与 KeyUpdate 快速失败已修复，但 `close_notify` 语义、大文件上下行压测与内核 `CONFIG_TLS_DEVICE` / `tls_device` 注册能力仍待验证。
2. P0 头部保护自 r44 起默认软件 AES-128-ECB（硬件实现保留，`PRISM_SEC_HP_HW=1` 诊断开启）；`IOC_SUBMIT_BATCH` 64 包合批与 `MIN_HW_BYTES=128` 阈值尚未启用，需结合真实吞吐与 CPU 占用再评估。
3. P3 只写 nft 集合；`dynamic_direct_v4/v6` 元素增长、`PRISM_NO_HW_SEC=1` 与 kTLS 开/关的吞吐 A/B 待补；首包 NPU 卸载（`0x0e DirectBatch`）未联动。
4. SEC `pd1_hw_fifo` 的 `err` 计数缓增（9→16→23）已定位：驱动 `257-crypto-zx279133-ipsec.patch` 中 `err` 即 `pd1_errors`，仅在 `zx_pd1_complete_one_locked` 收到 `hw_err != 0` 时递增；`zx_decode_pd_status` 将 ICV 校验失败记为 `-EBADMSG`，加密方向会归零，因此主要是解密方向 GCM tag 校验失败（公网非法/过期 QUIC 包），`concord-sec` 映射为 `DecryptError` 丢弃。实测后续 +30 ops 与 63 次 kTLS 握手期间 `err` 未增长，属预期行为，无需修复。
5. CI 回归闸门（`c39bd0c` 已精简，`df29cc11` 全绿）：目标平台仅 OpenWrt / ZWRT（aarch64 Linux + musl），已移除 Android / Windows / macOS job 与 NDK action，`build-prism.yml` 在每次 PR / main push 构建 `aarch64-unknown-linux-musl`；netstack 2 个 `link did not settle` 基线用例已由上游 `e47edaa7` 修复，`Test` job 全绿。
6. Interop `mieru-udp-hint` 偶发串包：`udp_round_trip` 现会跳过非期望回显的杂包，并在超时中报出杂包来源与长度；25 次 debug 循环未复现，根因未确证（怀疑 mieru 客户端在多会话/端口复用时把另一会话数据送到 `mieru-udp-hidden` 监听）。若再次出现，超时报错里的 `from` / 长度可直接定位。
