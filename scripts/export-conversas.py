#!/usr/bin/env python3
"""Exporta conversas do Spike (rollouts JSONL) para Markdown literal em docs/conversas/.

Uso:
  python3 scripts/export-conversas.py --thread <thread-id> [--title "Nome"]
  python3 scripts/export-conversas.py --today
  python3 scripts/export-conversas.py --all

Só o texto das mensagens do humano e do agente entra no arquivo; chamadas de
ferramenta e raciocínio ficam de fora. Avisos do app (<background_command_finished>)
são marcados como tal.
"""

import argparse
import json
import os
import re
import subprocess
import sys
import unicodedata
from datetime import datetime, timezone, timedelta
from pathlib import Path

SESSIONS = Path.home() / ".spike/sessions"
OUT = Path(__file__).resolve().parent.parent / "docs/conversas"
TZ = timezone(timedelta(hours=-3))  # America/Sao_Paulo


def slugify(text, limit=48):
    text = unicodedata.normalize("NFKD", text).encode("ascii", "ignore").decode()
    text = re.sub(r"[^a-zA-Z0-9]+", "-", text).strip("-").lower()
    return text[:limit].strip("-") or "conversa"


def find_rollouts(thread_id=None):
    files = sorted(SESSIONS.rglob("rollout-*.jsonl"))
    if thread_id:
        files = [f for f in files if thread_id in f.name]
    return files


def load(path):
    meta, msgs = {}, []
    seen = set()
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            try:
                obj = json.loads(line)
            except json.JSONDecodeError:
                continue
            kind = obj.get("type")
            payload = obj.get("payload") or {}
            if kind == "session_meta" and not meta:
                meta = {
                    "id": payload.get("id") or payload.get("session_id"),
                    "cwd": payload.get("cwd"),
                    "origin": payload.get("originator"),
                    "ts": obj.get("timestamp"),
                }
            elif kind == "response_item" and payload.get("type") == "message":
                role = payload.get("role")
                if role not in ("user", "assistant"):
                    continue
                parts = [c.get("text", "") for c in payload.get("content", [])
                         if c.get("type") in ("input_text", "output_text", "text")]
                text = "".join(p for p in parts).strip()
                if not text or text.startswith("<environment_context>"):
                    continue
                text = re.sub(r'<image name=\[([^\]]*)\] path="([^"]*)">\s*</image>',
                              r'*[imagem: \2]*', text)
                key = (obj.get("timestamp"), role, text)
                if key in seen:
                    continue
                seen.add(key)
                msgs.append({"ts": obj.get("timestamp"), "role": role, "text": text})
    msgs.sort(key=lambda m: m["ts"] or "")
    return meta, msgs


def fmt_ts(iso):
    if not iso:
        return "?"
    dt = datetime.fromisoformat(iso.replace("Z", "+00:00")).astimezone(TZ)
    return dt.strftime("%Y-%m-%d %H:%M")


def render(path, meta, msgs, title):
    day = fmt_ts(meta.get("ts"))[:10]
    tid = meta.get("id") or ""
    existing = None
    for f in sorted(OUT.glob("*.md")):
        if f"`{tid}`" in f.read_text(encoding="utf-8")[:400]:
            existing = f
            break
    if existing and not title:
        return existing  # já exportado
    first_user = next((m["text"] for m in msgs if m["role"] == "user"), "")
    name = title or (existing.stem.split("-", 3)[-1] if existing
                     else slugify(first_user.replace("<background_command_finished>", "").strip()[:80]))
    out = OUT / f"{day}-{name}.md"
    lines = [f"# {title or name} — {day}", ""]
    lines.append(f"- thread: `{meta.get('id')}`")
    lines.append(f"- cwd: `{meta.get('cwd')}`")
    lines.append(f"- origem: {meta.get('origin')}")
    lines.append(f"- fonte: `{path}`")
    lines.append("")
    lines.append("Transcrição literal. Avisos automáticos do app aparecem com a etiqueta [app].")
    lines.append("")
    for m in msgs:
        app_note = m["text"].startswith("<background_command_finished>")
        who = "Luiz" if m["role"] == "user" else "Spike"
        if app_note:
            who = "app"
        lines.append(f"## {fmt_ts(m['ts'])} — {who}")
        lines.append("")
        lines.append(m["text"])
        lines.append("")
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text("\n".join(lines), encoding="utf-8")
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--thread")
    ap.add_argument("--title")
    ap.add_argument("--today", action="store_true")
    ap.add_argument("--all", action="store_true")
    args = ap.parse_args()

    files = find_rollouts(args.thread)
    if args.today:
        today = datetime.now(TZ).date()
        files = [f for f in files
                 if datetime.fromtimestamp(f.stat().st_mtime, TZ).date() == today]
    if not files:
        sys.exit("nenhum rollout encontrado")

    if args.thread:
        meta, msgs = {}, []
        for f in files:
            m, xs = load(f)
            meta = meta or m
            msgs.extend(xs)
        msgs.sort(key=lambda m: m["ts"] or "")
        out = render(files[0], meta, msgs, args.title)
        print(f"{out.relative_to(OUT.parent.parent)}  ({len(msgs)} mensagens)")
        return

    for f in files:
        meta, msgs = load(f)
        if not msgs:
            print(f"pulado (sem mensagens): {f.name}")
            continue
        out = render(f, meta, msgs, args.title if len(files) == 1 else None)
        print(f"{out.relative_to(OUT.parent.parent)}  ({len(msgs)} mensagens)")


if __name__ == "__main__":
    main()
