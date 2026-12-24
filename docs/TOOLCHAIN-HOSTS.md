# Which systems each vendor tool runs on

Checked 2026-12-24 against the vendors' own pages. This is the fact table
`shared/engine/discover.rkt` reports in `platforms`; "installed here" is
what the current computer shows and is reported separately (`path`).

| Tool | Windows | macOS | Linux | Source |
| --- | --- | --- | --- | --- |
| Code Composer Studio (IDE, `ccs-server-cli`, DSLite) | yes | yes | yes | TI's installers for CCS 20.x list all three hosts |
| IAR Embedded Workbench (cross-platform IDE, `cspybat`) | yes | **no** | yes | https://www.iar.com/products/architectures/arm/iar-embedded-workbench-for-arm — the cross-platform IDE and Build Tools support Linux and Windows |
| IAR Build Tools (`iarbuild`) | yes | no | yes (Ubuntu, Red Hat) | https://www.iar.com/products/build-tools |
| Keil µVision (`UV4`) | yes | no | no | https://www.keil.com/mdk5 — µVision is a Windows application |
| Keil MDK v6 (`csolution`, CMSIS-Toolbox, Keil Studio) | yes | yes | yes | https://www.keil.com/pr/article/1302.htm — MDK v6 adds Linux and macOS host support through the CMSIS-Toolbox and the VS Code extension |
| Arm GNU Toolchain (`arm-none-eabi-gcc`) | yes | yes | yes | https://developer.arm.com/Tools%20and%20Software/GNU%20Toolchain |
| SEGGER J-Link (`JLink.exe`) | yes | yes | yes | https://www.segger.com/downloads/jlink |
| OpenOCD | yes | yes | yes | https://openocd.org |

## Consequences for Jig

- Jig declares three desktop platforms (Windows x64, macOS arm64, Linux
  x64), the same as the rest of the glaze family.
- A tool that does not exist on a system is reported as such by
  `tools_list` (the `platforms` field), never as "not installed": the
  agent learns that the part is unavailable on this host, not that the
  user forgot to install it.
- On macOS the IAR and µVision adapters cannot run; the csolution path
  of MDK v6 and the probe tools can.

Sources:

- IAR Embedded Workbench for Arm: https://www.iar.com/products/architectures/arm/iar-embedded-workbench-for-arm
- IAR Build Tools: https://www.iar.com/products/build-tools
- Keil MDK v6 host support: https://www.keil.com/pr/article/1302.htm
- Keil MDK: https://www.arm.com/products/development-tools/embedded-and-software/keil-mdk
