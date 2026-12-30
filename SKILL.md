---
name: slice-hook-opener
description: >-
  银行螺丝钉「已剪辑成品切片加前置开头＋视觉升级」工作流。当用户说“读一下视频群里的消息，剪辑一下王磊说的那个视频”“给这期切片加个开头”“按定稿方案改一下213X期视频”“给成品切片加REC开头和海军蓝竖版”或给出已剪好的切片编号/mp4要求加开头时使用。覆盖从飞书226视频群读取每日指定视频号、云盘下载横竖版原片、逐字转写与纯人脸定位、按5级优先级与红线选3–5秒金句、标定字幕与尾音切点、渲染横竖版成片、逐帧质检、独立 AI 交叉复核（不绑定固定模型，发现问题自动修改重出直至复核确认无硬伤 PASS），到上传云盘后由「直播小助理」机器人发内容小分队 @汤爱学 人工复核、并监测到回复 OK 后自动发 226 视频群 @王磊 的全自动闭环。不负责从零写切片脚本（走 切片脚本）、切分原始音频（走 音频切分）或从零剪辑正片（走 切片视频剪辑）。
---

# 切片加开头（slice-hook-opener）

对**已经剪辑好的成品直播切片**（横版 `1920x1080` + 竖版 `1080x1920`），按团队定稿规范前置一段 3–5 秒高钩子纯人脸金句，同步完成竖版海军蓝视觉升级、0.40s 黑屏过渡与右下角双行名片包装。

> **详细视觉参数、选句红线与历史踩坑清单**见 [references/spec_and_pitfalls.md](./references/spec_and_pitfalls.md)。

## 固定资源与身份

- **群发与监听统一使用「直播小助理」机器人**（**严禁**以范丽丽个人身份发群，**严禁**混用默认 user profile 的 `open_id`）：
  - App ID：`cli_a94b5144b1381cb3`
  - **profile 自动匹配**：`scripts/bot_publish.py` 会按 App ID `cli_a94b5144b1381cb3` 从 `lark-cli profile list` 自动匹配本机配置名（如本机为 `live-poster-bot`、公用机为 `直播小助手`；也支持 `--profile` 或环境变量 `SLICE_BOT_PROFILE` 覆盖），**严禁写死 profile 名**
  - 机器人自身 `member_id`：`ou_f73cae707ad02cee867b88b7b8b82b3c`
- **固定群 `chat_id` 与「直播小助理」应用专属 `open_id`**：
  - **226视频群（每日发布群）**：`oc_722ff82a533718487c15ada838e0884b`
  - **内容小分队（人工复核群）**：`oc_d49775cef6a606b893cdec743875be02`
  - 王磊（钉大）：`ou_8db9edde1a049486248c9321db13e9f9`
  - 汤爱学：`ou_ba13d1b5e4101351b7d15ba7a7b3729e`
  - 范丽丽：`ou_fadeb61d474cca81b5198851d5b05c5c`
  - 林桂伊：`ou_3d64a474a6dcab7f8668366a9df933df`
  - 李浩旻：`ou_f6d082a1ed9a1edfce9748b3bbd591af`
- **飞书云盘上传目录**：`GXaJfPeLdl93n2dllJMcMP8vnHg`（云盘下载/上传使用 `--as user`）
- **定稿方案主文档**：`https://epndqwwg0a.feishu.cn/docx/Y3ZBd3RkUo7cArx35wKcyfgznwD`
- **本地 ASR 与音量波形工具**（任选本机已安装路径）：
  - `$HOME/.gemini/config/plugins/migrated-settings/skills/切片视频剪辑/tools/{asr_all.py,rms}`
  - `$HOME/.claude/skills/切片视频剪辑/tools/{asr_all.py,rms}`
  - `$HOME/.agents/skills/live-video-editor/tools/{asr_all.py,rms}`
