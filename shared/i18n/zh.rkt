#lang racket/base
;; 中文字符串表。键位与 en.rkt 一一对应，不单独增删。

(provide strings)

(define strings
  (hasheq
   ;; ---- 应用 ----
   'app-name "Jig"
   'tagline "一套操作完成编译、烧录和查看目标板，不挑厂商工具"
   ;; ---- 在线更新（api/app/update-* 状态的短语）----
   'update-idle "打开“关于”面板时会检查更新。"
   'update-checking "正在检查更新…"
   'update-available "Jig ~a 可以更新了，下载后即可安装。"
   'update-up-to-date "已是最新版本。"
   'update-downloading "正在下载 Jig ~a…"
   'update-downloaded "Jig ~a 已下载。运行安装包即可升级，你的设置会保留。"
   'update-cancelled "更新下载已取消。"
   'update-error "暂时无法确认更新。请检查网络后重试；没有安装任何内容。"
   'action-about "关于 Jig…"
   'label-version "版本 ~a"
   'action-check-updates "检查更新"
   'action-download-update "下载更新"
   'action-close "关闭"
   'label-installer "安装包：~a"

   ;; ---- 工具 ----
   'section-tools "本机上的工具链"
   'note-tools "Jig 驱动的是你已经装好的厂商工具。每一行显示它在本机是否已安装，以及它在哪些系统上有版本。"
   'label-found "已找到"
   'label-not-found "未找到"
   'label-platforms "可运行于"
   'label-kind "角色"
   'kind-ide "集成开发环境"
   'kind-toolchain "工具链"
   'kind-probe "调试器"
   'platform-windows "Windows"
   'platform-macos "macOS"
   'platform-linux "Linux"

   ;; ---- CCS ----
   'section-ccs "Code Composer Studio"
   'label-ccs-service "IDE 调试服务"
   'phrase-service-up "正在运行，端口 ~a。"
   'phrase-service-down "未运行。打开 Code Composer Studio 并启用一次它的 AI 助手集成（Help > Get Started with AI），服务会随 IDE 启动。"
   'label-ccs-headless-build "无界面编译"
   'label-ccs-flash "烧录工具"
   'label-log "IDE 日志"
   'phrase-not-installed "本机没有安装 Code Composer Studio。"

   ;; ---- workbench ----
   'note-slice "第一个切片只接 Code Composer Studio。正式工作台正在设计中；这里的每个动作跑的都是 Agent 调用的同一个操作。"
   'action-refresh "刷新"
   'section-actions "操作"
   'action-build "编译工程"
   'label-project "工程目录"
   'label-configuration "配置"
   'action-flash "烧录镜像"
   'label-ccxml "目标配置文件（.ccxml）"
   'label-image "镜像文件（.out、.hex、.bin）"
   'action-debug "启动调试会话"
   'label-workspace "工作区目录"
   'label-configuration-name "启动配置名"
   'section-sessions "调试会话"
   'note-no-sessions "当前没有打开的调试会话。"
   'section-result "结果"
   'action-log-tail "查看 IDE 日志"
   'label-toolpath "安装位置"
   'label-toolversion "版本"
   'status-working "执行中…"
   'label-ops "全部操作"
   'note-ops "选择一个操作查看参数；运行后在这里看到原始结果。"

   ;; ---- 错误（键位即 Agent 入口返回的稳定错误码）----
   'err-arg "参数里既没有目标配置，也没有调试配置名。"
   'err-path-missing "给出的路径不存在：~a"
   'err-ccs-missing "本机的 Code Composer Studio 缺少一个组件：~a"
   'err-ccs-service "连不上 Code Composer Studio 的调试服务。"
   'err-ccs-service-hint "打开 Code Composer Studio 并载入工程所在的工作区，启用一次它的 AI 助手集成（Help > Get Started with AI > Apply）。"
   'err-ccs-timeout "Code Composer Studio 的调试服务没有及时响应：~a"
   'err-ccs-session "Code Composer Studio 里没有调试会话。"
   'err-ccs-target "Code Composer Studio 未能完成对目标板的操作。"
   'err-ccs-launch "调试会话没有启动成功。IDE 日志里这段时间新写入的行说明了原因。"
   'err-internal "发生了未预期的错误。"
   'err-unknown-op "没有这个名字的操作。"))
