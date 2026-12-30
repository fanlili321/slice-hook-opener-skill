# 切片加开头（slice-hook-opener）

银行螺丝钉「已剪辑成品切片加前置开头＋视觉升级」skill。本仓库是 `slice-hook-opener` 的源码托管地（不含已编译二进制 `scripts/hook_render`）。

## 这个 skill 做什么

针对**已经剪辑好的成品直播切片**（横版 `1920x1080` + 竖版 `1080x1920`），按团队定稿规范打通**全自动端到端闭环**（从取片、选句、剪辑、质检、跨 AI 复核返工，到「直播小助理」发内容小分队 `@汤爱学` 人工复核、监测回复 OK 后自动发 226 视频群 `@王磊`），前置一段 3～5 秒纯人脸高钩子金句，并完成竖版海军蓝渐变升级、0.40s 黑屏过渡与右下角双行名片包装：

1. 读取「226视频群」王磊最新指定的视频号，云盘搜索并下载横竖版原片
2. 并行巡检封面帧/纯人脸区间（`inspect_clip.swift`）并跑本地毫秒级逐字转写（`asr_all.py`）
3. 按 5 级优先级与 5 条红线选定 1 句纯人脸开头金句（位于原片 15s 后、3～5s）
4. 精准标定字幕切换点与 RMS 尾音切点（不吞音、不拖尾），为横版定位淡出清字幕帧
5. 并行渲染横竖版成片（竖版海军蓝渐变＋去页眉＋94px 标题＋无损透明抠底字幕；横版原画＋居中闪烁白框）
6. 强制逐帧质检（封面后第 1 帧、过渡段逐帧拼图、第 7 秒名片放大特写、可选 PPT 抽帧）
7. **独立 AI 交叉复核**（不绑定固定模型：优先直调本机原生看图 CLI / `agent-cast` → 兜底独立新上下文子代理；只审 6 类客观硬伤，发现问题自动修改重出并再次复核，直至复核 AI 确认无硬伤 `PASS` 为止）
8. 上传云盘后由「**直播小助理**」机器人（按 App ID `cli_a94b5144b1381cb3` 自动匹配本机 profile）发内容小分队 `@汤爱学` 人工复核并记录待放行状态
9. 定时监测内容小分队：一旦汤爱学（或范丽丽）回复 `OK` / `没问题`，自动由「直播小助理」按固定话术发 **226视频群 `@王磊`** 上线（有修改意见则拦截并回流修改）

不负责：从零写切片脚本（走 `切片脚本`）、切分原始音频（走 `音频切分`）、从零剪辑正片（走 `切片视频剪辑`）。

## 文件结构

```
SKILL.md                         主流程（9 步 SOP）、固定资源与机器人发群规则
references/spec_and_pitfalls.md  定稿视觉规格、选句红线、历史踩坑清单与复核提示词模板
scripts/hook_render.swift        横竖版渲染器源码（海军蓝主题、REC 框、过渡、椭圆柔光名片）
scripts/build.sh                 一键编译脚本（生成 scripts/hook_render）
scripts/inspect_clip.swift       素材巡检脚本（封面帧 + 10s 人脸/PPT 拼图）
scripts/dump_qc_sheets.swift     质检脚本（过渡逐帧拼图 + 第 7 秒名片放大特写）
scripts/cross_review.sh          全自动跨 AI 交叉复核脚本（agent-cast / claude / codex / gemini）
scripts/bot_publish.py           「直播小助理」发内容小分队复核＋监测回复 OK 自动发 226 视频群脚本
```

## 同事安装与首次编译

1. **前置依赖**：macOS、Swift 命令行工具（`swiftc`，已兼容 Swift 5.8.1+）、`lark-cli`（已登录），以及已有 `切片视频剪辑` / `live-video-editor` skill 里的 `tools/asr_all.py` 与 `tools/rms`（例如 `~/.agents/skills/live-video-editor/tools/`）。
2. **克隆到本地 skill 目录**（任选其一，或用软链接共享）：
   - Antigravity / Gemini：`git clone https://github.com/fanlili321/slice-hook-opener-skill.git ~/.gemini/config/skills/slice-hook-opener`
   - Claude Code：`git clone https://github.com/fanlili321/slice-hook-opener-skill.git ~/.claude/skills/slice-hook-opener`
3. **编译渲染器**（仓库不托管二进制，按本机架构本地编译）：
   ```bash
   chmod +x scripts/build.sh && ./scripts/build.sh
   ```
   编译完成后即可在对话中说「读一下视频群里的消息，剪辑一下王磊说的那个视频」或「给 213X 期切片加开头」。
4. **全自动跨 AI 复核说明**：若本机已安装其他 AI 命令行工具（`claude`、`codex`、`gemini`）或 `agent-cast`，第 7 步会通过 `scripts/cross_review.sh` 自动调用异模型看图复核；发现客观硬伤自动修改重出并再次复核，直至复核 AI 确认无硬伤（`PASS`）为止，无需人工转告（首次调用时授权一次「始终允许」即可全程无人值守）；若电脑仅装了单个 AI，会自动降级为无上下文独立子代理审查，不会报错中断。
5. **公用电脑配置说明（机器人发群与自动监听）**：需在 `lark-cli` 配置好 App ID 为 `cli_a94b5144b1381cb3` 的「直播小助理」机器人（配置名不限，如 `live-poster-bot` 或 `直播小助手`，`bot_publish.py` 会按 App ID 自动识别），并给公用电脑加一条每 5 分钟执行一次的定时任务：`python3 <skill_dir>/scripts/bot_publish.py check-and-publish`，即可实现汤爱学回复 `OK` 后自动发 226 视频群 `@王磊`。*(注：开启定时任务前请确认只在一台机器启用，避免重复发群。)*
