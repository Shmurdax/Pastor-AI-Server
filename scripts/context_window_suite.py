#!/usr/bin/env python3
"""Fill many chats with follow-ups and record whether the replies hold up.

Run on don-nordin-test. Each conversation is its own session for
grokbot1@gmail.com. Later turns send the earlier replies back to the model
until the history budget is full.
"""

from __future__ import annotations

import importlib.util
import json
import os
import uuid
from pathlib import Path


ROOT = Path("/workspace/pastor-ai")
OUT = Path(os.environ.get("CONTEXT_SUITE_OUT", "/tmp/context_window_suite.json"))

OPENERS = [
    "Tell me what the notes teach about the lost son who came home.",
    "What should a Christian do about wine and strong drink?",
    "How does pride show up in a believer who has had some success?",
    "Give me sermon notes on the joy of the Lord.",
    "How does a believer pray when the answer has not come?",
    "What do the notes say about worry that will not let a person sleep?",
    "Explain speaking in tongues from the notes.",
    "Build a Bible study on the death of Jesus on the cross.",
    "What do the notes teach about finding a place to serve?",
    "How should a Christian forgive someone who will not apologize?",
    "Sermon notes on the marriage covenant.",
    "Walk through what happened when the Spirit came at Pentecost.",
]

FOLLOWUPS = [
    "Keep going. Add a point from those same notes that you skipped.",
    "Which verse does that lesson quote? Give the verse and what it means.",
    "I am preaching this Sunday. What is the next section of that sermon?",
    "A member is going through this right now. What should I say to them from those notes?",
    "Return to your first answer and include the part you did not use.",
    "Put this whole chat into several paragraphs and keep each point.",
]


def load_suite():
    spec = importlib.util.spec_from_file_location(
        "suite", ROOT / "scripts" / "reply_length_suite.py"
    )
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def topic_words(text: str) -> set[str]:
    skip = {
        "about", "bible", "christian", "does", "from", "notes", "pastor",
        "prepare", "sermon", "should", "study", "teach", "what", "write",
    }
    words = []
    for token in __import__("re").findall(r"[A-Za-z']{5,}", text or ""):
        word = token.lower()
        if word not in skip and word not in words:
            words.append(word)
    return set(words[:4])


def flags(answer: str) -> list[str]:
    import re

    text = answer or ""
    low = text.lower()
    found = []
    if "do not use the word" in low:
        found.append("disclaimer")
    if re.search(r"(?<!\*)\*(?!\*)", text):
        found.append("asterisk")
    if re.search(r"(?i)page\s+\d+\s+of\s+\d+|pastor\s+[a-z]+\s+edit", text):
        found.append("editor")
    if len(re.findall(r"[A-Za-z']+", text)) < 80:
        found.append("short")
    return found


def main() -> int:
    suite = load_suite()
    token = suite.mint_token()
    conversations = []
    print(f"CONVERSATIONS {len(OPENERS)}", flush=True)
    for index, opener in enumerate(OPENERS, start=1):
        session_id = f"context-{index:02d}-{uuid.uuid4().hex[:8]}"
        turns = []
        queries = [opener, *FOLLOWUPS]
        topic = topic_words(opener)
        for step, query in enumerate(queries):
            status, payload = suite.post(token, query, session_id)
            answer = str(payload.get("answer") or "")
            words = len(suite.words(answer))
            mark = flags(answer)
            if step and topic and not (topic & topic_words(answer) or any(word in answer.lower() for word in topic)):
                mark.append("off-topic")
            turns.append({
                "step": step,
                "query": query,
                "status": status,
                "words": words,
                "flags": mark,
                "sources": payload.get("sources") or [],
                "answer": answer,
            })
            sources = "; ".join(str(item) for item in (payload.get("sources") or [])[:3])
            print(
                f"{index:02d}.{step} {' '.join(mark) or 'ok'} words={words} [{sources}] {query[:60]}",
                flush=True,
            )
        conversations.append({"opener": opener, "session_id": session_id, "turns": turns})
        OUT.write_text(json.dumps({"conversations": conversations}, indent=2), encoding="utf-8")
    late = [turn for convo in conversations for turn in convo["turns"] if turn["step"] >= 4]
    early = [turn for convo in conversations for turn in convo["turns"] if turn["step"] <= 1]
    print(
        f"DONE conversations={len(conversations)} "
        f"early_flagged={sum(1 for turn in early if turn['flags'])}/{len(early)} "
        f"late_flagged={sum(1 for turn in late if turn['flags'])}/{len(late)}",
        flush=True,
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
