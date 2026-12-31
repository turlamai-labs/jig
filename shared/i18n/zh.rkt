#lang racket/base
;; 中文字符串表。键位与 en.rkt 一一对应，不单独增删。

(provide strings)

(define strings
  (hasheq
   ;; ---- 应用 ----
   'app-name "Jig"
   'tagline "给上电板子用的治具：一次运行一份档案，一个动作一个判定"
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
   'label-installer "安装程序：~a"
   'action-refresh "刷新"
   'status-working "处理中…"

   ;; ---- 判定：三态，没有第四种 ----
   'verdict-ok "通过"
   'verdict-fail "失败"
   'verdict-unknown "不确定"
   'verdict-next "怎样才算有结论"

   ;; ---- 板子 ----
   'bench-boards "板子"
   'bench-boards-count "~a / ~a 已占用"
   'bench-boards-empty "还没有板子。把桌上那块加进来：标签够开工，型号和探针决定一周后这份档案还有没有用。"
   'bench-board-label "标签"
   'bench-board-part "目标型号"
   'bench-board-probe "探针"
   'bench-board-serial "串口"
   'bench-board-toolchain "工具链"
   'bench-board-workspace "工程目录"
   'bench-board-add "添加板子"
   'bench-board-free "空闲"
   'bench-board-held "被 ~a 占用"
   'bench-board-lease "租约还剩 ~a 分钟"
   'bench-board-last "上次运行 ~a"
   'bench-board-release "释放"
   'bench-board-remove "移除"

   ;; ---- 时间线 ----
   'bench-timeline "时间线"
   'bench-session-open "开会话"
   'bench-session-close "关会话"
   'bench-session-none "没有会话"
   'bench-session-held "进行中 — 板子已占用"
   'bench-session-closed "已关闭 — 回放"
   'bench-timeline-empty "还没有会话。在一块板子上开一个：这里每个动作都连同判定、原因和证据写进档案，脱离板子也能重读。"
   'bench-op "操作"
   'bench-params "参数（JSON）"
   'bench-act "执行"
   'bench-no-session "先开会话：动作属于一次运行，不属于这个窗口。"
   'bench-evidence "证据"
   'bench-evidence-title "证据 ~a"
   'bench-command "命令行里等价的一次调用"

   ;; ---- 目标条 ----
   'bench-target "目标"
   'bench-strip-empty "没有在线目标：~a 上没有接任何东西。档案照样能读。"
   'bench-strip-toolchain "工具链 ~a"

   ;; ---- 智能体 ----
   'bench-agent "智能体"
   'bench-plan "计划"
   'bench-plan-hint "由你的 agent 写；Jig 只存，不替它编。"
   'bench-note "结论"
   'bench-anchors "锚点（动作序号）"
   'bench-add-note "记录结论"
   'bench-agent-empty "这次运行还没有结论。没有锚点的话会被读的人当成一句断言，这正是重点。"

   ;; ---- 错误 ----
   'err-arg "参数没有指向任何目标或配置。"
   'err-path-missing "给出的路径不存在：~a"
   'err-ccs-missing "这台电脑上缺少 Code Composer Studio 的一部分：~a"
   'err-ccs-service "Code Composer Studio 的调试服务连不上。"
   'err-ccs-service-hint "打开 Code Composer Studio，载入放着该工程的 workspace，启用一次 AI 助手集成（Help > Get Started with AI > Apply）。"
   'err-ccs-timeout "Code Composer Studio 调试服务没有及时回应：~a"
   'err-ccs-session "Code Composer Studio 里没有找到调试会话。"
   'err-ccs-target "Code Composer Studio 没能完成这个目标操作。"
   'err-ccs-launch "调试会话没有启动。尝试期间写入的 IDE 日志说明了原因。"
   'err-iar-missing "这台电脑上缺少 IAR Embedded Workbench 的一部分：~a"
   'err-iar-settings "IAR 无法准备该工程的批处理调试设置（iarbuild -cspybat_cmds）。详情里是它的输出。"
   'err-iar-no-image "IAR 工程指向的镜像不存在：~a。请先构建工程，或直接给出镜像。"
   'err-iar-target "C-SPY 没能完成这个目标操作。详情里是它的输出。"
   'err-keil-missing "这台电脑上没有安装 Keil µVision：~a"
   'err-keil-target "µVision 没有下载镜像。详情里是退出码和输出。"
   'err-probe-missing "这台电脑上没有安装探针工具。"
   'err-probe-target "探针没有连上目标。详情里是工具的输出。"
   'err-tool-missing "这个动作需要的工具没有安装在这台电脑上。"
   'err-internal "发生了意外的错误。"
   'err-unknown-op "没有这个操作名。"))
