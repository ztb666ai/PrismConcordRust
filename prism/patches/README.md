# prism 补丁（M1：让 prism 支持 concord 内核）

## 基线

- 上游：`fxfall/ZWRT` 分支 `next`，目录 `package/fxfall/luci-app-prism`
- 包版本：`Makefile` 里 `PKG_VERSION:=2.0.0`、`PKG_RELEASE:=28`（2026-12-31 重新对齐：10 个补丁在 r28 上逐个 `git apply` 全通过）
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
| 0004 | `prism-run` | concord 启动分支：独立 home `$RUNTIME_DIR/concord` + 面板软链（`external-ui` 只接受 home 内路径） |
| 0005 | `view/prism/service.js` | 内核下拉新增 concord；状态标签映射 |
| 0006 | `view/prism/diag.js` | 诊断页原生支持：目标下拉加 concord、二进制状态多一行、上传后自动切目标、仓库/版本映射 |
| 0008 | `root/etc/config/prism`、`view/prism/service.js` | 默认转发引擎改为 Concord；核心日志级别默认「仅错误」 |
| 0009 | `prism-ctl`、`luci.prism`、`view/prism/diag.js` | 面板更新改为后台任务 + 状态轮询，避免同步 RPC 超时 |
| 0010 | `src/prism-mem.c` | 兼容 ZX279132 独立 nnp 驱动的 TUN V2 ioctl magic `'V'`：上游 r28 已把 `/dev/nnp` 作为首选节点但只发 magic `'N'`，这里在 `ENOTTY` 时自动换 `'V'` 重试并记住结果 |
| 0011 | `root/etc/config/prism`、`init.d/prism` | `concord_github_repo` 默认指向 `ztb666ai/concord`（诊断页可直接下载自建核心）；concord 启动时放宽 `nf_conntrack_udp_timeout` 30→120s、`_stream` 120→300s；新增 uci list `concord_env` 透传为进程环境变量（调 jemalloc/rayon） |

## 关键设计点

**为什么 concord 的探测必须先于 `-v`**：Concord 没有 `-v`/`version` 子命令，`concord -v` 会被当成"宿主进程名"进入 embedded 模式并阻塞在 stdin 上读 token。若沿用手臂 `"$bin" -v`，prism 的状态页、上传校验会直接卡死。因此统一改为 `concord run -h`（打印 `Usage: concord …` 后立即退出）。

**为什么用独立 home**：Concord 会把 profile 复制到 `<home>/config.yaml` 并独占它。与 mihomo 共用 `/var/run/prism` 会互相覆盖 `cache.db`、`providers/`。独立 home 下再软链 `ui`，才能让 `external-ui: ui` 生效。

## 已知限制

1. GitHub 自动下载对 Concord **官方** release 不兼容：其资产名为 `concord-v0.1.1.3-aarch64-unknown-linux-musl`（无 `.gz`，也不含 `linux-arm64`），而 `pick_arm64_asset_url()` 只匹配 `linux-arm64…gz`。两个办法：直接上传二进制（诊断页「上传核心」走 `installCore … 'auto'`，已能识别 concord），或自建 release 并用 `concord-linux-arm64.gz` 命名——此时 0006 里加的 `concord` 前缀分支即可命中。
2. `concord_github_repo` 默认为空：若留空又点「下载核心」，会因仓库标识非法而失败，属预期行为（避免误拉不明产物）。要用下载功能必须先填仓库。
3. `core_version` 在状态页显示为 `Concord (no version command)`；自建内核时建议补一个 `--version`。