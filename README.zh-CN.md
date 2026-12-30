# Jig

用一套操作完成编译、烧录、连接和查看目标板——用的是你已经装好的厂商工具：目前支持 Code Composer Studio、IAR Embedded Workbench 和 Keil MDK，探针工具随后。Jig 架在厂商自己的调试服务之上；它不是 Agent、不是调试器，也不做 ECU 刷写。

[English](README.md)

## 为什么做 Jig

让 AI Agent 去点厂商 IDE 的界面，基本都会卡住：点击路径不透明，错误埋在 IDE 日志里，什么都没法复现。Jig 给 Agent（也给人）一张统一的操作表——`ccs_build`、`ccs_flash`、`ccs_debug_launch`、`ccs_read_memory`、`iar_build`、`iar_flash`、`keil_build`、`keil_flash` 等——按 IDE 自己的方式调用厂商工具链，失败时返回真实原因：厂商自己的输出和这次操作期间 IDE 写下的日志行，而不是一句“超时”。

- **Agent 原生。** 每个操作都能无界面地从命令行调用，也以 MCP（stdio）服务的形式提供；两者和桌面应用共用同一张操作表（`shared/engine/ops.rkt`）。
- **厂商中立。** 工具表写明每个工具链在哪些系统上有版本、本机是否已安装；CCS、IAR、Keil 已有适配器（见 `docs/TOOLCHAIN-HOSTS.md` 和 `docs/PRODUCT.md`）。
- **证据优先于猜测。** 失败时带着厂商自己的输出。
- **本地优先。** 数据不出机器，不需要账号，没有云端。

## 当前状态

三个适配器：Code Composer Studio（工具发现、无界面编译、经 UniFlash `dslite` 烧录、经 IDE 的 MCP 服务做调试会话与读内存）、IAR Embedded Workbench（`iarbuild` 编译，`cspybat` 按工程自己的调试设置下载和读内存）、Keil MDK（`UV4.exe` 编译、重编、下载、目标列表）。桌面工作台三者通用。声明支持 macOS、Windows、Linux 三个桌面平台；Agent 入口在有 Racket 和厂商工具的任何系统上都能运行（µVision 只有 Windows 版）。

CCS 调试服务目前做不到的（CCS 21.0，在 AM261x + XDS110 的真实会话上验证）：通过它设置的断点会出现在 IDE 的列表里，但 `continue` 之后目标并没有停在断点上，暂时用单步和 `restart` 来定位；C IO 控制台流要等程序往里写过才存在，`ccs_output` 同时返回目标自身的调试输出。IDE 启动 AI 服务之前必须先信任工作区文件夹——每个文件夹在 IDE 里做一次。

## 安装

尚未发布安装包。从源码构建运行（需要 Racket，然后装 glaze）：

```bash
git clone https://github.com/turlamai-labs/jig.git
cd jig
raco pkg install --auto --no-docs --skip-installed \
  git+https://github.com/turlamai-labs/glaze.git#efa18d4e1a5620060a500abaa89dfb12d86c44f2
raco pkg install --auto --no-docs --skip-installed git+https://github.com/turlamai-labs/keel.git git+https://github.com/turlamai-labs/mcp-stdio.git crypto
raco make main.rkt
racket main.rkt
```

发布后，从 [releases 页面](https://github.com/turlamai-labs/jig/releases) 安装对应系统的包（Windows 是 MSI，macOS 是 DMG，Linux 是 `tar.gz`），并用随附的 `SHA256SUMS` 校验（`sha256sum -c SHA256SUMS`）。

### 更新

发布时会上传一份签名的更新清单（`update-manifest.json`，挂在最新 GitHub release 的资产里）。应用通过 HTTPS 读取它，用内嵌的 Ed25519 公钥验签，按当前安装包格式选包，下载时校验签名里的尺寸和 SHA-256；未经用户确认不会安装任何东西。入口是标题栏的 **关于 Jig…**。签名私钥只存在于发版流水线的 secret 里；没有可用密钥时发版在构建之前就被拒绝。

## 给 Agent 用

无界面，每个进程执行一个操作。结果以 JSON 输出到 stdout；成功退出码为 0，操作报错为 1（错误 JSON 照常打印），用法错误为 2。`racket app/cli.rkt --help` 列出全部操作及参数：

```bash
racket app/cli.rkt tools_list
racket app/cli.rkt ccs_status
racket app/cli.rkt ccs_build project=/path/to/ccs/project configuration=Debug
racket app/cli.rkt ccs_flash ccxml=/path/target.ccxml image=/path/app.out
racket app/cli.rkt ccs_debug_launch workspace=/path/workspace ccxml=/path/target.ccxml
racket app/cli.rkt ccs_sessions
racket app/cli.rkt ccs_read_memory sessionId=1 coreId=0 address=0x60080000 bytes=64
racket app/cli.rkt ccs_resume sessionId=1
racket app/cli.rkt ccs_step sessionId=1 kind=over
racket app/cli.rkt ccs_evaluate sessionId=1 expression=g_state
racket app/cli.rkt ccs_stack sessionId=1
racket app/cli.rkt ccs_breakpoint_set sessionId=1 source=/path/app.c line=42
racket app/cli.rkt ccs_log_tail lines=80
racket app/cli.rkt iar_build project=/path/to/demo.ewp configuration=Debug
racket app/cli.rkt iar_flash project=/path/to/demo.ewp configuration=Debug
racket app/cli.rkt iar_read_memory project=/path/to/demo.ewp address=0x20000000 bytes=64
racket app/cli.rkt iar_run project=/path/to/demo.ewp breakpoint=main timeoutSeconds=10
racket app/cli.rkt keil_targets project=/path/to/demo.uvprojx
racket app/cli.rkt keil_build project=/path/to/demo.uvprojx target=Flash
racket app/cli.rkt keil_flash project=/path/to/demo.uvprojx target=Flash
racket app/cli.rkt jlink_flash image=app.hex device=STM32F103ZE interface=SWD
racket app/cli.rkt jlink_read_memory device=STM32F103ZE address=0x20000000 bytes=64
racket app/cli.rkt openocd_flash image=app.bin address=0x08000000 interface=interface/stlink.cfg target=target/stm32f4x.cfg
racket app/cli.rkt csolution_targets solution=/path/to/demo.csolution.yml
racket app/cli.rkt csolution_build solution=/path/to/demo.csolution.yml target=MyBoard
racket app/cli.rkt pyocd_flash runFile=/path/to/out/MyBoard+app.cbuild-run.yml
```

编译和烧录不需要 IDE 在运行。IAR 的下载和读内存先用 `iarbuild -cspybat_cmds` 生成工程的批处理调试配置，再用 `cspybat` 按它运行（探针、接口和 flash loader 都来自工程的 `.ewd`）；镜像文件必须先存在——先 `iar_build`，或者传入 `image=`。Keil 以隐藏窗口方式运行 `UV4.exe`；有警告不算失败，有错误才算。调试会话需要 Code Composer Studio 已打开对应工作区，并且启用过一次它的 AI 助手集成（Help > Get Started with AI）；`ccs_status` 会报告该服务是否在运行、端口是多少。启动会话失败时，错误的 detail 里带着这次尝试期间 IDE 写下的日志行。

MCP 客户端通过 stdio 连接 `racket app/mcp.rkt`；它的工具由同一张操作表生成，不会和命令行不一致：

```json
{ "mcpServers": { "jig": { "command": "racket", "args": ["/path/to/jig/app/mcp.rkt"] } } }
```

## 许可证

AGPL-3.0，见 [LICENSE](LICENSE)。