- **本 skill 渲染器与脚本**：`scripts/hook_render`（源码 `scripts/hook_render.swift`；首次使用若无二进制则先运行 `scripts/build.sh` 编译）、`scripts/inspect_clip.swift`、`scripts/dump_qc_sheets.swift`、`scripts/cross_review.sh`（自动跨 AI 看图复核脚本）、`scripts/bot_publish.py`（直播小助理发复核＋监测回复 OK 自动发 226 视频群脚本）

> **沙箱与 CLI 铁律**：
> - `lark-cli`、`hook_render`、`asr_all.py`、`rms`、`scripts/cross_review.sh`、`scripts/bot_publish.py` 及调用 AVFoundation 的 Swift 脚本均需 `BypassSandbox: true`（首次授权点“始终允许”后即可全程无人值守）。
> - `lark-cli drive +download` / `+upload` 必须先 `cd` 到目标目录，传相对路径 `./<filename>`（使用 `--as user`）。
> - 所有群发与群监听一律走 `scripts/bot_publish.py`（内部按 App ID `cli_a94b5144b1381cb3` 自动解析 profile、`--as bot`、`--msg-type post` + 真实 `at` 标签），发完自动回读核验 `sender.sender_type == "app"`。

---

## 9 步标准执行流程

### 第 1 步：确定目标切片并下载横竖版原片
1. 若用户说“读视频群消息”：用 `lark-cli im +chat-messages-list --as user --chat-id oc_722ff82a533718487c15ada838e0884b --page-size 10 --format json` 读取王磊最新指定的视频号（如 `2135.中证500和1000，跟星级相关吗`）。
2. 在飞书云盘搜索该编号：`lark-cli drive +search --as user --query "<编号>" --format json`，同时定位 `-竖版.mp4` 和 `-横版.mp4` 的 `token`。
3. 建工作目录 `$HOME/.gemini/antigravity/scratch/slice-hook-samples/trial_<编号>/{src,inspect,out}`（或任意临时目录），`cd src` 后分别下载为 `./<编号>_v.mp4` 与 `./<编号>_h.mp4`。

### 第 2 步：素材巡检 + 逐字转写（并行执行）
1. 跑 `swift <skill_dir>/scripts/inspect_clip.swift src/<编号>_v.mp4 inspect/`，查看：
   - `start_02_0.067s.jpg` 与 `start_03_0.100s.jpg`：确认封面帧数（通常 3 帧，`--cover-end 0.10`）、原标题文字与分行、原开头是否慢热（如「有朋友问」）。
   - `timeline_sheet.jpg`：确认哪些时间段是**纯人脸**、哪些是全屏 PPT（**绝不用 PPT 段做 REC 开头**）。
2. 跑 `python3 .../切片视频剪辑/tools/asr_all.py src/<编号>_v.mp4 inspect/<编号>_asr.json` 获取毫秒级词表，按停顿 `>0.35s` 断句打印全文。

### 第 3 步：按规则选定 1 句前置开头（3～5 秒）
- **优先级**：① 比喻/故事 → ② 反常识/强观点 → ③ 历史事实/强数字 → ④ 核心结论 → ⑤ 保留原开头（`--body-only`，仅当原开头本身就是强钩子提问且无铺垫时）。
- **硬条件**：
  - 位于原片 **第 15 秒（或第 3 句）之后**（防卡带）；
  - **纯人脸画面**（严禁全屏 PPT）；
  - 目标 **3～4.5 秒**（上限 ≤ 6s），语义完整不断句；优先单段连续原话，必要时可删开头连接词（「然后/但是/其实」）或中间修饰语（不改词、不颠倒语序、不改原意）；
  - **零红线**：不碰当下行情（「今天/最近/今年/大盘几星」）、不预测涨跌、不提具体组合/产品/平台名、不报收益率数字、不制造焦虑标题党；
  - **宁缺毋滥**：严禁硬凑「没头没脑」、缺前文主语、口语垫词多、信息密度低或触红线/带错字的弱开头句（如 2149 案例，被王磊反馈「这个开头句有点奇怪，没头没脑的」）。
