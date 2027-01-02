# prism 补丁（M1：让 prism 支持 concord 内核）

## 基线

- 上游：`fxfall/ZWRT` 分支 `master`，目录 `package/fxfall/luci-app-prism`
- 包版本：`Makefile` 里 `PKG_VERSION:=2.0.0`（2027-01-01 三次重新基线：上游演进至 64c064e5，15 个补丁全部用顺序重放器重新生成，`git apply --directory` 全量验证通过；上游 master 不含 concord 支持，全部 concord 改动由本补丁栈提供）
- 生成方式：在基线副本上逐处修改后 `git diff` 产出，已用 `git apply --check` 与 `dash -n` 双重校验

上游改版后 `PKG_RELEASE` 若变化，本组补丁需要重新基线（尤其 `prism-ctl` 的上下文行）。

## 应用

在 ZWRT 仓库根目录：

```sh
for p in PrismConcordRust/prism/patches/*.patch; do
    git apply --directory=package/fxfall/luci-app-prism "$p" || exit 1
done
```

或在 `package/fxfall/luci-app-prism` 目录内：

```sh
git apply /path/to/0001-*.patch   # 逐个应用，顺序即 series 顺序
```

> PowerShell 不会展开 `*.patch`，需 `Get-ChildItem ... | ForEach-Object { git apply ... }`。

## 每个补丁做了什么

| # | 文件 | 改动 |
|---|---|---|
| 0001 | `root/etc/config/prism` | 新增 `concord_core_path`、`concord_github_repo` |
| 0002 | `prism-ctl` | `core_type` 归一化；concord 的 path/profile/订阅选择（复用 mihomo 的 YAML）；`resolve_core_bin` / `resolve_core_bin_for_type` 增加 concord；**concord 探测先于 `-v`**（`concord -v` 会进入宿主模式阻塞在 stdin）；`-t -c --home` 配置自检；诊断页后端：`resolve_target_core_context` 的 concord 槽位、`status` 的 `concord_*` 字段、下载资产前缀 |
| 0003 | `init.d/prism` | 归一化；`prism_core_pids` 增加 `run -d …/concord -c …` 模式；跳过 `GOMEMLIMIT/GOGC`；日志 |
| 0004 | `prism-run` | concord 启动分支：独立 home `$RUNTIME_DIR/concord`，面板 `cp -a` 成真实目录 + 生成 `config.js`（concord 的 `external-ui` 拒绝符号链接），复制 geodata/ruleset 到 home |
| 0005 | `view/prism/service.js` | 内核下拉新增 concord；状态标签映射 |
| 0006 | `view/prism/diag.js` | 诊断页原生支持：目标下拉加 concord、二进制状态多一行、上传后自动切目标、仓库/版本映射 |
| 0007 | `prism-ctl` | DNS 默认值改成国内可达的解析器（`223.5.5.5` / `119.29.29.29` / `https://223.5.5.5/dns-query`） |
| 0008 | `root/etc/config/prism`、`view/prism/service.js` | 默认转发引擎改为 Concord；核心日志级别默认「仅错误」 |
| 0009 | `prism-ctl`、`luci.prism`、`view/prism/diag.js` | 面板更新改为后台任务 + 状态轮询，避免同步 RPC 超时 |
| 0010 | `src/prism-mem.c` | 兼容 ZX279132 独立 nnp 驱动的 TUN V2 ioctl magic `'V'`：上游 r28 已把 `/dev/nnp` 作为首选节点但只发 magic `'N'`，这里在 `ENOTTY` 时自动换 `'V'` 重试并记住结果 |
| 0011 | `root/etc/config/prism`、`init.d/prism` | `concord_github_repo` 默认指向 `ztb666ai/concord`（诊断页可直接下载自建核心）；concord 启动时放宽 `nf_conntrack_udp_timeout` 30→120s、`_stream` 120→300s；新增 uci list `concord_env` 透传为进程环境变量（调 jemalloc/rayon） |
| 0012 | `prism-ctl`、`prism-run`、`config` | 恢复 concord 配置校验：`concord -t -c <file>` 在 0.1.1 上可用（输出 `{"warnings":[]}` / `{"error":...}`），之前误判为「没有 -t」；版本探测改用 `--version`（输出 `0.1.1`）；`verify_and_stage_core_elf` 增加 concord 与其他内核的互装检测；新增 `concord_memory_limit`（MiB）经 `run --memory-limit` 打开内核内存看门狗 |
| 0013 | `prism-run`、`prism-ctl` | 面板目录改成原子替换：先完整复制到同文件系统临时目录并写好 `config.js`，再 `mv` 换入（失败自动回滚）；避免原地 `rm -rf`+`cp` 期间旧内核仍服务而返回只剩 `config.js` 的目录列表页（会被浏览器缓存） |
| 0014 | `prism/api.js`、`view/prism/service.js` | 「打开控制面板」在 Concord 且无访问密钥时直接打开 `http://<host>:<port>/ui/`（后端由 `config.js` 注入，不依赖查询串，避开已缓存的坏 URL）；有密钥时保留 `?hostname&port&secret` 自动登录 |
| 0015 | `prism-ctl` | concord 不支持 `external-ui-url`（启动报 WARNING 并忽略），改为只对 mihomo 系核心写该键；concord 配置里不再出现无效键 |
| 0016 | `prism-ctl`、`service.js`、`prism-json.uc` | 新增第三个数据面模式 `tproxy`（TProxy 全协议：TCP + UDP 均经内核 TPROXY，跳过 TUN 接口与 NPU TUN 分流）。`ztb666ai/concord` 的 `tproxy-port` 已同时支持 TCP 与 UDP（`crates/inbound/src/tproxy_udp.rs`），无需改核心；参照 `user-7392/nikki-concord` 的 `hijack.ut` 补足 `th dport/sport != 53` notrack、`socket transparent 1`、`iifname lo` 回环规则与 ICMP-only TUN 回落，NPU TUN bypass_ports 设 `tcp:1-65535,udp:1-65535`，`nft -c` 失败自动回落 `tun` |

