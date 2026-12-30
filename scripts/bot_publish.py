#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
slice-hook-opener 机器人发布与复核监听脚本（统一使用「直播小助理」live-poster-bot）

子命令:
  send-review       发内容小分队 @汤爱学 复核，并写入待放行状态文件 pending_<episode>.json
  check-and-publish 轮询内容小分队，监测到汤爱学/范丽丽回复 OK/没问题 后自动发 226 视频群 @王磊
  publish-now       直接由「直播小助理」按固定模板发 226 视频群 @王磊（防重复 + 发后回读核验）

所有群消息均按 App ID (cli_a94b5144b1381cb3) 从 lark-cli profile list 自动匹配本机配置名
（如本机 live-poster-bot、公用机「直播小助手」），统一使用 --as bot 与该应用专属 open_id，
严禁混用默认 user profile 的 open_id。
"""
import argparse
import datetime as dt
import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path
from typing import Optional

BOT_APP_ID = "cli_a94b5144b1381cb3"
BOT_MEMBER_ID = "ou_f73cae707ad02cee867b88b7b8b82b3c"
_RESOLVED_PROFILE: Optional[str] = None

CHAT_REVIEW = "oc_d49775cef6a606b893cdec743875be02"   # 内容小分队
CHAT_VIDEO = "oc_722ff82a533718487c15ada838e0884b"    # 226视频群

# 以下 open_id 均为「直播小助理」(cli_a94b5144b1381cb3) 应用专属值
OPENID_WANG_LEI = "ou_8db9edde1a049486248c9321db13e9f9"     # 王磊（钉大）
OPENID_TANG = "ou_ba13d1b5e4101351b7d15ba7a7b3729e"         # 汤爱学
OPENID_FAN = "ou_fadeb61d474cca81b5198851d5b05c5c"          # 范丽丽
REVIEWERS = {OPENID_TANG: "汤爱学", OPENID_FAN: "范丽丽"}

DEFAULT_STATE_DIR = os.path.expanduser("~/.gemini/antigravity/scratch/slice-hook-samples/state")

NEG_WORDS = ("改", "换", "重", "不行", "有问题", "先别", "等等", "不对", "奇怪", "取消", "暂停", "撤回", "删")
POS_RE = re.compile(r"(^|[\s，,。！!、])(ok|OK|Ok|没问题|没有问题|可以|通过|行|发吧|发群|确认)([\s，,。！!、～~哈啦呀]|$)")


def find_lark_cli() -> str:
    cli = shutil.which("lark-cli")
    if cli:
        return cli
    for cand in (
        os.path.expanduser("~/.npm-global/bin/lark-cli"),
        "/opt/homebrew/bin/lark-cli",
        "/usr/local/bin/lark-cli",
    ):
        if os.path.isfile(cand) and os.access(cand, os.X_OK):
            return cand
    raise RuntimeError("未找到 lark-cli，请先安装并配置直播小助理机器人 profile（App ID: cli_a94b5144b1381cb3）")


def resolve_bot_profile(explicit: Optional[str] = None) -> str:
    """按 App ID 自动从 `lark-cli profile list` 解析本机机器人配置名（并缓存）。"""
    global _RESOLVED_PROFILE
    if explicit:
        _RESOLVED_PROFILE = explicit
        return explicit
    env_p = os.environ.get("SLICE_BOT_PROFILE", "").strip()
    if env_p:
        _RESOLVED_PROFILE = env_p
        return env_p
    if _RESOLVED_PROFILE:
        return _RESOLVED_PROFILE

    cli = find_lark_cli()
    res = subprocess.run([cli, "profile", "list"], capture_output=True, text=True, check=False)
    out = res.stdout.strip()
    if res.returncode != 0:
        raise RuntimeError(f"lark-cli profile list 失败 (rc={res.returncode}): {res.stderr.strip() or out}")
    idx = out.find("[")
    if idx < 0:
        raise RuntimeError(f"lark-cli profile list 输出非 JSON 列表: {out}")
    profiles = json.loads(out[idx:])
    for item in profiles:
        if item.get("appId") == BOT_APP_ID or item.get("app_id") == BOT_APP_ID:
            name = item.get("name", "")
            if name:
                _RESOLVED_PROFILE = name
                return name
    raise RuntimeError(
        f"在 `lark-cli profile list` 中未找到 App ID 为 {BOT_APP_ID} 的直播小助理机器人配置，"
        f"请先配置后再运行（或通过 --profile / SLICE_BOT_PROFILE 指定）。"
    )


def run_lark(args: list[str]) -> dict:
    cli = find_lark_cli()
    profile = resolve_bot_profile()
    cmd = [cli, "--profile", profile, *args]
    res = subprocess.run(cmd, capture_output=True, text=True, check=False)
    out = res.stdout.strip()
    if res.returncode != 0:
        raise RuntimeError(f"lark-cli 失败 (rc={res.returncode}): {res.stderr.strip() or out}")
    idx = out.find("{")
    if idx < 0:
        raise RuntimeError(f"lark-cli 输出非 JSON: {out}")
    data = json.loads(out[idx:])
    if not data.get("ok"):
        raise RuntimeError(f"lark-cli 返回错误: {json.dumps(data, ensure_ascii=False)}")
    return data


def build_post_content(mention_id: str, mention_name: str, body_text: str) -> str:
    payload = {
        "zh_cn": {
            "title": "",
            "content": [[
                {"tag": "at", "user_id": mention_id, "user_name": mention_name},
                {"tag": "text", "text": body_text},
            ]],
        }
    }
    return json.dumps(payload, ensure_ascii=False)


def build_review_body(case: str, episode: str, title: str, v_url: str, h_url: str,
                      hook: str, hook_dur: str, body_only: bool) -> str:
    lines = [
        f" 汤，今天要发的《{episode}.{title}》横竖版剪好了，麻烦帮忙复核下（没问题请直接回复 OK，小助理将自动发到 226 视频群）：",
        "",
        "1. 竖版：",
        v_url,
        "",
        "2. 横版：",
        h_url,
    ]
    if not body_only and hook:
        lines.extend(["", f"本条前置开头句（{hook_dur}秒）：「{hook}」。"])
    if case == "B":
        lines.append("说明：本视频由于内容原因，无法精选出比较高质量的金句，建议使用原视频。")
    return "\n".join(lines)


def build_publish_body(case: str, episode: str, title: str, v_url: str, h_url: str,
                       hook: str, hook_dur: str, body_only: bool) -> str:
    lines = [
        f" 钉大，今天要发的《{episode}.{title}》横竖版剪好了，请查收：",
        "",
        "1. 竖版：",
        v_url,
        "",
        "2. 横版：",
        h_url,
    ]
    if not body_only and hook:
        lines.extend(["", f"本条前置开头句（{hook_dur}秒）：「{hook}」。"])
    if case == "B":
        lines.append("说明：本视频由于内容原因，无法精选出比较高质量的金句，建议使用原视频。")
    return "\n".join(lines)


def verify_sent_message(chat_id: str, msg_id: str, expected_mention_id: str) -> dict:
    data = run_lark(["im", "+chat-messages-list", "--as", "bot", "--chat-id", chat_id, "--page-size", "5", "--format", "json"])
    for m in data.get("data", {}).get("messages", []):
        if m.get("message_id") == msg_id:
            sender = m.get("sender", {})
            if sender.get("sender_type") != "app":
                raise RuntimeError(f"发送者核验失败：期望 app，实际为 {sender}")
            mention_ids = {x.get("id") for x in m.get("mentions", [])}
            if expected_mention_id not in mention_ids:
                raise RuntimeError(f"@成员核验失败：未找到 {expected_mention_id}，实际为 {mention_ids}")
            return m
    raise RuntimeError(f"回读未找到刚发送的消息 {msg_id}")


def parse_msg_time(ts_str: str) -> dt.datetime:
    ts_str = (ts_str or "").strip()
    for fmt in ("%Y-%m-%d %H:%M:%S", "%Y-%m-%d %H:%M"):
        try:
            return dt.datetime.strptime(ts_str, fmt)
        except ValueError:
            pass
    return dt.datetime.min


def strip_mentions(text: str) -> str:
    return re.sub(r"@[^\s@]+", " ", text or "").strip()


def classify_reply(raw_text: str) -> str:
    """返回 'approve' / 'revise' / 'ignore'"""
    clean = strip_mentions(raw_text)
    if not clean:
        return "ignore"
    if any(w in clean for w in NEG_WORDS):
        return "revise"
    if POS_RE.search(clean):
        return "approve"
    return "ignore"


def state_path(state_dir: str, episode: str) -> Path:
    Path(state_dir).mkdir(parents=True, exist_ok=True)
    return Path(state_dir) / f"pending_{episode}.json"


def send_post(chat_id: str, mention_id: str, mention_name: str, body: str, dry_run: bool) -> tuple[str, str]:
    content = build_post_content(mention_id, mention_name, body)
    profile = resolve_bot_profile()
    if dry_run:
        print(f"[DRY-RUN] chat={chat_id} profile={profile} as=bot mention=@{mention_name}({mention_id})")
        print(body)
        return "DRY_RUN_MSG_ID", dt.datetime.now().strftime("%Y-%m-%d %H:%M:%S")
    resp = run_lark([
        "im", "+messages-send", "--as", "bot",
        "--chat-id", chat_id,
        "--msg-type", "post",
        "--content", content,
    ])
    d = resp.get("data", {})
    msg_id = d.get("message_id", "")
    create_time = d.get("create_time", "") or dt.datetime.now().strftime("%Y-%m-%d %H:%M:%S")
    verify_sent_message(chat_id, msg_id, mention_id)
    return msg_id, create_time


def cmd_send_review(args: argparse.Namespace) -> None:
    sp = state_path(args.state_dir, args.episode)
    if sp.exists() and not args.force:
        old = json.loads(sp.read_text(encoding="utf-8"))
        if old.get("status") == "published":
            raise RuntimeError(f"{args.episode} 期已发布至 226 视频群 (msg_id={old.get('publish_msg_id')})，拒绝重复发送。如需重发请加 --force。")

    body = build_review_body(
        case=args.case,
        episode=args.episode,
        title=args.title,
        v_url=args.v_url,
        h_url=args.h_url,
        hook=args.hook or "",
        hook_dur=args.hook_dur or "",
        body_only=args.body_only,
    )
    msg_id, create_time = send_post(CHAT_REVIEW, OPENID_TANG, "汤爱学", body, args.dry_run)
    if not args.dry_run:
        rec = {
            "episode": args.episode,
            "title": args.title,
            "case": args.case,
            "v_url": args.v_url,
            "h_url": args.h_url,
            "hook": args.hook or "",
            "hook_dur": args.hook_dur or "",
            "body_only": args.body_only,
            "review_chat_id": CHAT_REVIEW,
            "review_msg_id": msg_id,
            "review_time": create_time,
            "status": "waiting_review",
        }
        sp.write_text(json.dumps(rec, ensure_ascii=False, indent=2), encoding="utf-8")
        print(f"OK sent review msg_id={msg_id} time={create_time} state={sp}")


def cmd_check_and_publish(args: argparse.Namespace) -> None:
    sdir = Path(args.state_dir)
    if not sdir.exists():
        print("NO_PENDING_STATE_DIR")
        return
    pendings = sorted(sdir.glob("pending_*.json"))
    waiting = []
    for p in pendings:
        try:
            rec = json.loads(p.read_text(encoding="utf-8"))
        except Exception:
            continue
        if rec.get("status") == "waiting_review":
            waiting.append((p, rec))

    # 即使没有待审任务也验证一次 bot 读群连通性（dry-run 烟测用）
    data = run_lark(["im", "+chat-messages-list", "--as", "bot", "--chat-id", CHAT_REVIEW, "--page-size", "30", "--format", "json"])
    msgs = data.get("data", {}).get("messages", [])
    if not waiting:
        print(f"OK no waiting_review tasks (read {len(msgs)} msgs from 内容小分队 via {resolve_bot_profile()})")
        return

    # 按时间升序处理回复
    msgs_asc = list(reversed(msgs))
    for p, rec in waiting:
        rev_id = rec.get("review_msg_id", "")
        rev_dt = parse_msg_time(rec.get("review_time", ""))
        ep = str(rec.get("episode", ""))
        matched = None
        decision = None

        for m in msgs_asc:
            mid = m.get("message_id", "")
            if mid == rev_id or m.get("deleted"):
                continue
            sender = m.get("sender", {})
            sid = sender.get("id", "")
            if sid not in REVIEWERS:
                continue
            mdt = parse_msg_time(m.get("create_time", ""))
            reply_to = m.get("reply_to", "")
            text = m.get("content", "")
            mention_ids = {x.get("id") for x in m.get("mentions", [])}

            is_related = (
                (reply_to and reply_to == rev_id)
                or (mdt >= rev_dt and (BOT_MEMBER_ID in mention_ids or (ep and ep in text)))
            )
            if not is_related:
                continue

            verdict = classify_reply(text)
            if verdict in ("approve", "revise"):
                matched = m
                decision = verdict
                break

        if not matched:
            print(f"WAITING {ep} (review_msg_id={rev_id}): 暂未监测到放行回复")
            continue

        who = REVIEWERS.get(matched["sender"]["id"], matched["sender"]["id"])
        reply_text = matched.get("content", "")
        if decision == "revise":
            print(f"NEEDS_REVISION {ep}: {who} 回复「{reply_text}」 -> 不发 226 视频群，请按反馈修改")
            if not args.dry_run:
                rec["status"] = "needs_revision"
                rec["revision_by"] = who
                rec["revision_text"] = reply_text
                rec["revision_msg_id"] = matched.get("message_id", "")
                p.write_text(json.dumps(rec, ensure_ascii=False, indent=2), encoding="utf-8")
            continue

        # approve -> 自动由直播小助理发 226 视频群 @王磊
        body = build_publish_body(
            case=rec["case"],
            episode=rec["episode"],
            title=rec["title"],
            v_url=rec["v_url"],
            h_url=rec["h_url"],
            hook=rec.get("hook", ""),
            hook_dur=rec.get("hook_dur", ""),
            body_only=bool(rec.get("body_only")),
        )
        print(f"APPROVED {ep}: {who} 回复「{reply_text}」 -> 准备发 226 视频群 @王磊")
        pub_id, pub_time = send_post(CHAT_VIDEO, OPENID_WANG_LEI, "王磊", body, args.dry_run)
        if not args.dry_run:
            rec["status"] = "published"
            rec["approved_by"] = who
            rec["approved_msg_id"] = matched.get("message_id", "")
            rec["approved_text"] = reply_text
            rec["publish_msg_id"] = pub_id
            rec["publish_time"] = pub_time
            p.write_text(json.dumps(rec, ensure_ascii=False, indent=2), encoding="utf-8")
            print(f"OK PUBLISHED {ep} -> 226视频群 msg_id={pub_id} time={pub_time}")


def cmd_publish_now(args: argparse.Namespace) -> None:
    sp = state_path(args.state_dir, args.episode)
    if sp.exists() and not args.force:
        old = json.loads(sp.read_text(encoding="utf-8"))
        if old.get("status") == "published":
            raise RuntimeError(f"{args.episode} 期已发布至 226 视频群 (msg_id={old.get('publish_msg_id')})，拒绝重复发送。如需重发请加 --force。")

    body = build_publish_body(
        case=args.case,
        episode=args.episode,
        title=args.title,
        v_url=args.v_url,
        h_url=args.h_url,
        hook=args.hook or "",
        hook_dur=args.hook_dur or "",
        body_only=args.body_only,
    )
    msg_id, create_time = send_post(CHAT_VIDEO, OPENID_WANG_LEI, "王磊", body, args.dry_run)
    if not args.dry_run:
        rec = {
            "episode": args.episode,
            "title": args.title,
            "case": args.case,
            "v_url": args.v_url,
            "h_url": args.h_url,
            "hook": args.hook or "",
            "hook_dur": args.hook_dur or "",
            "body_only": args.body_only,
            "publish_chat_id": CHAT_VIDEO,
            "publish_msg_id": msg_id,
            "publish_time": create_time,
            "status": "published",
        }
        sp.write_text(json.dumps(rec, ensure_ascii=False, indent=2), encoding="utf-8")
        print(f"OK published msg_id={msg_id} time={create_time} state={sp}")


def add_common_clip_args(p: argparse.ArgumentParser) -> None:
    p.add_argument("--episode", required=True)
    p.add_argument("--title", required=True)
    p.add_argument("--case", choices=["A", "B"], default="A")
    p.add_argument("--v-url", required=True)
    p.add_argument("--h-url", required=True)
    p.add_argument("--hook", default="")
    p.add_argument("--hook-dur", default="")
    p.add_argument("--body-only", action="store_true")
    p.add_argument("--state-dir", default=DEFAULT_STATE_DIR)
    p.add_argument("--profile", default=None, help="可选：显式指定机器人 profile 名，默认按 App ID 自动匹配")
    p.add_argument("--force", action="store_true")
    p.add_argument("--dry-run", action="store_true")


def main() -> None:
    ap = argparse.ArgumentParser(description="slice-hook-opener 直播小助理发复核与自动放行脚本")
    sub = ap.add_subparsers(dest="cmd", required=True)

    p_rev = sub.add_parser("send-review")
    add_common_clip_args(p_rev)
    p_rev.set_defaults(func=cmd_send_review)

    p_chk = sub.add_parser("check-and-publish")
    p_chk.add_argument("--state-dir", default=DEFAULT_STATE_DIR)
    p_chk.add_argument("--profile", default=None, help="可选：显式指定机器人 profile 名，默认按 App ID 自动匹配")
    p_chk.add_argument("--dry-run", action="store_true")
    p_chk.set_defaults(func=cmd_check_and_publish)

    p_pub = sub.add_parser("publish-now")
    add_common_clip_args(p_pub)
    p_pub.set_defaults(func=cmd_publish_now)

    args = ap.parse_args()
    if getattr(args, "profile", None):
        resolve_bot_profile(args.profile)
    args.func(args)


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        sys.exit(1)
