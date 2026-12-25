# Jig agent contract

## 家族入口

- 使用 `D:/ZCode/skills/tlai-product/SKILL.md` 定位当前任务规则（macOS/Linux 为 `~/Sync/ZCode/skills/tlai-product/`）。设计/UI 任务同时读该技能的 `references/design-standard.md` 与仓内 `design/`。产品方向与商业化资格查 `turlamai.github.io` 的 `PORTFOLIO.md`。

## 这是什么

Jig is an agent-native workbench over the vendor IDEs' debug services: one operation table to build, flash, attach to and inspect a target through the toolchains you already have (CCS first). Desktop app on Windows, macOS and Linux; the same operations are a CLI and an MCP server. Read `docs/PRODUCT.md` first.

Start with `raco glaze inspect --json`; run `raco glaze schema check --json` before merging an API change.

| 入口 | 技术栈 | 目录 | 状态 |
|---|---|---|---|
| 桌面（Windows / macOS arm64 / Linux） | Glaze 线 + 原生 WebView 宿主 | `main.rkt`、`public/` | 可用（多工具链工作台，原型轮待做） |
| agent 入口（CLI） | Keel 操作表 + `keel/cli` | `app/cli.rkt` | 可用（23 个操作） |
| agent 入口（MCP） | 同一张操作表 + `mcp-stdio` | `app/mcp.rkt` | 可用 |

核心用例在 `shared/engine/ops.rkt` 的操作表上，CLI 与 MCP 都只是它的适配层；新增 agent 能力先加进操作表。

## 实现路由（agent 按任务读真源）

- 产品定位、分期、待实测项 = `docs/PRODUCT.md`；厂商工具主机支持事实表 = `docs/TOOLCHAIN-HOSTS.md`。
- 引擎 = `shared/engine/`：`ops.rkt` 操作表、`ccs.rkt` / `iar.rkt` / `keil.rkt` 适配器、`discover.rkt` 工具发现、`process.rkt` 子进程、`main.rkt` Glaze 路由（API 契约 `glaze-schema.json`）、`updater.rkt` 更新引擎。
- 文案中英同源：`shared/i18n/{en,zh}.rkt`，键位稳定，`verify.rkt` 校验两表键集合相等。
- 界面：`public/`，token 真源 `design/prototype/shared.css`（`public/shared.css` 是逐字副本，CI diff 校验）；设计决策记 `design/DESIGN.md`。

## 完成门禁

```sh
raco test tests/engine.rkt tests/operations-test.rkt main.rkt shared/engine/main.rkt shared/engine/updater-test.rkt
raco glaze schema check --json
raco make main.rkt verify.rkt app/cli.rkt app/mcp.rkt
racket verify.rkt
bash scripts/check-release-version.sh
```

单元测试只对着假进程和假服务跑，CI 机器上没有厂商工具。厂商工具的真实证据来自装了它们的机器：`racket scripts/real-tools.rkt [工程.ewp]`（有 CCS 开着就查调试服务，有 IAR 就真实编译并尝试下载，没装的报 SKIP）。改了适配器就在 Windows 开发机上跑一次，把结果写进 PR。

## 本仓不变式

- 操作表是唯一 agent 面：CLI 与 MCP 从它生成，不写第三个入口。
- 运行记录：改变目标或工程的运行（编译、烧录、调试会话、读内存）写入 `history.rkt` 的记录；状态与列表类调用不记。
- 失败有据：操作失败时把厂商工具的真实输出（IDE 日志行、dslite 输出）放进错误的 `detail`，不以“超时”代替原因。
- 主机支持按事实表声明（`discover.rkt` 的 `platforms`），未在目标系统实测的能力不写进支持矩阵。
- 单元测试不碰真实探针与板子：CCS 服务用假 HTTP 注入，子进程用 `current-run-process` 注入。
- 仓库与文档不含公司/项目信息。

## 当前决策与发版

- 当前有效决策：https://github.com/turlamai-labs/jig/issues/1
- 发版：`release.yml`，tag `v*` 触发；更新签名私钥在 secret `UPDATE_ED25519_PRIVATE_KEY_B64`，公钥嵌在 `shared/engine/updater.rkt`（key id `jig-2026-12`）；缺密钥或配对失败即拒绝发版。
- 发版前置门禁（首个 tag 前销）：三平台实装冒烟（图标 `assets/icon-512.png` 已有，`.ico`/`.icns` 由 `release.yml` 从它生成）。
- 公共文档英文默认，中文路径 `*.zh-CN.md` 对等。
