# Jig agent contract

## 家族入口

- 使用 `D:/ZCode/skills/tlai-product/SKILL.md` 定位当前任务规则（macOS/Linux 为 `~/Sync/ZCode/skills/tlai-product/`）。设计/UI 任务同时读该技能的 `references/design-standard.md` 与仓内 `design/`。产品方向与商业化资格查 `turlamai.github.io` 的 `PORTFOLIO.md`。

## 这是什么

Jig is the environment layer of an embedded ADE: the bench between a person's own agent (Claude Code, Codex, …) and a live target. Three objects are first-class — board, session, evidence; every action returns a `verdict` and a stable `reason` instead of a wall of vendor text. Jig is not an agent and not an editor. Desktop app on Windows, macOS and Linux; the same session contract is a CLI and an MCP server. Read `docs/PRODUCT.md` first, then `docs/ADE.md`.

Start with `raco glaze inspect --json`; run `raco glaze schema check --json` before merging an API change.

| 入口 | 技术栈 | 目录 | 状态 |
|---|---|---|---|
| 桌面（Windows / macOS arm64 / Linux） | Glaze 线 + 原生 WebView 宿主 | `main.rkt`、`public/` | 可用（三栏台面：板 / 时间轴 / Agent） |
| agent 入口（CLI） | Keel 操作表 + `keel/cli` | `app/cli.rkt` | 可用（68 个操作） |
| agent 入口（MCP） | 同一张操作表 + `mcp-stdio` | `app/mcp.rkt` | 可用 |

核心用例在 `shared/engine/ops.rkt` 的操作表上，CLI 与 MCP 都只是它的适配层；新增 agent 能力先加进操作表，按 `verdict`/`reason` 契约返回。

## 实现路由（agent 按任务读真源）

- 产品定位、分期、不做的事 = `docs/PRODUCT.md`；为什么“给 agent 一张工具表”会失败、三个对象与契约 = `docs/ADE.md`；厂商工具主机支持事实表 = `docs/TOOLCHAIN-HOSTS.md`。
- 引擎 = `shared/engine/`：`ops.rkt` 操作表、`ccs.rkt` / `iar.rkt` / `keil.rkt` 适配器、`discover.rkt` 工具发现、`serial.rkt` 串口读取、`store.rkt` 原子写入、`process.rkt` 子进程、`main.rkt` Glaze 路由（API 契约 `glaze-schema.json`）、`updater.rkt` 更新引擎。
- 文案中英同源：`shared/i18n/{en,zh}.rkt`，键位稳定，`verify.rkt` 校验两表键集合相等。
- 界面：`public/`，token 真源 `design/prototype/shared.css`（`public/shared.css` 是逐字副本，CI diff 校验）；设计决策记 `design/DESIGN.md`。

## 完成门禁

```sh
raco test tests/engine.rkt tests/operations-test.rkt tests/bench-test.rkt main.rkt shared/engine/main.rkt shared/engine/updater-test.rkt
raco glaze schema check --json
raco make main.rkt verify.rkt app/cli.rkt app/mcp.rkt
racket verify.rkt
bash scripts/check-release-version.sh
```

`tests/bench-test.rkt` 盖的是三个一等对象：板子的租约与占用、会话档案的写入与回读、判定的三态与原因键，全部在临时数据目录里跑，不碰本机档案。`tests/operations-test.rkt` 的串口段用一个临时抓包文件当 UART（第一次读到的内容、`since` 续读、续读到空为 `unknown`），端口读取用假进程注入、端口清单用 `current-port-list` 注入（Linux CI 上也有这条路径），不开真串口；另有一段验 `serial_tail board=<id>` 取自板子的串口字段、无串口报 `err-arg`、未知板子报 `board-unknown`。`verify.rkt` 的 bench 门自己走一遍「加板 → 开会话 → 一个 ok 动作、一个经 `session_act` 的失败动作、一个直接调操作表的失败动作 → 带锚点的结论 → 关会话 → 第二人签字封存（此后写不进）→ 脱离板子回读 → 与第二次运行对齐 diff」，跑完把临时板子删掉。

