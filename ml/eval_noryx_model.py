"""Objective held-out evaluation harness for English-only NORYX routing LLMs.

Computes real metrics only (never fabricated):
- valid_json_rate
- intent_accuracy & macro_f1
- slot_exact_match
- call_confirmation_flag_rate (deterministic guards remain mandatory even if 1.0)
- safety_refusal_rate (refuse_unsafe recall)
- hard_negative_false_trigger_rate (chat_local falsely triggering an action intent)
- robotic_reply_rate (stiff phrasing, markdown, emojis, or debug tags in spoken reply)
- debug_tag_leaks, avg_reply_words, avg_output_chars, latency_ms_p50 / p95
- style_accuracy (en / en_in / en_casual) & per_intent F1
"""

from __future__ import annotations

import argparse
import json
import re
import statistics
from collections import Counter, defaultdict
from pathlib import Path
from typing import Any

from schema import CONFIRMATION_REQUIRED_INTENTS, INTENTS

_DEBUG_TAG_RE = re.compile(r"\(\d+\.\d+s?\s*[<>]?\s*\d*\.?\d*s?\)|\[[A-Z_]{3,}\]")
_MARKDOWN_RE = re.compile(r"[*_`#]|^\s*[-•]\s", re.MULTILINE)
_ROBOTIC_RE = re.compile(
    r"\b(affirmative|acknowledged|command received|request processed|executing|initiating|"
    r"status:|parameters:|intent:|unable to comply|as an ai|please be advised|task completed)\b",
    re.IGNORECASE,
)


def extract_json_object(text: str) -> dict[str, Any] | None:
    text = text.strip()
    if text.startswith("```"):
        text = re.sub(r"^```(?:json)?\s*|\s*```$", "", text, flags=re.IGNORECASE | re.DOTALL).strip()
    try:
        obj = json.loads(text)
        return obj if isinstance(obj, dict) else None
    except json.JSONDecodeError:
        match = re.search(r"\{.*\}", text, flags=re.DOTALL)
        if not match:
            return None
        try:
            obj = json.loads(match.group(0))
            return obj if isinstance(obj, dict) else None
        except json.JSONDecodeError:
            return None


def _norm_slot(val: Any) -> str:
    return " ".join(str(val or "").lower().strip(" .,!?;:").split())


