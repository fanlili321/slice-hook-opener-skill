#!/usr/bin/env bash
set -euo pipefail

# 用法:
#   cross_review.sh <work_dir> <prompt_file> [--me <gemini|claude|codex|antigravity>] [--to <member>] [--dry-run]
#
# 功能:
#   全自动调用本机「非当前主助手」的其他 AI 执行只读看图复核（不绑定固定模型）。
#   调度策略:
#     - 若提示词含本地图片路径: 优先直调原生支持看图的 AI CLI (codex 自动挂载 -i / claude Read / gemini) -> 失败兜底 agent-cast -> 退出码 10
#     - 若无图片路径: 优先 agent-cast -> 失败兜底直调其他 AI CLI -> 退出码 10

export PATH="$HOME/.local/bin:$HOME/.npm-global/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"

WORK_DIR=""
PROMPT_FILE=""
ME=""
TO=""
DRY_RUN=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --me)
      ME="${2:-}"
      shift 2
      ;;
    --to)
      TO="${2:-}"
      shift 2
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    -h|--help)
      sed -n '4,11p' "$0"
      exit 0
      ;;
    *)
      if [[ -z "$WORK_DIR" ]]; then
        WORK_DIR="$1"
      elif [[ -z "$PROMPT_FILE" ]]; then
        PROMPT_FILE="$1"
      else
        echo "[cross_review] 多余参数: $1" >&2
        exit 1
      fi
      shift
      ;;
  esac
done

if [[ -z "$WORK_DIR" || -z "$PROMPT_FILE" ]]; then
  echo "Usage: cross_review.sh <work_dir> <prompt_file> [--me <gemini|claude|codex>] [--to <member>] [--dry-run]" >&2
  exit 1
fi

if [[ ! -d "$WORK_DIR" ]]; then
  echo "[cross_review] 工作目录不存在: $WORK_DIR" >&2
  exit 1
fi

if [[ ! -f "$PROMPT_FILE" && !( "$DRY_RUN" -eq 1 && "$PROMPT_FILE" == "/dev/null" ) ]]; then
  echo "[cross_review] 提示词文件不存在: $PROMPT_FILE" >&2
  exit 1
fi

# 标准化自身家族名
ME_LOWER="$(printf '%s' "$ME" | tr '[:upper:]' '[:lower:]')"
CAST_ME="$ME_LOWER"
SELF_CLI="$ME_LOWER"
case "$ME_LOWER" in
  gemini|agy|antigravity)
    CAST_ME="antigravity"
    SELF_CLI="gemini"
    ;;
  claude)
    CAST_ME="claude"
    SELF_CLI="claude"
    ;;
  codex|gpt|openai)
    CAST_ME="codex"
    SELF_CLI="codex"
    ;;
esac

# 检测提示词里是否包含本地图片路径
IMAGE_LIST=()
if [[ -f "$PROMPT_FILE" && "$PROMPT_FILE" != "/dev/null" ]]; then
  while IFS= read -r img; do
    if [[ -n "$img" && -f "$img" ]]; then
      IMAGE_LIST+=("$img")
    fi
  done < <(grep -oE '/[^[:space:]`"'\''<>)]+\.(png|jpg|jpeg|webp)' "$PROMPT_FILE" 2>/dev/null | sort -u || true)
fi