- **无法选出高质量金句时的分支处理（仍须出片＋附固定说明）**：
  - 若原片 15 秒后的纯人脸段确实无法选出比较高质量的金句（例如大段全屏 PPT，仅剩结尾平淡总结或有错字/合规硬伤），**仍需**从可用纯人脸段中选出相对最稳妥、零红线的一句正常完成横竖版剪辑、质检、独立 AI 交叉复核与上传（若 15 秒后完全无合规纯人脸句，则按 `--body-only` 剪出横竖版）；
  - 提交给当前操作人确认以及发群时，**必须连同横竖版链接一起**明确加上固定句：「**本视频由于内容原因，无法精选出比较高质量的金句，建议使用原视频。**」，**不能只发说明不出片**。

### 第 4 步：精准标定字幕与尾音切点
1. **句首与句末字幕帧**：截取候选句起止点前后 30fps 字幕条，确认：
   - 句首无上一句残留字；若裁掉了开头连接词（如「然后」），查出精确切换时刻并用 `--sub-override "0.0-<dur>:<纯净词>"` 覆盖。
   - 句末无下一句提前冒头。
2. **尾音 RMS 波形**：跑 `rms src/<编号>_v.mp4 <end-0.6> <end+0.4> 20`，把结束点切在最后一字尾音自然落回底噪（约 `0.004`）后的 **30～50ms** 处——既不切掉尾音，也不留 `0.2～0.3s` 静音尾巴。
3. **横版过渡清字幕点（关键）**：
   - 在横版原片中找该开头句结束后 `0.3s` 内、人物姿势一致且底部**无字幕**的一帧时刻 `T_clean`（如 2135 的 `53.200s`），渲染横版时传 `--trans-clean-hook <T_clean>`，确保变暗前清掉上一句字幕。
   - **不要传 `--trans-clean-body`**（除非确定与正片首帧姿势完全一致），避免人物手臂/胸口出现接缝；允许正文首句字幕随原片画面自然亮起。
   - 仅当横版使用了 `--sub-override` 且确认竖版视频带为标准 16:9（`h=608`）时，才传 `--clean-band-src src/<编号>_v.mp4`。

### 第 5 步：并行渲染横竖版成片
- **竖版命令模板**：
  ```bash
  <skill_dir>/scripts/hook_render \
    --src src/<编号>_v.mp4 \
    --out out/<编号>.<标题>-新版竖版.mp4 \
    --mode v --cover-end 0.10 \
    --hook-start <S> --hook-end <E> \
    --headline "<第一行>|<第二行>" \
    --navy-theme --rec --rec-no-replay --keep-orig-title \
    --transition black --trans-dur 0.40 --chime-db -18 \
    --lower-right-title "银行螺丝钉|《指数基金投资指南》作者" \
    --preview-dir preview_v --qc-dir qc_v
  ```
  （两段拼接用 `--hook-ranges "s1-e1,s2-e2"` 替代 `--hook-start/--hook-end`；有开头去词加 `--sub-override`。）
- **横版命令模板**：
  ```bash
  <skill_dir>/scripts/hook_render \
    --src src/<编号>_h.mp4 \
    --out out/<编号>.<标题>-新版横版.mp4 \
    --mode h --cover-end 0.10 \
    --hook-start <S> --hook-end <E> \
    --trans-clean-hook <T_clean> \
    --rec --rec-no-replay --keep-orig-title \
    --transition black --trans-dur 0.40 --chime-db -18 \
    --lower-right-title "银行螺丝钉|《指数基金投资指南》作者" \
    --preview-dir preview_h --qc-dir qc_h
  ```

