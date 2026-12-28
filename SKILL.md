---
name: slice-hook-opener
description: >-
  银行螺丝钉「已剪辑成品切片加前置开头＋视觉升级」工作流。当用户说“读一下视频群里的消息，剪辑一下王磊说的那个视频”“给这期切片加个开头”“按定稿方案改一下213X期视频”“给成品切片加REC开头和海军蓝竖版”或给出已剪好的切片编号/mp4要求加开头时使用。覆盖从飞书226视频群读取每日指定视频号、云盘下载横竖版原片、逐字转写与纯人脸定位、按5级优先级与红线选3–5秒金句、标定字幕与尾音切点、渲染横竖版成片、逐帧质检、独立 AI 交叉复核（自动探测本机可用其他 AI，不绑定固定模型，最多 2 轮自动返工），到上传云盘请用户确认后再发复核/发群的全流程。不负责从零写切片脚本（走 切片脚本）、切分原始音频（走 音频切分）或从零剪辑正片（走 切片视频剪辑）。
---

# 切片加开头（slice-hook-opener）

对**已经剪辑好的成品直播切片**（横版 `1920x1080` + 竖版 `1080x1920`），按团队定稿规范前置一段 3–5 秒高钩子纯人脸金句，同步完成竖版海军蓝视觉升级、0.40s 黑屏过渡与右下角双行名片包装。

> **详细视觉参数、选句红线与历史踩坑清单**见 [references/spec_and_pitfalls.md](./references/spec_and_pitfalls.md)。

## 固定资源与身份

- **226视频群（每日发布群）**：`oc_722ff82a533718487c15ada838e0884b`（王磊/钉大 `ou_db3bad6668c5f077ee4f449758c7c3b1`）
- **内容小分队（汤爱学复核群）**：`oc_d49775cef6a606b893cdec743875be02`（汤爱学 `ou_e9a6dd9bd4ab1b8d65452635ef70c953`）
- **飞书云盘上传目录**：`GXaJfPeLdl93n2dllJMcMP8vnHg`
- **定稿方案主文档**：`https://epndqwwg0a.feishu.cn/docx/Y3ZBd3RkUo7cArx35wKcyfgznwD`
- **本地 ASR 与音量波形工具**（任选本机已安装路径）：
  - `$HOME/.gemini/config/plugins/migrated-settings/skills/切片视频剪辑/tools/{asr_all.py,rms}`
  - `$HOME/.claude/skills/切片视频剪辑/tools/{asr_all.py,rms}`
- **本 skill 渲染器与脚本**：`scripts/hook_render`（源码 `scripts/hook_render.swift`；首次使用若无二进制则先运行 `scripts/build.sh` 编译）、`scripts/inspect_clip.swift`、`scripts/dump_qc_sheets.swift`

> **沙箱与 CLI 铁律**：
> - `lark-cli`、`hook_render`、`asr_all.py`、`rms` 及调用 AVFoundation 的 Swift 脚本均需 `BypassSandbox: true`。
> - `lark-cli drive +download` / `+upload` 必须先 `cd` 到目标目录，传相对路径 `./<filename>`。
> - `lark-cli im +messages-send` 含 `<at>` 时**必须用 `--text`**（禁用 `--markdown`），发完立刻回读验证。

---

## 8 步标准执行流程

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
  - **零红线**：不碰当下行情（「今天/最近/今年/大盘几星」）、不预测涨跌、不提具体组合/产品/平台名、不报收益率数字、不制造焦虑标题党。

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

### 第 7 步：独立 AI 交叉复核（人工确认前必跑，不绑定固定模型）
为了避免剪辑 AI 的“预期偏差”，在上传发给用户确认前，**自动选择另一位独立复核者**对真实质检图与波形数据做只读挑刺审查。

1. **自动探测与选择复核者（按优先级降级，兼容不同同事电脑环境）**：
   - **第一优先（`agent-cast`）**：若本机装有 `agent-cast`，先跑 `cast.py show`（未初始化时先跑 `cast.py setup`）扫描本机已安装的其他 AI 助手，自动选取**与当前主助手不同模型家族、且支持看图**的助手（调用时带 `--me <自身名>` 防调到自己）。
   - **第二优先（其他本地 CLI）**：若未装 `agent-cast`，探测本机已安装且与当前主助手不同的 AI CLI（如 `claude`、`codex`、`gemini` 等），以只读方式传入质检素材复核。
   - **第三兜底（独立新上下文子代理）**：若同事电脑仅装了当前这一种 AI，或外部 AI 超时/额度不足，则自动降级为**零作者上下文的独立只读子代理**（只给质检图片、数值与核查清单，以陌生质检员视角独立审查），不阻塞出片。
   - **透明标注**：无论走哪一档，必须在第 8 步汇报中明确写明本次实际复核方式（例如「跨模型复核（Claude）」「跨模型复核（Codex）」「独立新上下文复核」「外部复核超时，仅完成自检」）。
2. **必须递交的真实核查包（禁止只传文字摘要）**：
   - 选定开头句原文、原片起止秒数、成片总时长、`rms` 句末 20ms 波形输出；
   - 封面后第 1 帧（`qc_v/start_03_0.100s.png`、`qc_h/start_03_0.100s.png`）；
   - 过渡段逐帧拼图（`trans_sheet_v.jpg`、`trans_sheet_h.jpg`）；
   - 第 7 秒右下角名片放大特写（`credit_closeup_v.png`、`credit_closeup_h.png`）；
   - 若正片含 PPT，附 1 帧竖版 PPT＋字幕截图。
3. **复核边界（只审 6 类客观硬伤，不推翻定稿方案）**：
   - 直接套用 [references/spec_and_pitfalls.md](./references/spec_and_pitfalls.md) 第四节的「标准复核提示词模板」。
   - 仅核查：① 封面闪帧/首帧残留字；② 选句红线/非纯人脸/前 15 秒内；③ 尾音吞字或 >0.1s 静音拖尾；④ 过渡淡出字幕残留或淡入画面接缝/断臂/焦段跳变；⑤ 名片中心灰点/方块硬边/模糊或压字幕；⑥ 横竖版时长或规格不一致。
   - 明确禁止复核 AI 重新讨论已定稿配色、字号、REC 框样式或主观选句偏好。
4. **自动返工上限**：
   - 复核发现客观硬伤 → 自动修复并重出（文件名顺延 `-v2`/`-v3`）→ 重新跑第 6 步质检并交复核 AI 复验；
   - **最多自动返工 2 轮**；若 2 轮后仍有分歧或未解决项，停止循环，把成片与复核 AI 的原始意见一并呈报给用户拍板。

### 第 8 步：上传云盘 → 用户确认 → 按指令发复核/发群
1. 清理 `out/*.sb-*` 临时文件，`cd out` 后上传横竖版到 `GXaJfPeLdl93n2dllJMcMP8vnHg`（若有返工版本，文件名加 `-v2`/`-v3` 区分）。
2. **先发给丽丽确认**（严禁未经确认直接发任何飞书群！）：提供飞书链接、本地 `file://` 路径、选定开头句与时长、质检结论，以及**交叉复核结论**（复核方、是否通过、若已自动返工注明修改项与最终版本）。
3. 收到明确指令后再发送：
   - 发复核：**内容小分队**（`oc_d49775cef6a606b893cdec743875be02`）`--text` `@汤爱学`；
   - 发上线：**226视频群**（`oc_722ff82a533718487c15ada838e0884b`）`--text` `@王磊`。