## 关键设计点

**为什么 concord 的探测必须先于 `-v`**：Concord 的 `-v`/`-h` 不是帮助开关——顶层只认 `--version`、`-t`、`run`，其余（包括 `-v`/`-h`）都会被当成宿主进程名进入 embedded 模式并阻塞在 stdin 上读 token。若沿用 `"$bin" -v`，prism 的状态页、上传校验会直接卡死。因此探测顺序是：`concord --version`（输出 `0.1.1`）→ `concord run -h`（打印 `Usage: concord run …` 后立即退出）；配置校验用 `concord -t -c <file>`。

**为什么用独立 home**：Concord 会把 profile 复制到 `<home>/config.yaml` 并独占它。与 mihomo 共用 `/var/run/prism` 会互相覆盖 `cache.db`、`providers/`。另外 concord 会拒绝位于 home 之外的路径（包括符号链接），所以面板与 geodata/ruleset 都以真实文件复制进 home。

## 已知限制

1. GitHub 自动下载对 Concord **官方** release 不兼容：其资产名为 `concord-v0.1.1.3-aarch64-unknown-linux-musl`（无 `.gz`，也不含 `linux-arm64`），而 `pick_arm64_asset_url()` 只匹配 `linux-arm64…gz`。两个办法：直接上传二进制（诊断页「上传核心」走 `installCore … 'auto'`，已能识别 concord），或自建 release 并用 `concord-linux-arm64.gz` 命名——此时 0006 里加的 `concord` 前缀分支即可命中。
2. `concord_github_repo` 默认是 `ztb666ai/concord`（自建 release `prism-v0.1.1` 提供 `concord-linux-arm64.gz`，命名命中 `pick_arm64_asset_url()`）。若改成别的仓库又没有匹配资产，下载会明确报错。
3. `core_version` 现在显示 `Concord 0.1.1`（来自 `concord --version`）；只有 `--version` 也缺失的旧构建才会退化成 `Concord (unknown version)`。