### 第 6 步：强制逐帧质检（全部通过才可进入复核）
跑 `swift <skill_dir>/scripts/dump_qc_sheets.swift <out.mp4> <v|h> <trans_start> <qc_dir>` 并用 `read_file` 肉眼检查：
1. **封面后第 1 帧**（`qc_*/start_03_0.100s.png`）：零闪帧、无残留字、REC 框完整。
2. **过渡段逐帧拼图**（`trans_sheet_v.jpg` & `trans_sheet_h.jpg`）：变暗前无上一句字幕，黑屏无残留，亮起无胸口/手臂接缝。
3. **第 7 秒名片放大特写**（`credit_closeup_v.png` & `credit_closeup_h.png`）：无小灰点、四边无方块硬边、书封上清晰可读。
4. **竖版 PPT 抽查**（若正片含 PPT）：抽查 1 帧 PPT＋字幕，确认海军蓝底＋金线＋透明字幕无黑边。

### 第 7 步：独立 AI 交叉复核（全自动交互，无需人工传话）
为了避免剪辑 AI 的“预期偏差”，在上传发给用户确认前，**由主助手自动在后台调用另一位独立复核者**对真实质检图与波形数据做只读挑刺审查——无需用户手动转告或复制粘贴。

1. **写入真实核查包（禁止只传文字摘要）**：
   - 将以下内容按 [references/spec_and_pitfalls.md](./references/spec_and_pitfalls.md) 第四节的「标准复核提示词模板」写入 `$WORK_DIR/review_prompt.md`（图片均使用**绝对路径**，让复核 AI 直接 `Read` 看图）：
     - 选定开头句原文、原片起止秒数、成片总时长、`rms` 句末 20ms 波形输出；
     - 封面后第 1 帧（`qc_v/start_03_0.100s.png`、`qc_h/start_03_0.100s.png`）；
     - 过渡段逐帧拼图（`trans_sheet_v.jpg`、`trans_sheet_h.jpg`）；
     - 第 7 秒右下角名片放大特写（`credit_closeup_v.png`、`credit_closeup_h.png`）；
     - 若正片含 PPT，附 1 帧竖版 PPT＋字幕截图。
2. **后台自动调用复核脚本（不绑定固定模型，兼容不同同事电脑）**：
   - 主助手**无需请用户转告**，直接以 `BypassSandbox: true` 执行：
     ```bash
     bash <skill_dir>/scripts/cross_review.sh "$WORK_DIR" "$WORK_DIR/review_prompt.md" --me <自身模型家族: gemini|claude|codex>
     ```
   - 脚本自动按三级优先级调度并排除自身：
     - **第一优先（`agent-cast`）**：若本机装有 `agent-cast`，未初始化时自动 `setup`，调用其他模型家族的只读助手看图复核；
     - **第二优先（其他本地 CLI）**：自动探测本机 `claude` / `codex` / `gemini`（跳过 `--me` 自身），以只读模式传入 `$WORK_DIR` 与提示词文件直接看图；
     - **第三兜底（独立新上下文子代理）**：若退出码为 `10`（`NO_EXTERNAL_AI_FOUND`）或外部调用超时/失败，自动降级为**零作者上下文的独立只读子代理**审查，不阻塞出片。
   - **复核边界（只审 6 类客观硬伤，不推翻定稿方案）**：① 封面闪帧/首帧残留字；② 选句红线/非纯人脸/前 15 秒内；③ 尾音吞字或 >0.1s 静音拖尾；④ 过渡淡出字幕残留或淡入画面接缝/断臂/焦段跳变；⑤ 名片中心灰点/方块硬边/模糊或压字幕；⑥ 横竖版时长或规格不一致。
3. **持续自动返工直至复核通过（不限轮数）**：
   - 返回 `PASS` → 进入第 8 步上传交付，汇报中明确写明实际复核方（如 `[REVIEWER: claude]` / `[REVIEWER: codex]` / `agent-cast` / `独立新上下文复核` / `外部复核失败，仅完成自检`）；
   - 只要复核发现客观硬伤，主助手就自动核实、修改参数/代码、重出 `-v2`/`-v3`…、重跑第 6 步质检，并再次调用 `cross_review.sh` 复验，**直至复核 AI 确认无客观硬伤（`PASS`）为止**（仅当同一处问题陷入无法收敛的技术死循环时才停下呈报人工拍板）。