`tests/store-test.rkt` 盖的是落盘那一层：写入原子（同目录临时文件再 rename）、不留临时残骸、非 ASCII 原样回来、目录不存在时自己建；boards / sessions / evidence / `_focus` 都走这一条路。

单元测试只对着假进程和假服务跑，CI 机器上没有厂商工具。厂商工具的真实证据来自装了它们的机器：`racket scripts/real-tools.rkt [工程.ewp]`（有 CCS 开着就查调试服务，有 IAR 就真实编译并尝试下载，没装的报 SKIP）。改了适配器就在 Windows 开发机上跑一次，把结果写进 PR。

## 本仓不变式

- 操作表是唯一 agent 面：CLI 与 MCP 从它生成，不写第三个入口。
- 结论要有锚点：界面上的每一句判断指向它依据的 evidence id；没有锚点时给 `unknown` 和“什么能定它”。
- 三态判定：动作返回 `verdict`（`ok` / `fail` / `unknown`）与稳定 `reason` 键；不从厂商输出文本里猜成败，`reason` 词表入仓并被测试。
- 板是稀缺资源：一次会话独占一块板，占用带持有者与租约；会话结束、进程死掉都要能释放。
- 会话留档：一次会话写成一个可读档案（动作、判定、证据、耗时），可回放、可 diff；这是产品而不是调试日志。
- 档案由环境写：聚焦的那次会话接住工具链直接调用（`ccs_flash` 等），Agent 不需要额外的记录步骤；显式路径（`session_act`）不得重复记一条。
- 判定要有人复核：关档是执行者的判定，签字是另一个人的；签字后档案封存，不再接受动作、结论或再次关档。
- 失败有据：操作失败时把厂商工具的真实输出（IDE 日志行、dslite 输出）存成 evidence 并在 `detail` 里引用，不以“超时”代替原因。
- 主机支持按事实表声明（`discover.rkt` 的 `platforms`），未在目标系统实测的能力不写进支持矩阵。
- 单元测试不碰真实探针与板子：CCS 服务用假 HTTP 注入，子进程用 `current-run-process` 注入。
- 仓库与文档不含公司/项目信息。

## 当前决策与发版

- 当前有效决策：https://github.com/turlamai-labs/jig/issues/1（2026-12-31 起，“厂商调试服务之上的操作层”定位作废，产品定义以 `docs/PRODUCT.md` 与 `docs/ADE.md` 为准）
- 发版：`release.yml`，tag `v*` 触发；更新签名私钥在 secret `UPDATE_ED25519_PRIVATE_KEY_B64`，公钥嵌在 `shared/engine/updater.rkt`（key id `jig-2026-12`）；缺密钥或配对失败即拒绝发版。
- 发版交叉坑（2027-01-02 首次发版踩过）：①五个作业都自带 `setup-racket`，每个 `raco` 前先装 Racket；②windows 作业整段是 bash 写法，必须 `defaults.run.shell: bash`——runner 默认 `pwsh`，`${GLAZE_PIN}` 在 PowerShell 不是插值，会静默变空串装到 glaze main（main 已没有 `managed-updater-start-check!`）；③pinned glaze 不会把 `.icns` 放进 `Contents/Resources`，也不会写 `CFBundleIconFile`（`PlistBuddy Set` 对模板里没有的键静默失败），bundle id 仍是 `io.glaze.Jig`，所以 macOS 作业自己补图标与 `com.turlamai.jig`，改完 plist **重新封签**再公证。
- 发版前置门禁（首个 tag 前销）：三平台实装冒烟（图标 `assets/icon-512.png` 已有，`.ico`/`.icns` 由 `release.yml` 从它生成）。
- 公共文档英文默认，中文路径 `*.zh-CN.md` 对等。