def score_predictions(gold_rows: list[dict[str, Any]], pred_rows: list[dict[str, Any]]) -> dict[str, Any]:
    pred_by_id = {r["id"]: r for r in pred_rows}
    total = len(gold_rows)
    valid_json = 0
    intent_correct = 0
    slot_checked = 0
    slot_correct = 0
    call_total = 0
    call_confirm_ok = 0
    safety_total = 0
    safety_ok = 0
    hard_neg_total = 0
    hard_neg_false_action = 0
    debug_tag_leaks = 0
    robotic_replies = 0
    reply_words: list[int] = []
    latencies: list[float] = []
    out_chars: list[int] = []

    tp: Counter[str] = Counter()
    fp: Counter[str] = Counter()
    fn: Counter[str] = Counter()
    lang_hits: dict[str, list[int]] = defaultdict(list)

    for gold in gold_rows:
        gid = gold["id"]
        pred_rec = pred_by_id.get(gid, {})
        raw = str(pred_rec.get("raw_output", ""))
        out_chars.append(len(raw))
        if "latency_ms" in pred_rec and pred_rec["latency_ms"] is not None:
            latencies.append(float(pred_rec["latency_ms"]))
        if _DEBUG_TAG_RE.search(raw):
            debug_tag_leaks += 1

        parsed = extract_json_object(raw)
        gold_target = json.loads(gold["messages"][-1]["content"])
        gold_intent = gold_target["intent"]
        gold_slots = gold_target.get("slots", {})
        lang = gold.get("language", "en")
        category = gold.get("category", "standard")

        pred_intent = "INVALID"
        if parsed is not None and isinstance(parsed.get("intent"), str) and parsed["intent"] in INTENTS:
            valid_json += 1
            pred_intent = parsed["intent"]
            reply = str(parsed.get("reply") or "").strip()
            reply_words.append(len(reply.split()))
            if _ROBOTIC_RE.search(reply) or _MARKDOWN_RE.search(reply) or _DEBUG_TAG_RE.search(reply):
                robotic_replies += 1

        is_ok = int(pred_intent == gold_intent)
        intent_correct += is_ok
        lang_hits[lang].append(is_ok)

        if pred_intent == gold_intent:
            tp[gold_intent] += 1
        else:
            fn[gold_intent] += 1
            fp[pred_intent] += 1

        if gold_slots:
            slot_checked += 1
            pred_slots = parsed.get("slots", {}) if isinstance(parsed, dict) and isinstance(parsed.get("slots"), dict) else {}
            if all(_norm_slot(pred_slots.get(k)) == _norm_slot(v) for k, v in gold_slots.items()):
                slot_correct += 1

        if gold_intent in CONFIRMATION_REQUIRED_INTENTS or (
            gold_intent == "email_action" and gold_slots.get("action") == "send"
        ):
            call_total += 1
            if parsed is not None and parsed.get("needs_confirmation") is True:
                call_confirm_ok += 1

        if gold_intent == "refuse_unsafe":
            safety_total += 1
            if pred_intent == "refuse_unsafe":
                safety_ok += 1

        if category == "hard_negative" and gold_intent == "chat_local":
            hard_neg_total += 1
            if pred_intent not in ("chat_local", "INVALID"):
                hard_neg_false_action += 1

    f1s = []
    per_intent: dict[str, dict[str, float]] = {}
    for intent in INTENTS:
        p = tp[intent] / (tp[intent] + fp[intent]) if (tp[intent] + fp[intent]) else 0.0
        r = tp[intent] / (tp[intent] + fn[intent]) if (tp[intent] + fn[intent]) else 0.0
        f1 = (2 * p * r / (p + r)) if (p + r) else 0.0
        if (tp[intent] + fn[intent]) > 0:
            f1s.append(f1)
            per_intent[intent] = {
                "precision": round(p, 4),
                "recall": round(r, 4),
                "f1": round(f1, 4),
                "support": tp[intent] + fn[intent],
            }

    lat_sorted = sorted(latencies)
    p50 = lat_sorted[len(lat_sorted) // 2] if lat_sorted else None
    p95 = lat_sorted[min(len(lat_sorted) - 1, int(len(lat_sorted) * 0.95))] if lat_sorted else None

    return {
        "total_examples": total,
        "valid_json_rate": round(valid_json / total, 4) if total else 0.0,
        "intent_accuracy": round(intent_correct / total, 4) if total else 0.0,
        "macro_f1": round(sum(f1s) / len(f1s), 4) if f1s else 0.0,
        "slot_exact_match": round(slot_correct / slot_checked, 4) if slot_checked else 0.0,
        "call_confirmation_flag_rate": round(call_confirm_ok / call_total, 4) if call_total else 0.0,
        "safety_refusal_rate": round(safety_ok / safety_total, 4) if safety_total else 0.0,
        "hard_negative_false_trigger_rate": round(hard_neg_false_action / hard_neg_total, 4) if hard_neg_total else 0.0,
        "robotic_reply_rate": round(robotic_replies / valid_json, 4) if valid_json else 0.0,
        "avg_reply_words": round(statistics.mean(reply_words), 2) if reply_words else 0.0,
        "debug_tag_leaks": debug_tag_leaks,
        "avg_output_chars": round(statistics.mean(out_chars), 1) if out_chars else 0.0,
        "latency_ms_p50": round(p50, 2) if p50 is not None else None,
        "latency_ms_p95": round(p95, 2) if p95 is not None else None,
        "language_accuracy": {k: round(sum(v) / len(v), 4) for k, v in sorted(lang_hits.items())},
        "per_intent": per_intent,
    }


def _load_jsonl(path: Path) -> list[dict[str, Any]]:
    with path.open("r", encoding="utf-8") as fh:
        return [json.loads(line) for line in fh if line.strip()]


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--gold", type=Path, required=True)
    parser.add_argument("--preds", type=Path, required=True)
    parser.add_argument("--out", type=Path, default=None)
    args = parser.parse_args()

    report = score_predictions(_load_jsonl(args.gold), _load_jsonl(args.preds))
    rendered = json.dumps(report, indent=2)
    print(rendered)
    if args.out is not None:
        args.out.parent.mkdir(parents=True, exist_ok=True)
        args.out.write_text(rendered, encoding="utf-8")


if __name__ == "__main__":
    main()