### 第 8 步：上传云盘 → 「直播小助理」发内容小分队 `@汤爱学` 人工复核
1. 清理 `out/*.sb-*` 临时文件，`cd out` 后使用 `--as user` 上传横竖版到 `GXaJfPeLdl93n2dllJMcMP8vnHg`（若有返工版本，文件名加 `-v2`/`-v3` 区分）。
2. 调用机器人脚本发内容小分队 `@汤爱学` 人工复核，并自动写入待放行状态文件 `pending_<编号>.json`（防重复发布）：
   ```bash
   python3 <skill_dir>/scripts/bot_publish.py send-review \
     --episode "<编号>" --title "<标题>" --case <A|B> \
     --v-url "<竖版飞书链接>" --h-url "<横版飞书链接>" \
     --hook "<开头句>" --hook-dur "<X.XX>"
   ```
   *（若为 `--body-only` 出片，追加 `--body-only`；若在人工对话中用户明确要求先预览再发群，则先展示链接/开头句/AI 复核结论，等用户点头后再跑本命令。）*
3. **固定发内容小分队话术**（由 `bot_publish.py` 严格套用，禁止自由发挥）：
   - **情况 A（正常版）**：
     ```text
     @汤爱学 汤，今天要发的《<编号>.<标题>》横竖版剪好了，麻烦帮忙复核下（没问题请直接回复 OK，小助理将自动发到 226 视频群）：

     1. 竖版：
     <竖版飞书链接>

     2. 横版：
     <横版飞书链接>

     本条前置开头句（<X.XX>秒）：「<完整开头句>」。
     ```
   - **情况 B（无法精选高质量金句）**：在上述模板末尾追加一行：
     `说明：本视频由于内容原因，无法精选出比较高质量的金句，建议使用原视频。`

### 第 9 步：「直播小助理」监测回复 OK → 自动发 226 视频群 `@王磊`
1. 公用电脑定时（建议每 5 分钟）或按需执行：
   ```bash
   python3 <skill_dir>/scripts/bot_publish.py check-and-publish
   ```
2. **判定规则**：
   - 自动监测「内容小分队」中 **汤爱学** 或 **范丽丽** 对该条复核消息的回复（`reply_to` 匹配，或时间在发复核之后且 `@直播小助理` / 含本期编号）；
   - 回复包含 `OK` / `没问题` / `没有问题` / `可以` / `通过` / `发吧` 等正向确认词且**不含**否定/修改词 → 自动由「直播小助理」严格套用下面固定话术发往 **226视频群 `@王磊`**，回读核验发送者为 `直播小助理` 并标记 `published`（防重复发群）；
   - 回复含修改意见（`改`/`换`/`重`/`有问题`/`先别`/`不对`/`奇怪` 等）→ **绝不发 226 群**，标记 `needs_revision` 并按反馈修改重出，重新走第 6～8 步。
3. **固定发 226 视频群话术**（严格直接套用，不要自己发挥或写奇怪的话术）：
   - **情况 A：正常剪出高质量开头版**（沿用 2135 / 2167 历史标准话术）：
     ```text
     @王磊 钉大，今天要发的《<编号>.<标题>》横竖版剪好了，请查收：

     1. 竖版：
     <竖版飞书链接>

     2. 横版：
     <横版飞书链接>

     本条前置开头句（<X.XX>秒）：「<完整开头句>」。
     ```
   - **情况 B：无法选出高质量金句，仍须剪出成片并附建议使用原视频说明**：
     ```text
     @王磊 钉大，今天要发的《<编号>.<标题>》横竖版剪好了，请查收：

     1. 竖版：
     <竖版飞书链接>

     2. 横版：
     <横版飞书链接>

     本条前置开头句（<X.XX>秒）：「<相对最优候选开头句>」。
     说明：本视频由于内容原因，无法精选出比较高质量的金句，建议使用原视频。
     ```
     *（若因 15 秒后无任何合规纯人脸句而用 `--body-only` 出片，删去「本条前置开头句」一行，保留横竖版链接与「说明：……」固定句。）*