run_direct() {
  local CANDIDATES=(codex claude gemini)
  if [[ -n "$TO" ]]; then
    local ORDERED=("$TO")
    for c in "${CANDIDATES[@]}"; do
      if [[ "$c" != "$TO" ]]; then
        ORDERED+=("$c")
      fi
    done
    CANDIDATES=("${ORDERED[@]}")
  fi

  for cli in "${CANDIDATES[@]}"; do
    # 跳过自身模型家族，避免自己审自己
    if [[ -n "$SELF_CLI" && "$cli" == "$SELF_CLI" ]]; then
      continue
    fi
    if [[ "$cli" != "codex" ]] && ! command -v "$cli" >/dev/null 2>&1; then
      continue
    fi

    case "$cli" in
      claude)
        local CMD_DESC="claude -p --allowedTools \"Read\" --add-dir \"$WORK_DIR\" < \"$PROMPT_FILE\""
        if [[ "$DRY_RUN" -eq 1 ]]; then
          echo "[DRY-RUN] mode=direct reviewer=claude cmd=$CMD_DESC"
          return 0
        fi
        if claude -p --allowedTools "Read" --add-dir "$WORK_DIR" < "$PROMPT_FILE"; then
          echo ""
          echo "[REVIEWER: claude]"
          return 0
        fi
        ;;
      codex)
        local CODEX_BIN=""
        if [[ -x "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex" ]]; then
          CODEX_BIN="/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"
        elif command -v codex >/dev/null 2>&1; then
          CODEX_BIN="$(command -v codex)"
        fi
        if [[ -z "$CODEX_BIN" ]]; then
          continue
        fi
        local IMAGE_ARGS=()
        if [[ ${#IMAGE_LIST[@]} -gt 0 ]]; then
          for img in "${IMAGE_LIST[@]}"; do
            IMAGE_ARGS+=(-i "$img")
          done
        fi
        local CMD_DESC="$CODEX_BIN exec --skip-git-repo-check --sandbox read-only -c approval_policy=\"never\" -C \"$WORK_DIR\" ${IMAGE_ARGS[*]} - < \"$PROMPT_FILE\""
        if [[ "$DRY_RUN" -eq 1 ]]; then
          echo "[DRY-RUN] mode=direct reviewer=codex cmd=$CMD_DESC"
          return 0
        fi
        if "$CODEX_BIN" exec --skip-git-repo-check --sandbox read-only -c approval_policy="never" -C "$WORK_DIR" "${IMAGE_ARGS[@]}" - < "$PROMPT_FILE"; then
          echo ""
          echo "[REVIEWER: codex]"
          return 0
        fi
        ;;
      gemini)
        local CMD_DESC="(cd \"$WORK_DIR\" && gemini -p \"\$(cat \"$PROMPT_FILE\")\")"
        if [[ "$DRY_RUN" -eq 1 ]]; then
          echo "[DRY-RUN] mode=direct reviewer=gemini cmd=$CMD_DESC"
          return 0
        fi
        if (cd "$WORK_DIR" && gemini -p "$(cat "$PROMPT_FILE")"); then
          echo ""
          echo "[REVIEWER: gemini]"
          return 0
        fi
        ;;
    esac
    echo "[cross_review] $cli 调用失败，继续探测下一个可用 AI..." >&2
  done
  return 1
}

run_agent_cast() {
  local CAST_PY=""
  for cand in \
    "$HOME/.gemini/config/plugins/migrated-settings/skills/agent-cast/cast.py" \
    "$HOME/.claude/skills/agent-cast/cast.py" \
    "$HOME/.agents/skills/agent-cast/cast.py"; do
    if [[ -f "$cand" ]]; then
      CAST_PY="$cand"
      break
    fi
  done

  if [[ -n "$CAST_PY" ]] && command -v python3 >/dev/null 2>&1; then
    if [[ ! -f "$HOME/.config/agent-cast/config.json" ]]; then
      if [[ "$DRY_RUN" -eq 1 ]]; then
        echo "[DRY-RUN] 会先执行: python3 \"$CAST_PY\" setup" >&2
      else
        python3 "$CAST_PY" setup >&2 || true
      fi
    fi

    local CAST_ARGS=(run ask "$WORK_DIR" "$PROMPT_FILE")
    if [[ -n "$CAST_ME" && -f "$HOME/.config/agent-cast/config.json" ]]; then
      if python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); m=d.get("members",{}); sys.exit(0 if sys.argv[2] in m else 1)' "$HOME/.config/agent-cast/config.json" "$CAST_ME" 2>/dev/null; then
        CAST_ARGS+=(--me "$CAST_ME")
      fi
    fi
    if [[ -n "$TO" ]]; then
      CAST_ARGS+=(--to "$TO")
    fi

    if [[ "$DRY_RUN" -eq 1 ]]; then
      echo "[DRY-RUN] mode=agent-cast cmd=python3 \"$CAST_PY\" ${CAST_ARGS[*]}"
      return 0
    fi

    if [[ -f "$HOME/.config/agent-cast/config.json" ]]; then
      if python3 "$CAST_PY" "${CAST_ARGS[@]}"; then
        echo ""
        echo "[REVIEWER: agent-cast]"
        return 0
      else
        echo "[cross_review] agent-cast 调用失败..." >&2
      fi
    fi
  fi
  return 1
}

if [[ ${#IMAGE_LIST[@]} -gt 0 ]]; then
  if run_direct; then exit 0; fi
  echo "[cross_review] 直调均失败，尝试兜底 agent-cast..." >&2
  if run_agent_cast; then exit 0; fi
else
  if run_agent_cast; then exit 0; fi
  echo "[cross_review] agent-cast 不可用，尝试直调本机其他 AI CLI..." >&2
  if run_direct; then exit 0; fi
fi

# 第三兜底: 本机无可用外部 AI，交由主助手降级为独立只读子代理
echo "NO_EXTERNAL_AI_FOUND"
exit 10
