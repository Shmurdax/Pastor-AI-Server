"""One sermon search and one streamed reply.

Every question uses the same path. A cited verse is also searched by its
New King James wording. Passages under the cosine floor are dropped, then the
cross-encoder drops any that do not answer the question. A shared rewrite may
run when the draft is a note dump or too thin for the question. It is not a
separate route for one kind of question.
"""

from __future__ import annotations

import json
import logging
import os
import re
import time
import urllib.error
import urllib.request
from typing import Iterable, Iterator

logger = logging.getLogger(__name__)

DEFAULT_TOP_K = 4
CANDIDATES = 20
REFUSAL = "Pastor Don's notes do not support an answer to that."
SEARCH_CHUNK_KINDS = ("sermon_quote", "video_transcript", "video_topic_overview")
_LAST_LLM_WARM = 0.0
_QUERY_TERM_STOP = {
    "about",
    "could",
    "should",
    "there",
    "their",
    "these",
    "those",
    "which",
    "where",
    "would",
}
PASSAGE_PROMPT_CHARS = 2400
_SSE_FLUSH_PAD = " " * 4096
_BROWSER_USER_AGENT = (
    "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36"
)
_CPU_RERANKER = None


def sse_pack(payload: dict) -> str:
    return f"data: {json.dumps(payload, ensure_ascii=False)}\n\n"


def sse_keepalive() -> str:
    return f": keepalive{_SSE_FLUSH_PAD}\n\n"


def wants_chat_stream(stream_flag, accept_header: str = "") -> bool:
    if str(stream_flag).lower() in {"1", "true", "yes"}:
        return True
    return "text/event-stream" in (accept_header or "")


def _env(name: str, default: str = "") -> str:
    return (os.getenv(name) or default).strip()


def _flag_enabled(name: str, default: str = "1") -> bool:
    return _env(name, default).lower() not in {"0", "false", "no", "off"}


def _min_score() -> float:
    raw = _env("CHAT_MIN_SCORE", "0.55") or "0.55"
    try:
        return float(raw)
    except ValueError:
        return 0.55


def _rerank_min() -> float:
    """Cross-encoder score. Chunks below this are noise.

    0.01 keeps a partial teaching that still discusses the subject. The reply
    uses those excerpts and ignores a neighbor that does not discuss it.
    """
    raw = _env("CHAT_RERANK_MIN", "0.01") or "0.01"
    try:
        return float(raw)
    except ValueError:
        return 0.01


def _load_workspace_env() -> None:
    try:
        from pastor_ai.workspace_env import load_workspace_env

        load_workspace_env()
    except Exception:
        return


def vllm_base_url() -> str:
    _load_workspace_env()
    endpoint_id = _env("RUNPOD_VLLM_ENDPOINT_ID")
    if endpoint_id:
        return f"https://api.runpod.ai/v2/{endpoint_id}/openai/v1"
    url = _env("VLLM_URL", "http://127.0.0.1:8010/v1").rstrip("/")
    if url.endswith("/openai/v1") or url.endswith("/v1"):
        return url
    return f"{url}/v1"


def vllm_api_key() -> str:
    _load_workspace_env()
    for name in ("VLLM_API_KEY", "RUNPOD_API_KEY"):
        value = _env(name)
        if value and value.lower() not in {"not-needed", "empty", "paste_here"}:
            return value
    return ""


def vllm_model() -> str:
    return _env("VLLM_MODEL", "christianai") or "christianai"


def _payload_position(payload: dict) -> int | None:
    meta = payload.get("metadata") if isinstance(payload.get("metadata"), dict) else {}
    raw = payload.get("position")
    if raw is None:
        raw = meta.get("position")
    try:
        return int(raw)
    except (TypeError, ValueError):
        return None


def _passage_title(payload: dict) -> str:
    meta = payload.get("metadata") if isinstance(payload.get("metadata"), dict) else {}
    for key in ("title", "source", "source_name"):
        value = payload.get(key) or meta.get(key)
        if value:
            return str(value).strip()
    return "Sermon"


def _passage_text(payload: dict) -> str:
    meta = payload.get("metadata") if isinstance(payload.get("metadata"), dict) else {}
    for key in ("text", "page_content", "content"):
        value = payload.get(key) or meta.get(key)
        if value:
            return str(value).strip()
    return ""


def _hit_score(hit) -> float:
    score = getattr(hit, "score", None)
    try:
        return float(score or 0.0)
    except (TypeError, ValueError):
        return 0.0


def _passages_from_hits(hits) -> list[dict]:
    passages = []
    for hit in hits:
        payload = getattr(hit, "payload", None) or {}
        text = _passage_text(payload)
        if not text:
            continue
        passages.append(
            {
                "title": _passage_title(payload),
                "text": text,
                "score": _hit_score(hit),
                "file_hash": str(payload.get("file_hash") or "").strip(),
                "position": _payload_position(payload),
            }
        )
    return passages


def _chunk_kind_filter():
    from qdrant_client.models import FieldCondition, Filter, MatchAny

    return Filter(
        must=[FieldCondition(key="chunk_kind", match=MatchAny(any=list(SEARCH_CHUNK_KINDS)))]
    )


def _search_qdrant(client, collection: str, vector, top_k: int):
    query_filter = _chunk_kind_filter()
    if hasattr(client, "query_points"):
        result = client.query_points(
            collection_name=collection,
            query=vector,
            query_filter=query_filter,
            limit=top_k,
            with_payload=True,
        )
        return list(getattr(result, "points", None) or [])
    return list(
        client.search(
            collection_name=collection,
            query_vector=vector,
            query_filter=query_filter,
            limit=top_k,
            with_payload=True,
        )
    )


def _vector_passages(client, collection: str, embeddings, text: str, limit: int) -> list[dict]:
    vector = embeddings.embed_query(text)
    return _passages_from_hits(_search_qdrant(client, collection, vector, limit))


def _names_subject(item: dict, anchors: list[str]) -> bool:
    usable = _usable_text(item.get("text") or "", anchors)
    return any(_has_term(usable, term) for term in anchors)


def _order_by_rerank(
    query: str,
    passages: list[dict],
    anchors: list[str] | None = None,
) -> tuple[list[dict], int]:
    """Keep chunks the cross-encoder scores as answering the question.

    A note that uses the subject's own word is kept even when its score is
    low, because that wording is the closest teaching. A reranker failure
    keeps cosine order and drops nothing, so a sidecar outage does not blank
    every reply.
    """
    if not passages:
        return [], 0
    keep_terms = [term for term in (anchors or []) if _is_anchor(term)]
    scores = _rerank_scores(query, passages)
    if scores is None or len(scores) != len(passages):
        ordered = sorted(passages, key=lambda item: float(item.get("score") or 0.0), reverse=True)
        return ordered, 0
    floor = _rerank_min()
    ranked = sorted(zip(scores, passages), key=lambda pair: pair[0], reverse=True)
    kept = []
    dropped = 0
    for score, item in ranked:
        scored = dict(item)
        scored["rerank_score"] = float(score)
        if float(score) >= floor or _names_subject(scored, keep_terms):
            kept.append(scored)
        else:
            dropped += 1
    if not kept:
        # The reply still needs the closest notes so it can answer from them.
        kept = [item for _score, item in ranked]
        dropped = 0
    return kept, dropped


def _sermon_words(passages: list[dict]) -> int:
    return _reply_words("\n".join(str(item.get("text") or "") for item in passages))


def _fill_thin_sermon(client, collection: str, passages: list[dict], terms: list[str]) -> list[dict]:
    """When the hit is only a line, bring in more of that same sermon.

    Every question uses this. A thin note cannot become a developed reply
    until the rest of the sermon is in the prompt.
    """
    if not passages or _sermon_words(passages) >= 450 or not hasattr(client, "scroll"):
        return passages
    from qdrant_client.models import FieldCondition, Filter, MatchAny, MatchValue

    seen = {(item.get("title"), item.get("text")) for item in passages}
    added: list[dict] = []
    for seed in passages:
        file_hash = str(seed.get("file_hash") or "").strip()
        if not file_hash:
            continue
        seed_at = seed.get("position")
        try:
            points, _offset = client.scroll(
                collection_name=collection,
                scroll_filter=Filter(
                    must=[
                        FieldCondition(key="chunk_kind", match=MatchAny(any=list(SEARCH_CHUNK_KINDS))),
                        FieldCondition(key="file_hash", match=MatchValue(value=file_hash)),
                    ]
                ),
                limit=24,
                with_payload=True,
            )
        except Exception:
            logger.warning("Same-sermon lookup failed", exc_info=True)
            continue
        ranked = []
        for point in points or []:
            payload = getattr(point, "payload", None) or {}
            text = _passage_text(payload)
            title = _passage_title(payload)
            if not text or (title, text) in seen:
                continue
            position = _payload_position(payload)
            hits = sum(1 for term in terms if term and term in text.lower())
            if seed_at is None or position is None:
                near = 0
            else:
                near = 1 if abs(position - seed_at) <= 3 else 0
            if hits == 0 and near == 0:
                continue
            ranked.append((hits, near, -(position if position is not None else 0), {
                "title": title,
                "text": text,
                "score": _min_score(),
                "file_hash": file_hash,
                "position": position,
            }))
        ranked.sort(key=lambda item: item[:3], reverse=True)
        for _hits, _near, _pos, passage in ranked:
            if (passage["title"], passage["text"]) in seen:
                continue
            seen.add((passage["title"], passage["text"]))
            added.append(passage)
            if len(added) >= 4 or _sermon_words(passages + added) >= 700:
                return passages + added
    return passages + added


def retrieve_passages(query: str, *, top_k: int = DEFAULT_TOP_K, include_debug: bool = False):
    """Search sermons by the question and, when a verse is cited, by its wording."""
    from qdrant_client import QdrantClient

    from .embeddings_utils import get_embeddings
    from .scripture_expand import expand_query

    text = (query or "").strip()
    expanded = expand_query(text) if text else ""
    searches = [text] if text else []
    if expanded and expanded not in text:
        searches.append(expanded)
    subject = subject_query(text)
    if subject and subject not in searches:
        searches.append(subject)
    started = time.monotonic()
    merged: dict[tuple[str, str], dict] = {}
    if searches:
        embeddings = get_embeddings()
        client = QdrantClient(url=_env("QDRANT_URL", "http://127.0.0.1:6333"), timeout=30)
        collection = _env("QDRANT_COLLECTION", "sermon_brain")
        for search in searches:
            try:
                hits = _vector_passages(client, collection, embeddings, search, CANDIDATES)
            except Exception:
                logger.warning("Sermon search failed", exc_info=True)
                hits = []
            for passage in hits:
                key = (passage["title"], passage["text"])
                current = merged.get(key)
                if current is None or passage["score"] > current["score"]:
                    merged[key] = passage
        for passage in _keyword_passages(client, collection, _distinctive_terms(text)):
            key = (passage["title"], passage["text"])
            if key not in merged:
                merged[key] = passage
    floor = _min_score()
    kept = [item for item in merged.values() if float(item.get("score") or 0.0) >= floor]
    dropped = len(merged) - len(kept)
    terms = _distinctive_terms(text)
    rerank_queries = [item for item in (text, subject) if item]
    ordered, rerank_dropped = _order_by_rerank(
        rerank_queries[0] if rerank_queries else text,
        kept,
        terms,
    )
    if len(rerank_queries) > 1 and kept:
        by_key = {(item.get("title"), item.get("text")): item for item in ordered}
        for extra in rerank_queries[1:]:
            extra_ordered, extra_dropped = _order_by_rerank(extra, kept, terms)
            rerank_dropped = max(rerank_dropped, extra_dropped)
            for item in extra_ordered:
                key = (item.get("title"), item.get("text"))
                by_key[key] = _better_passage(by_key.get(key), item)
        ordered = list(by_key.values())
    ordered = sorted(ordered, key=lambda item: _passage_rank(item, terms), reverse=True)
    passages = ordered[:top_k]
    if searches:
        passages = _fill_thin_sermon(client, collection, passages, terms)
    logger.warning(
        "sermon_search elapsed_ms=%s searches=%s kept=%s dropped=%s rerank_dropped=%s titles=%s",
        int((time.monotonic() - started) * 1000),
        len(searches),
        len(passages),
        dropped,
        rerank_dropped,
        [
            (item.get("title"), round(float(item["rerank_score"]), 3))
            if "rerank_score" in item
            else item.get("title")
            for item in passages
        ],
    )
    if include_debug:
        return {
            "passages": passages,
            "expanded": expanded,
            "searches": searches,
            "dropped": dropped,
        }
    return passages


def _post_llm(body: dict, *, timeout: float | None = None):
    headers = {
        "Content-Type": "application/json",
        "User-Agent": _BROWSER_USER_AGENT,
    }
    key = vllm_api_key()
    if key:
        headers["Authorization"] = f"Bearer {key}"
    request = urllib.request.Request(
        f"{vllm_base_url()}/chat/completions",
        data=json.dumps(body).encode(),
        headers=headers,
        method="POST",
    )
    if timeout is None:
        timeout = float(_env("CHAT_TIMEOUT_S", "180") or "180")
    try:
        return urllib.request.urlopen(request, timeout=timeout)
    except urllib.error.HTTPError as exc:
        detail = exc.read().decode("utf-8", errors="replace")[:300]
        raise RuntimeError(f"LLM request failed ({exc.code}): {detail}") from exc


def warm_llm(*, force: bool = False) -> bool:
    """Ping the chat model so a cold worker can start.

    A successful warm is remembered for ten minutes so a chat that follows
    the Flutter warmup call does not pay for a second ping.
    """
    global _LAST_LLM_WARM
    now = time.monotonic()
    cooldown = float(_env("CHAT_WARM_COOLDOWN_S", "600") or "600")
    if not force and _LAST_LLM_WARM and now - _LAST_LLM_WARM < cooldown:
        return True
    body = {
        "model": vllm_model(),
        "messages": [{"role": "user", "content": "ok"}],
        "temperature": 0,
        "max_tokens": 1,
        "stream": False,
    }
    timeout = float(_env("CHAT_WARM_TIMEOUT_S", "45") or "45")
    try:
        with _post_llm(body, timeout=timeout):
            pass
    except Exception:
        logger.warning("LLM warm failed", exc_info=True)
        return False
    _LAST_LLM_WARM = time.monotonic()
    return True


def _rerank_scores(query: str, passages: list[dict]) -> list[float] | None:
    if not passages or not _flag_enabled("CHAT_RERANK", "1"):
        return None
    try:
        from pastor_ai.workspace_env import load_workspace_env

        # RunPod can clear process environment after boot. The file is the
        # source of truth for the GPU rerank address.
        load_workspace_env()
        from .search_sidecar import SidecarReranker, sidecar_url
    except Exception:
        return None
    url = sidecar_url()
    try:
        if url:
            reranker = SidecarReranker(url, timeout=30.0)

            def predict(pairs):
                return reranker.predict(pairs)
        else:
            reranker = _cpu_reranker()
            if reranker is None:
                return None

            def predict(pairs):
                return reranker.predict(pairs, batch_size=8, show_progress_bar=False)
        scores: list[float] = []
        for start in range(0, len(passages), 32):
            batch = passages[start : start + 32]
            pairs = [(query, (item.get("text") or "")[:1500]) for item in batch]
            raw = predict(pairs)
            if hasattr(raw, "tolist"):
                raw = raw.tolist()
            scores.extend(float(score) for score in raw)
        if len(scores) != len(passages):
            return None
        return scores
    except Exception:
        logger.warning("Cross-encoder rerank failed; keeping cosine order", exc_info=True)
        return None


def _cpu_reranker():
    """Load the cross-encoder on CPU when this pod has no GPU search sidecar."""
    global _CPU_RERANKER
    if _CPU_RERANKER is False:
        return None
    if _CPU_RERANKER is not None:
        return _CPU_RERANKER
    try:
        from sentence_transformers import CrossEncoder

        name = _env("RERANK_MODEL", "BAAI/bge-reranker-v2-m3") or "BAAI/bge-reranker-v2-m3"
        logger.warning("Loading CPU cross-encoder %s", name)
        _CPU_RERANKER = CrossEncoder(name, device="cpu")
        return _CPU_RERANKER
    except Exception:
        logger.warning("CPU cross-encoder is not available", exc_info=True)
        _CPU_RERANKER = False
        return None


_SUBJECT_STOP = _QUERY_TERM_STOP | {
    "already",
    "answer",
    "asks",
    "before",
    "believe",
    "believer",
    "biblical",
    "carrying",
    "choose",
    "christian",
    "church",
    "congregation",
    "counsel",
    "culture",
    "does",
    "ever",
    "have",
    "help",
    "member",
    "pastor",
    "people",
    "person",
    "question",
    "regarding",
    "says",
    "should",
    "someone",
    "something",
    "still",
    "their",
    "there",
    "these",
    "they",
    "this",
    "those",
    "what",
    "when",
    "where",
    "which",
    "with",
    "woman",
    "would",
    "your",
}


def subject_query(query: str) -> str:
    """The question's subject words, without the pastoral framing."""
    words = []
    for word in re.findall(r"[A-Za-z0-9']+", query or ""):
        low = word.lower()
        if len(low) < 3 or low in _SUBJECT_STOP:
            continue
        words.append(word)
    subject = " ".join(words).strip()
    full = (query or "").strip()
    if not subject or subject.lower() == full.lower():
        return ""
    if len(subject) > max(12, len(full) - 8):
        return ""
    return subject


def _query_terms(query: str) -> set[str]:
    return {
        word
        for word in re.findall(r"[a-z0-9']{6,}", (query or "").lower())
        if word not in _QUERY_TERM_STOP
    }


def _prompt_char_limit() -> int:
    raw = _env("CHAT_PASSAGE_CHARS", str(PASSAGE_PROMPT_CHARS)) or str(PASSAGE_PROMPT_CHARS)
    try:
        return max(200, int(raw))
    except ValueError:
        return PASSAGE_PROMPT_CHARS


def _clip_window(text: str, start: int, limit: int) -> str:
    if start > 0:
        space = text.rfind(" ", 0, start + 40)
        if space > 0:
            start = space + 1
    clipped = text[start : start + limit].rstrip()
    if len(text) > start + limit:
        clipped = clipped.rsplit(" ", 1)[0].rstrip(" ,;:-") or clipped
    prefix = "…" if start else ""
    suffix = "…" if start + limit < len(text) else ""
    return f"{prefix}{clipped}{suffix}"


def _truncate_for_prompt(text: str, focus: str = "") -> str:
    limit = _prompt_char_limit()
    text = (text or "").strip()
    if len(text) <= limit:
        return text
    lowered = text.lower()
    focus_terms = list(_query_terms(focus)) + _distinctive_terms(focus)
    positions = [lowered.find(term) for term in focus_terms if term and term in lowered]
    if positions:
        start = max(0, min(positions) - limit // 3)
        return _clip_window(text, start, limit)
    clipped = text[:limit].rsplit(" ", 1)[0].rstrip(" ,;:-")
    if len(clipped) < limit // 2:
        clipped = text[:limit].rstrip()
    return f"{clipped}…"


_ILLUSTRATION_RE = re.compile(
    r"\b(?:apps?|smartphones?|smart phones?|cell phones?|dumb phones?|computers?|motels?)\b",
    re.IGNORECASE,
)


def _without_illustration(text: str, query: str) -> str:
    """Drop a contemporary hook when the question is about the spiritual subject."""
    raw = text or ""
    if not raw or _ILLUSTRATION_RE.search(query or ""):
        return raw
    from .quote_chunking import split_sentences

    sentences = split_sentences(raw)
    if not sentences:
        return raw
    kept = [sentence for sentence in sentences if not _ILLUSTRATION_RE.search(sentence)]
    if len(kept) == len(sentences):
        return raw
    return " ".join(kept).strip()


def _passage_context(query: str, passages: list[dict]) -> str:
    blocks = []
    for index, passage in enumerate(passages, start=1):
        text = _plain_marks(_without_illustration(passage.get("text") or "", query))
        if not text:
            continue
        blocks.append(
            f"[{index}] Sermon: {passage['title']}\n{_truncate_for_prompt(text, query)}"
        )
    return "\n\n".join(blocks)


_POINTS_BACK = re.compile(
    r"\b(?:that|those|this|these|same|again|already|conversation|covered|left out|asked|repeat)\b",
    re.IGNORECASE,
)
_FOLLOWUP_WORDS = {
    "answer",
    "chat",
    "conversation",
    "covered",
    "explain",
    "first",
    "include",
    "lesson",
    "means",
    "member",
    "paragraphs",
    "point",
    "preach",
    "preaching",
    "quote",
    "return",
    "right",
    "scripture",
    "section",
    "skipped",
    "sunday",
    "teaching",
    "verse",
    "whole",
}


def _prior_lines(prior_query: str | list[str]) -> list[str]:
    if isinstance(prior_query, str):
        text = prior_query.strip()
        return [text] if text else []
    return [str(item).strip() for item in prior_query if str(item).strip()]


def search_text(query: str, prior_query: str | list[str] = "") -> str:
    """Keep a follow-up on the subject that opened the conversation.

    "What scripture does that teaching use?" does not name the subject.
    The question that did is what gets searched.
    """
    priors = _prior_lines(prior_query)
    if not priors:
        return query
    current = _distinctive_terms(query)
    points_back = bool(_POINTS_BACK.search(query or "")) or (
        bool(current) and all(term in _FOLLOWUP_WORDS for term in current)
    )
    if current and not points_back:
        return query
    # The opening question, even when its subject is a short word such as "son".
    return f"{priors[0]}\n{query}"


def history_turn_limit() -> int:
    raw = _env("CHAT_MAX_HISTORY_TURNS", "12") or "12"
    try:
        return max(1, min(int(raw), 24))
    except ValueError:
        return 12


def history_char_limit() -> int:
    """How much earlier chat is sent with the next question.

    The pod's model window is a few thousand tokens. This budget fills most
    of what is left after the sermon excerpts.
    """
    raw = _env("CHAT_MAX_HISTORY_CHARS", "12000") or "12000"
    try:
        return max(400, min(int(raw), 16000))
    except ValueError:
        return 12000


def history_block(turns: list[tuple[str, str]]) -> str:
    budget = history_char_limit()
    chosen = []
    used = 0
    for query, answer in reversed(turns[-history_turn_limit() :]):
        clipped = (answer or "").strip()
        if len(clipped) > 2200:
            clipped = clipped[:2200].rsplit(" ", 1)[0]
        block = f"Pastor: {query}\nAssistant: {clipped}"
        if chosen and used + len(block) > budget:
            break
        chosen.append(block)
        used += len(block)
    chosen.reverse()
    return "\n\n".join(chosen)


def pastoral_messages(
    query: str,
    passages: list[dict],
    history: str = "",
    scripture: str = "",
) -> list[dict]:
    context = _passage_context(query, passages) or "(no sermon excerpts found)"
    prior = f"Earlier in this chat:\n{history}\n\n" if history else ""
    scripture_block = f"New King James text:\n{scripture}\n\n" if scripture else ""
    guidance = (
        "The New King James text, when present, is Scripture. Quote it as the verse, "
        "not as a sermon note.\n"
        "Pick the excerpt whose wording is closest to the question's subject. "
        "Explain what that teaching means in plain language and name the title. "
        "Reference the Scripture the notes cite, and add the Nordin commentary "
        "when the excerpts give it. Make the answer understandable in your own words. "
        "Use a brief quotation or a Bible reference. Do not paste a full Bible "
        "passage, a sermon outline, a TEXT header, or the raw notes unless the "
        "question asks for the passage or the notes. "
        "Never answer with a text dump from the search.\n"
        "If the question asks for one sentence or another short answer, give only "
        "that short answer. Do not add a conclusion or a follow-up question to a short answer.\n"
        "Each excerpt is labeled with its sermon title. Credit a sermon title "
        "only with teaching that is in that excerpt. Do not move a line from one "
        "sermon into another sermon's title.\n"
        "Pastor Don's teaching is only what the excerpts say. You may add a true "
        "detail that does not contradict the notes, but write that detail in your "
        "own voice. Do not say Pastor Don, the notes, or a sermon taught it.\n"
        "Answer from the spiritual teaching. Leave out a contemporary illustration "
        "or object lesson when the excerpts also state that teaching.\n"
        "Stay inside those words. Do not turn a general method into steps for a "
        "subject the excerpt does not name. Do not add a policy or a list of steps "
        "the excerpt does not state.\n"
        "A second excerpt may be used only when it speaks to the same point. "
        "Name that second sermon in the same sentence. Do not fold its lines into "
        "the first sermon's story, even when you do not name the source. "
        "If you add a true detail that is not in the excerpts, begin that sentence "
        "with In my own words.\n"
        "If the closest line uses the question's word as a figure of speech, "
        "include the sentences around it and say what that figure stands for. "
        "Do not answer with that line alone.\n"
        "If the excerpts do not use the question's subject word, name the subject "
        "they do teach. Do not present that other subject as the answer to the question.\n"
        "Do not say the excerpts lack the subject. Do not say they do not contain, "
        "mention, address, or support an answer. Do not refuse. "
        "Do not write that the notes do not use a word.\n"
        "Do not invent a citation.\n"
        "Answer the question directly in short paragraphs of plain language. "
        "Stay warm. Use a blank line between paragraphs. "
        "Unless the question asks for a short answer, do not stop after one sentence, "
        "one verse, or a one-line definition. "
        "Do not add filler before the answer. "
        "When the excerpts continue, use those later points too, in your own words. "
        "When the excerpts contain more than one point, put a short bold heading "
        "on its own line, then a blank line, then the paragraph for that point. "
        "Put each bullet on its own line starting with a hyphen, and use bullets when there is more than one line. "
        "Keep each bullet to one short sentence. "
        "Do not use a hash mark. Do not put a heading or a bullet in the middle of a sentence. "
        "You choose the order, the headings, and the wording. "
        "Do not add a heading, a bullet, or a point the excerpts do not support. "
        "Unless the question asks for a short answer, finish the answer. "
        "End with a brief conclusion, or with one relevant follow-up question when that helps. "
        "Do not stop in the middle of the explanation."
    )
    return [
        {
            "role": "system",
            "content": (
                "You are Pastor Don's AI teaching assistant for Nordin's AI.\n\n"
                f"{guidance}"
            ),
        },
        {
            "role": "user",
            "content": (
                f"{prior}{scripture_block}Sermon excerpts:\n{context}\n\nQuestion: {query}"
            ),
        },
    ]


def fit_pastoral_length(answer: str, limit: int = 6500) -> str:
    """Keep a reply inside the answer limit. A full generation fits; a longer one ends on a sentence."""
    text = (answer or "").strip()
    if len(text) <= limit:
        return text
    cut = text[:limit]
    dot = max(cut.rfind(". "), cut.rfind(".\n"), cut.rfind("?"))
    if dot >= 200:
        return cut[: dot + 1].strip()
    return cut.strip()


def public_passages(passages: Iterable[dict]) -> list[dict]:
    return [
        {"title": item.get("title") or "", "text": item.get("text") or ""}
        for item in passages
    ]


_REFUSAL_MARKERS = (
    "do not support",
    "does not support",
    "do not address",
    "does not address",
    "not contain",
    "do not mention",
    "does not mention",
    "i am unable",
    "i am sorry",
    "i cannot",
    "cannot provide",
    "no excerpt",
)


def _refuses(answer: str) -> bool:
    text = (answer or "").lower()
    return any(marker in text for marker in _REFUSAL_MARKERS)


def _without_refusal_sentences(answer: str) -> str:
    kept = []
    for sentence in re.split(r"(?<=[.!?])\s+", (answer or "").strip()):
        if sentence and not _refuses(sentence):
            kept.append(sentence)
    return " ".join(kept).strip()


_COMMON_SUBJECT = {
    "already",
    "answer",
    "believe",
    "believer",
    "biblical",
    "bible",
    "calls",
    "carrying",
    "choice",
    "choices",
    "choose",
    "chosen",
    "christ",
    "christian",
    "christians",
    "church",
    "congregation",
    "couple",
    "couples",
    "culture",
    "explain",
    "follow",
    "god",
    "grace",
    "jesus",
    "kindness",
    "life",
    "lives",
    "living",
    "love",
    "loved",
    "marriage",
    "member",
    "name",
    "names",
    "notes",
    "outside",
    "pastor",
    "people",
    "handle",
    "outline",
    "permitted",
    "person",
    "practice",
    "prepare",
    "sermon",
    "study",
    "write",
    "respond",
    "response",
    "scripture",
    "should",
    "something",
    "still",
    "teach",
    "teaching",
    "together",
    "treat",
    "truth",
    "wants",
    "woman",
    "women",
}
_SHORT_SUBJECT = {"gay", "sex"}
_ANCHORS = {
    "abortion",
    "divorce",
    "euthanasia",
    "fornication",
    "gay",
    "homosexual",
    "pornography",
    "pronoun",
    "pronouns",
    "sex",
    "suicide",
    "transgender",
}
_OTHER_SOURCE_RE = re.compile(r"(?i)the following is from|from the [^.]{0,80}website")
_DECK_LINE_RE = re.compile(
    r"(?i)(\(leave [^)]{0,40}\)|\(place [^)]{0,40}\)|"
    r"blue denotes|brown denotes|instructions to technician|"
    r"place on the screen|leave on the screen|power ?point slide)"
)
_INVENTED_STEPS = ("anoint", "bind the power", "simple outline", "spirit of infirmity")


def _distinctive_terms(query: str) -> list[str]:
    """Subject words worth a keyword lookup. Pastoral framing is left out."""
    seen: list[str] = []
    for word in re.findall(r"[A-Za-z0-9']+", query or ""):
        low = word.lower().strip("'")
        if not low or low in seen or low in _SUBJECT_STOP or low in _COMMON_SUBJECT:
            continue
        if len(low) >= 5 or low in _SHORT_SUBJECT:
            seen.append(low)
    seen.sort(key=len, reverse=True)
    return seen[:3]


def _is_anchor(term: str) -> bool:
    base = term[:-1] if term.endswith("s") and len(term) > 4 else term
    return term in _ANCHORS or base in _ANCHORS


def _term_pattern(term: str) -> str:
    return rf"\b{re.escape(term)}(?:ed|s|d)?\b"


def _has_term(text: str, term: str) -> bool:
    """True when the subject word appears, not inside a hyphenated pronunciation."""
    if not text or not term:
        return False
    for match in re.finditer(_term_pattern(term), text, re.IGNORECASE):
        before = text[match.start() - 1 : match.start()]
        after = text[match.end() : match.end() + 1]
        if before == "-" or after == "-":
            continue
        return True
    return False


def _usable_text(text: str, terms: list[str]) -> str:
    """Drop a block the notes attribute to another website."""
    raw = text or ""
    marker = _OTHER_SOURCE_RE.search(raw)
    if not marker or not terms:
        return raw
    before = raw[: marker.start()]
    if any(_has_term(before, term) for term in terms):
        return before
    if any(_has_term(raw[marker.end() :], term) for term in terms):
        return ""
    return raw


_NEAR_TEACHING_RE = re.compile(
    r"\b(?:should|must|commitment|forever|vow|vows|permitted|undefiled|covenant|boundary)\b",
    re.IGNORECASE,
)


def _anchor_focus(text: str, anchors: list[str]) -> tuple[int, int, int]:
    """Longest subject word, whether that sentence teaches, and whether it is an analogy."""
    usable = " ".join(_usable_text(text, anchors).split())
    if not usable:
        return 0, 0, 0
    from .quote_chunking import split_sentences

    longest = 0
    teaching = 0
    analogy = 0
    sentences = split_sentences(usable) or [usable]
    for index, sentence in enumerate(sentences):
        hits = [term for term in anchors if _has_term(sentence, term)]
        if not hits:
            continue
        longest = max(longest, max(len(term) for term in hits))
        lowered = sentence.lower()
        if "difference between" in lowered or "how about" in lowered:
            analogy = 1
        nearby = sentence
        if index + 1 < len(sentences):
            nearby = f"{sentence} {sentences[index + 1]}"
        if _NEAR_TEACHING_RE.search(nearby):
            teaching = 1
    return longest, teaching, analogy


def _passage_rank(item: dict, terms: list[str]) -> tuple:
    """A note that names the subject outranks a neighbor that only shares the theme.

    A confident cross-encoder score leads. When every score is noise, a direct
    teaching outranks an analogy that only mentions the subject.
    """
    anchors = [term for term in terms if _is_anchor(term)]
    has = 1 if anchors and _names_subject(item, anchors) else 0
    longest, teaching, analogy = _anchor_focus(item.get("text") or "", anchors) if has else (0, 0, 0)
    rerank = float(item["rerank_score"]) if "rerank_score" in item else None
    direct = 1 - analogy
    if rerank is not None and rerank >= 0.02:
        return (has, 1, rerank, longest, direct, teaching)
    cosine = float(item.get("score") or 0.0)
    return (has, 0, longest, direct, teaching, rerank if rerank is not None else cosine)


def _better_passage(current: dict | None, incoming: dict) -> dict:
    """Keep a cross-encoder score. A cosine score never replaces one."""
    if current is None:
        return incoming
    current_has = "rerank_score" in current
    incoming_has = "rerank_score" in incoming
    if incoming_has and not current_has:
        return incoming
    if current_has and not incoming_has:
        return current

    def value(item: dict, has: bool) -> float:
        if has:
            return float(item.get("rerank_score") or 0.0)
        return float(item.get("score") or 0.0)

    if value(incoming, incoming_has) > value(current, current_has):
        return incoming
    return current


def _keyword_passages(client, collection: str, terms: list[str]) -> list[dict]:
    """Chunks that contain the subject word, including when embeddings miss them."""
    if not terms:
        return []
    from qdrant_client.models import FieldCondition, Filter, MatchAny, MatchText

    queries: list[str] = []
    for term in terms:
        queries.append(term)
        if len(term) >= 8 and not term.endswith("ed"):
            queries.append(f"{term}ed")
    found: list[dict] = []
    seen: set[tuple[str, str]] = set()
    for term in queries[:4]:
        query_filter = Filter(
            must=[
                FieldCondition(key="chunk_kind", match=MatchAny(any=list(SEARCH_CHUNK_KINDS))),
                FieldCondition(key="text", match=MatchText(text=term)),
            ]
        )
        try:
            points, _offset = client.scroll(
                collection_name=collection,
                scroll_filter=query_filter,
                limit=8,
                with_payload=True,
            )
        except Exception:
            logger.warning("Keyword sermon search failed", exc_info=True)
            continue
        for point in points or []:
            payload = getattr(point, "payload", None) or {}
            text = _passage_text(payload)
            title = _passage_title(payload)
            if not text:
                continue
            key = (title, text)
            if key in seen:
                continue
            seen.add(key)
            found.append(
                {
                    "title": title,
                    "text": text,
                    "score": _min_score(),
                    "file_hash": str(payload.get("file_hash") or "").strip(),
                    "position": _payload_position(payload),
                }
            )
    return found


def _excerpt(text: str, terms: list[str], query: str = "") -> str:
    """The sentences around the subject word, or the closest teaching sentence."""
    usable = " ".join(_usable_text(_without_illustration(text, query), terms).split())
    if not usable:
        return ""
    anchors = [term for term in terms if _is_anchor(term)]
    positions = []
    for term in anchors:
        for match in re.finditer(_term_pattern(term), usable, re.IGNORECASE):
            before = usable[match.start() - 1 : match.start()]
            after = usable[match.end() : match.end() + 1]
            if before == "-" or after == "-":
                continue
            positions.append(match.start())
            break
    if positions:
        start = min(positions)
        window_start = max(0, start - 220)
        for separator in (". ", "? ", "! ", "… "):
            broken = usable.rfind(separator, max(0, start - 320), start)
            if broken >= 0:
                window_start = max(window_start, broken + len(separator))
        window = usable[window_start : start + 420].strip()
        if len(usable) > start + 420:
            clipped = window.rsplit(" ", 1)[0]
            window = clipped or window
        window = " ".join(_DECK_LINE_RE.sub(" ", window).split()).strip(" -;:")
        return window
    from .note_priority import thesis_sentence_score
    from .quote_chunking import split_sentences

    sentences = [
        sentence
        for sentence in split_sentences(usable)
        if not _DECK_LINE_RE.search(sentence) and len(sentence) >= 40
    ]
    if not sentences:
        return ""
    picked = sorted(sentences, key=thesis_sentence_score, reverse=True)
    kept = [sentence for sentence in picked if thesis_sentence_score(sentence) > 0][:2]
    return " ".join(kept or picked[:1])[:500].strip()


def _from_notes(query: str, passages: list[dict]) -> str:
    """Quote the note that names the subject, or the closest teaching when none does."""
    terms = _distinctive_terms(query)
    ranked = sorted(passages, key=lambda item: _passage_rank(item, terms), reverse=True)
    for item in ranked:
        excerpt = _excerpt(item.get("text") or "", terms, query)
        if not excerpt:
            continue
        title = (item.get("title") or "the notes").strip()
        return f"{title} teaches this: {excerpt}"
    return ""


def _word_grams(text: str) -> set[str]:
    words = re.findall(r"[a-z0-9']+", (text or "").lower())
    return {" ".join(words[index : index + 4]) for index in range(max(0, len(words) - 3))}


def _shares_wording(answer: str, quote: str) -> bool:
    """The reply repeats the note, and does not add a method the note does not state."""
    if not (_word_grams(answer) & _word_grams(quote)):
        return False
    source = (quote or "").lower()
    lowered = (answer or "").lower()
    return not any(phrase in lowered and phrase not in source for phrase in _INVENTED_STEPS)


def _quote_names_anchor(quote: str, query: str) -> bool:
    return any(
        _has_term(quote, term)
        for term in _distinctive_terms(query)
        if _is_anchor(term)
    )


def _overlaps_passage(answer: str, passages: list[dict]) -> bool:
    grams = _word_grams(answer)
    return any(grams & _word_grams(item.get("text") or "") for item in passages)


def _reply_words(text: str) -> int:
    return len(re.findall(r"[A-Za-z0-9']+", text or ""))


_MISSING_WORD_RE = re.compile(
    r'(?i)the notes do not use the word "[^"]+"\.?\s*(?:the closest teaching is\s*)?'
)
_MARK_CHARS_RE = re.compile(r"[\uf000-\uf0ff\u25a0-\u25ff\u2610\u2611\u2022☐□■▪▫◦‣∙]")
_EDITOR_RE = re.compile(
    r"(?i)\s*/?\s*(?:pastor\s+[A-Za-z]+\s+edit|page\s+\d+\s+of\s+\d+)\s*/?\s*"
)
_SMALL_TITLE = {"a", "an", "and", "for", "from", "in", "of", "on", "the", "to", "with"}
_SENTENCE_OPENERS = {
    "if",
    "it",
    "our",
    "that",
    "there",
    "these",
    "they",
    "this",
    "to",
    "true",
    "we",
    "when",
    "you",
}


def _plain_marks(text: str) -> str:
    """Drop slide bullets, editor marks, and a word cut off at the start of a chunk."""
    cleaned = _MARK_CHARS_RE.sub(" ", text or "")
    cleaned = _EDITOR_RE.sub(" ", cleaned)
    cleaned = re.sub(r"\s*#{1,6}\s*", " ", cleaned)
    cleaned = " ".join(cleaned.split())
    if cleaned[:1].islower():
        broken = re.search(r"[.!?…]+[\"”']?\s+(?=[A-Z])", cleaned)
        if broken:
            cleaned = cleaned[broken.end() :].strip()
        else:
            cleaned = re.sub(r"^[a-z']+\s+", "", cleaned)
    return cleaned.strip()


def _split_title_body(words: list[str]) -> tuple[str, str] | None:
    """Separate a title-case heading from the sentence that was written after it."""
    last_cap = None
    for index, word in enumerate(words):
        bare = word.strip("*_:;,.\"'")
        if not bare:
            continue
        low = bare.lower()
        if bare[:1].isupper() and low not in _SMALL_TITLE:
            if low in _SENTENCE_OPENERS and last_cap is not None and last_cap >= 2 and index > last_cap:
                title = " ".join(words[: last_cap + 1]).strip(" -:")
                body = " ".join(words[last_cap + 1 :]).strip()
                if len(title.split()) >= 2 and body:
                    return title, body
            last_cap = index
            continue
        if low not in _SMALL_TITLE and last_cap is not None and last_cap >= 1:
            title = " ".join(words[: last_cap + 1]).strip(" -:")
            body = " ".join(words[last_cap + 1 :]).strip()
            if len(title.split()) >= 2 and body:
                return title, body
    return None


def _lift_hash_headings(text: str) -> str:
    parts = re.split(r"\s*#{1,6}\s+", text)
    if len(parts) == 1:
        return text
    blocks = [parts[0].rstrip()]
    for part in parts[1:]:
        split = _split_title_body(part.split())
        if not split:
            blocks.append(part.strip())
            continue
        title, body = split
        blocks.append(f"**{title.strip('* ')}**\n\n{body}")
    return "\n\n".join(block for block in blocks if block.strip())


def _lift_bold_headings(text: str) -> str:
    def replace(match: re.Match) -> str:
        inner = match.group(1).strip()
        if inner.endswith(":"):
            return f"\n- {inner}"
        words = inner.split()
        if "." in inner or not 1 <= len(words) <= 8:
            return match.group(0)
        return f"\n\n**{inner}**\n\n"

    return re.sub(r"\*\*([^*\n]+)\*\*", replace, text)


def _lift_bullets(text: str) -> str:
    cleaned = _MARK_CHARS_RE.sub("\n- ", text)
    cleaned = re.sub(r"(?m)^[ \t]*\*[ \t]+", "- ", cleaned)
    cleaned = re.sub(r"[ \t]+\*(?=\s|$)", "\n- ", cleaned)
    cleaned = re.sub(r"[ \t]+\*[ \t]+(?=\*\*|[A-Z])", "\n- ", cleaned)
    cleaned = re.sub(r"[ \t]+-[ \t]+(?=[A-Z*])", "\n- ", cleaned)
    return cleaned


def _heading_text(block: str) -> str:
    return block.strip().strip("*").strip()


def _is_heading(block: str) -> bool:
    piece = block.strip()
    return piece.startswith("**") and piece.endswith("**") and "\n" not in piece


def _fold_empty_headings(text: str) -> str:
    """A heading with no paragraph becomes a bullet. The heading that has a paragraph stays."""
    blocks = [block.strip() for block in re.split(r"\n\s*\n", text) if block.strip()]
    folded = []
    index = 0
    while index < len(blocks):
        if not _is_heading(blocks[index]):
            folded.append(blocks[index])
            index += 1
            continue
        run = [blocks[index]]
        cursor = index + 1
        while cursor < len(blocks) and _is_heading(blocks[cursor]):
            run.append(blocks[cursor])
            cursor += 1
        if cursor < len(blocks):
            if len(run) == 1:
                folded.append(run[0])
            else:
                folded.append("\n".join(f"- {_heading_text(item)}" for item in run[:-1]))
                folded.append(run[-1])
            folded.append(blocks[cursor])
            index = cursor + 1
            continue
        folded.append("\n".join(f"- {_heading_text(item)}" for item in run))
        index = cursor
    return "\n\n".join(folded)


def _end_on_sentence(text: str) -> str:
    """Leave a reply that stops in the middle of a sentence at the previous sentence."""
    stripped = (text or "").rstrip()
    if not stripped or stripped[-1] in ".!?":
        return stripped
    last = stripped.splitlines()[-1].strip()
    if last.startswith("- ") and len(last) <= 160:
        return stripped
    dot = max(stripped.rfind(". "), stripped.rfind(".\n"), stripped.rfind("! "), stripped.rfind("? "))
    if dot >= 80:
        return stripped[: dot + 1].strip()
    return stripped


def shape_reply(text: str) -> str:
    """Turn inline marks into a heading, a blank line, and the paragraph under it."""
    raw = _MISSING_WORD_RE.sub("", text or "")
    raw = _EDITOR_RE.sub(" ", raw)
    raw = _lift_bullets(_lift_bold_headings(_lift_hash_headings(raw)))
    raw = re.sub(r"(?<!\*)\*([^*\n]+)\*(?!\*)", r"\1", raw)
    raw = _fold_empty_headings(raw)
    raw = _end_on_sentence(raw)
    lines = []
    for line in raw.splitlines():
        piece = " ".join(line.split())
        if piece in {"-", "-:"}:
            continue
        if piece:
            lines.append(piece)
        elif lines and lines[-1] != "":
            lines.append("")
    shaped = "\n".join(lines).strip()
    shaped = re.sub(r"\n{3,}", "\n\n", shaped)
    return shaped.strip()


def _without_invented_sentences(answer: str, source: str) -> str:
    """Drop a step the notes never state. Keep the rest of the reply."""
    source_text = (source or "").lower()
    kept = []
    for sentence in re.split(r"(?<=[.!?])\s+", (answer or "").strip()):
        lowered = sentence.lower()
        if any(phrase in lowered and phrase not in source_text for phrase in _INVENTED_STEPS):
            continue
        if sentence:
            kept.append(sentence)
    return " ".join(kept).strip()


def _restates_note(answer: str, passages: list[dict]) -> bool:
    """A paraphrase still uses the note's own content words."""
    blob = " ".join(str(item.get("text") or "") for item in passages).lower()
    skip = _COMMON_SUBJECT | _SUBJECT_STOP
    words = []
    for word in re.findall(r"[a-z']{5,}", (answer or "").lower()):
        if word in skip or word in words:
            continue
        words.append(word)
    if len(words) < 4:
        return False
    return sum(1 for word in words if word in blob) >= 4


def _teaching_window(text: str, terms: list[str]) -> str:
    """Several sentences of the note, starting at the subject when it is named."""
    from .quote_chunking import split_sentences

    sentences = [
        sentence
        for sentence in split_sentences(text)
        if sentence
        and not _DECK_LINE_RE.search(sentence)
        and len(sentence) >= 12
        and not re.match(r"(?i)^(intro|text)\b", sentence.strip())
        and "TEXT:" not in sentence
        and "INTRO:" not in sentence
        and _reply_words(sentence) <= 45
    ]
    if not sentences:
        return ""
    anchors = [term for term in terms if _is_anchor(term)] or list(terms)
    start = 0
    for index, sentence in enumerate(sentences):
        if any(_has_term(sentence, term) for term in anchors):
            start = max(0, index - 1)
            break
    window = " ".join(sentences[start : start + 4]).strip()
    if len(window) > 500:
        window = window[:500].rsplit(" ", 1)[0].rstrip(" ,;:-")
    return window


def _developed_teaching(query: str, passages: list[dict]) -> str:
    """The closest notes at length, for a reply that would otherwise be one line."""
    terms = _distinctive_terms(query)
    ranked = sorted(passages, key=lambda item: _passage_rank(item, terms), reverse=True)
    best_hits = max((_subject_hits(item.get("text") or "", query) for item in passages), default=0)
    chunks = []
    words = 0
    for item in ranked:
        title = (item.get("title") or "").strip()
        if (
            best_hits
            and not _query_names_title(query, title)
            and _subject_hits(item.get("text") or "", query) < best_hits
        ):
            continue
        raw = _plain_marks(_without_illustration(item.get("text") or "", query))
        usable = " ".join(_DECK_LINE_RE.sub(" ", _usable_text(raw, terms)).split()).strip()
        window = _teaching_window(usable, terms)
        if _reply_words(window) < 8:
            continue
        title = (item.get("title") or "the notes").strip()
        chunks.append(f"{title} teaches this: {window}")
        words += _reply_words(window)
        if words >= 80 or len(chunks) == 2:
            break
    return "\n\n".join(chunks)


def _subject_missing(query: str, passages: list[dict]) -> list[str]:
    """Subject words that appear in the question and in none of the notes."""
    terms = [
        term
        for term in _distinctive_terms(query)
        if len(term) >= 6 or term in _SHORT_SUBJECT or _is_anchor(term)
    ]
    if not terms:
        return []
    blob = "\n".join(str(item.get("text") or "") for item in passages).lower()
    subject = terms[0]
    if subject not in blob:
        return [subject]
    return []


_TITLE_QUOTE_RE = re.compile(r'["“]([^"”]{3,90})["”]')
_OWN_VOICE_RE = re.compile(
    r"(?i)\b(?:pastor don|the notes|the teaching|the sermon|according to)\b"
)
_CLAIM_STOP = {
    "about",
    "according",
    "after",
    "again",
    "also",
    "because",
    "been",
    "before",
    "being",
    "believer",
    "christian",
    "does",
    "from",
    "have",
    "into",
    "notes",
    "pastor",
    "sermon",
    "should",
    "teaching",
    "that",
    "their",
    "them",
    "then",
    "there",
    "these",
    "they",
    "this",
    "those",
    "through",
    "when",
    "where",
    "which",
    "while",
    "with",
    "would",
}


def _norm_title(title: str) -> str:
    return re.sub(r"[^a-z0-9]+", " ", (title or "").lower()).strip()


def _title_blobs(passages: list[dict]) -> dict[str, str]:
    blobs: dict[str, str] = {}
    for item in passages:
        title = (item.get("title") or "").strip()
        text = (item.get("text") or "").strip()
        if not title or not text:
            continue
        blobs[title] = f"{blobs.get(title, '')}\n{text}".strip()
    return blobs


def _match_retrieved_title(cited: str, titles: Iterable[str]) -> str:
    cited_n = _norm_title(cited)
    if not cited_n:
        return ""
    for title in titles:
        title_n = _norm_title(title)
        if not title_n:
            continue
        if cited_n == title_n or cited_n in title_n:
            return title
        # A Bible quotation can contain a sermon word. It is the title only
        # when the quotation is essentially that title.
        if title_n in cited_n and len(cited_n) <= len(title_n) + 12:
            return title
    return ""


def _fold_marks(text: str) -> str:
    return (text or "").replace("’", "'").replace("‘", "'").replace("`", "'")


def _term_in(term: str, blob: str) -> bool:
    """Match a claim word even when the notes omit the possessive apostrophe."""
    if term in blob:
        return True
    bare = term.replace("'", "")
    return bare != term and bare in blob


def _claim_terms(sentence: str, cited_title: str = "") -> list[str]:
    text = _fold_marks(sentence)
    if cited_title:
        text = re.sub(re.escape(_fold_marks(cited_title)), " ", text, flags=re.I)
    words: list[str] = []
    for word in re.findall(r"[A-Za-z']{4,}", text.lower()):
        if word in _CLAIM_STOP or word in words:
            continue
        words.append(word)
    return words


def _support_ratio(sentence: str, blob: str, cited_title: str = "") -> float:
    terms = _claim_terms(sentence, cited_title)
    if len(terms) < 3:
        return 1.0
    lowered = _fold_marks(blob).lower()
    hits = sum(1 for term in terms if _term_in(term, lowered))
    return hits / len(terms)


def _cited_titles(sentence: str, blobs: dict[str, str]) -> list[str]:
    """A sermon is cited only when the reply names it as the source."""
    found: list[str] = []
    text = sentence or ""
    for match in _TITLE_QUOTE_RE.findall(text):
        title = _match_retrieved_title(match, blobs)
        if title and title not in found:
            found.append(title)
    text_n = _norm_title(text)
    names_a_source = bool(re.search(r"(?i)\b(?:sermon|notes|teaching|according to)\b", text))
    for title in blobs:
        title_n = _norm_title(title)
        if not title_n or title in found:
            continue
        pattern = (
            rf'(?i)\b(?:in|from|according to(?: the teaching in)?)\s+"?{re.escape(title)}"?'
        )
        if re.search(pattern, text) or (names_a_source and title_n in text_n):
            found.append(title)
    return found


def _best_title(sentence: str, blobs: dict[str, str], cited: str = "") -> tuple[str, float]:
    best = ""
    best_score = 0.0
    for title, blob in blobs.items():
        score = _support_ratio(sentence, blob, cited)
        if score > best_score:
            best, best_score = title, score
    return best, best_score


def _subject_hits(blob: str, query: str) -> int:
    lowered = (blob or "").lower()
    return sum(lowered.count(term) for term in _distinctive_terms(query))


def _replace_title(sentence: str, old: str, new: str) -> str:
    """Retitle a citation without rewriting the same words inside the story."""
    if not old or not new or old == new:
        return sentence
    updated = re.sub(
        rf'(["“]){re.escape(old)}(["”])',
        rf"\1{new}\2",
        sentence,
        flags=re.I,
    )
    updated = re.sub(
        rf'(?i)\b((?:in|from|according to(?: the teaching in)?)\s+"?){re.escape(old)}("?)',
        rf"\1{new}\2",
        updated,
    )
    return updated


_SEPARATED_VOICE_RE = re.compile(
    r"(?i)\b(?:in my own words|additional context|not from (?:that|this|the requested) sermon)\b"
)


def _query_names_title(query: str, title: str) -> bool:
    title_n = _norm_title(title)
    return bool(title_n) and title_n in _norm_title(query)


def _primary_title(blobs: dict[str, str], query: str) -> str:
    """The sermon that teaches the question, not a neighbor that only names it."""
    terms = _distinctive_terms(query)

    def score(title: str) -> tuple[int, int]:
        blob = blobs[title].lower()
        weighted = 0
        for index, term in enumerate(terms):
            weighted += blob.count(term) * (len(terms) - index) * 10
        title_n = _norm_title(title)
        if _query_names_title(query, title) or any(term in title_n for term in terms):
            weighted += 100
        return weighted, len(blobs[title])

    return max(blobs, key=score)


def _neighbor_only_hits(sentence: str, primary: str, blobs: dict[str, str]) -> tuple[str, int]:
    """Count claim words that a neighbor sermon has and the requested sermon does not."""
    terms = _claim_terms(sentence)
    primary_blob = _fold_marks(blobs.get(primary) or "").lower()
    best = ""
    best_hits = 0
    for title, blob in blobs.items():
        if title == primary:
            continue
        lowered = _fold_marks(blob).lower()
        only = [
            term
            for term in terms
            if _term_in(term, lowered) and not _term_in(term, primary_blob)
        ]
        hits = len(only)
        if hits > best_hits or (
            hits == best_hits and any(len(term) >= 6 for term in only)
        ):
            best, best_hits = title, hits
    return best, best_hits


def _possessive_neighbor_term(term: str) -> bool:
    bare = term.replace("'", "")
    return bare in {"mothers", "fathers"} or term.endswith("'s")


def _neighbor_claim(sentence: str, primary: str, blobs: dict[str, str], query: str) -> bool:
    """Drop a neighbor's distinctive claim, not a paraphrase that shares ordinary words."""
    title, hits = _neighbor_only_hits(sentence, primary, blobs)
    if not title or _query_names_title(query, title) or hits < 1:
        return False
    primary_blob = _fold_marks(blobs.get(primary) or "").lower()
    neighbor_blob = _fold_marks(blobs.get(title) or "").lower()
    only = [
        term
        for term in _claim_terms(sentence)
        if _term_in(term, neighbor_blob) and not _term_in(term, primary_blob)
    ]
    if any(_possessive_neighbor_term(term) for term in only):
        return True
    if _support_ratio(sentence, blobs.get(primary) or "") >= 0.45:
        return False
    if hits >= 2:
        return True
    # One ordinary shared word, such as experience, is not a neighbor claim.
    return False


def _isolate_headings(text: str) -> str:
    """Put a bold heading on its own line so an emptied section can be removed."""

    def replace(match: re.Match) -> str:
        inner = match.group(1).strip()
        words = inner.split()
        if "." in inner or not 1 <= len(words) <= 8:
            return match.group(0)
        return f"\n\n**{inner}**\n\n"

    return re.sub(r"\*\*([^*\n]{1,90})\*\*", replace, text or "")


def _drop_empty_headings(lines: list[str]) -> list[str]:
    cleaned: list[str] = []
    for index, line in enumerate(lines):
        heading = line.startswith("**") and line.endswith("**")
        if heading:
            following = next((item for item in lines[index + 1 :] if item.strip()), "")
            if not following or (following.startswith("**") and following.endswith("**")):
                continue
        cleaned.append(line)
    return cleaned


def _drop_folded_empty_heading(shaped: str, verified: str) -> str:
    """Remove a heading that shaping turned into a bullet after its content was filtered."""
    verified_lines = [line.strip() for line in (verified or "").splitlines() if line.strip()]
    if not verified_lines:
        return shaped
    last = verified_lines[-1]
    if not (last.startswith("**") and last.endswith("**")):
        return shaped
    title = last.strip("*").strip()
    shaped_lines = (shaped or "").splitlines()
    while shaped_lines and not shaped_lines[-1].strip():
        shaped_lines.pop()
    if not shaped_lines:
        return shaped
    tail = shaped_lines[-1].strip()
    if tail in {title, f"- {title}", f"**{title}**"}:
        shaped_lines.pop()
    return "\n".join(shaped_lines).strip()


def verify_attributed_claims(answer: str, query: str, passages: list[dict]) -> str:
    """Keep a citation only when the named sermon actually says it.

    A line credited to the wrong retrieved sermon is moved to the sermon that
    contains it. A neighbor sermon's lines are dropped when they are folded
    into the requested story without naming that sermon. Extra explanation
    stays only when it is clearly separated from Pastor Don's teaching.
    """
    blobs = _title_blobs(passages)
    if not blobs or not (answer or "").strip():
        return answer or ""
    answer = _isolate_headings(answer)
    primary = _primary_title(blobs, query)
    primary_hits = _subject_hits(blobs[primary], query)
    kept_lines: list[str] = []
    section_neighbor = ""
    for line in (answer or "").splitlines():
        stripped = line.strip()
        if not stripped:
            if kept_lines and kept_lines[-1] != "":
                kept_lines.append("")
            continue
        if stripped.startswith("**") and stripped.endswith("**"):
            section_neighbor = ""
        sentences = re.split(r"(?<=[.!?])\s+", stripped)
        kept_sentences: list[str] = []
        for sentence in sentences:
            piece = sentence.strip()
            if not piece:
                continue
            cited = _cited_titles(piece, blobs)
            drop = False
            for title in cited:
                cited_score = _support_ratio(piece, blobs[title], title)
                best, best_score = _best_title(piece, blobs, title)
                title_hits = _subject_hits(blobs[title], query)
                query_names_title = _query_names_title(query, title)
                primary_support = _support_ratio(piece, blobs[primary], title)
                neighbor_title, neighbor_hits = _neighbor_only_hits(piece, primary, blobs)
                asks_for_these_notes = bool(re.search(r"\bnotes\b", query or "", re.IGNORECASE))
                if (
                    title != primary
                    and not query_names_title
                    and primary_hits >= 1
                    and (
                        neighbor_hits >= 1
                        or asks_for_these_notes
                        or (
                            title_hits <= primary_hits
                            and primary_support < 0.34
                        )
                    )
                ):
                    section_neighbor = title
                    drop = True
                    break
                if cited_score < 0.34 and best and best != title and best_score >= 0.45:
                    piece = _replace_title(piece, title, best)
                    cited_score = best_score
                elif cited_score < 0.28 and best_score < 0.34 and _OWN_VOICE_RE.search(piece):
                    drop = True
                    break
                elif (
                    title != primary
                    and neighbor_title
                    and neighbor_hits >= 2
                    and not _query_names_title(query, neighbor_title)
                ):
                    section_neighbor = neighbor_title
                    drop = True
                    break
            if drop:
                continue
            separated = bool(_SEPARATED_VOICE_RE.search(piece))
            neighbor_title, neighbor_hits = _neighbor_only_hits(piece, primary, blobs)
            if _neighbor_claim(piece, primary, blobs, query):
                section_neighbor = neighbor_title or section_neighbor
                continue
            if section_neighbor and not _query_names_title(query, section_neighbor):
                primary_support = _support_ratio(piece, blobs[primary])
                # Drop only a continued neighbor claim. A later sentence that
                # returns to the requested sermon, or closes the answer, stays.
                if _neighbor_claim(piece, primary, blobs, query) or (
                    neighbor_hits >= 1 and primary_support < 0.45
                ):
                    continue
                section_neighbor = ""
            if not cited:
                primary_support = _support_ratio(piece, blobs[primary])
                best, best_score = _best_title(piece, blobs)
                folded_neighbor = (
                    not separated
                    and best
                    and best != primary
                    and not _query_names_title(query, best)
                    and best_score >= 0.45
                    and primary_support < 0.34
                    and len(_claim_terms(piece)) >= 4
                )
                unmarked_claim = (
                    not separated
                    and primary_support < 0.28
                    and best_score < 0.34
                    and len(_claim_terms(piece)) >= 4
                )
                if folded_neighbor or unmarked_claim:
                    continue
                if _OWN_VOICE_RE.search(piece) and best_score < 0.40 and len(_claim_terms(piece)) >= 4:
                    continue
            kept_sentences.append(piece)
        if kept_sentences:
            kept_lines.append(" ".join(kept_sentences))
    verified = "\n".join(_drop_empty_headings(kept_lines)).strip()
    return verified or answer


def _answers_in_plain_language(text: str) -> bool:
    """A grounded reply that already explains the point stays as the answer."""
    sentences = [piece for piece in re.split(r"(?<=[.!?])\s+", (text or "").strip()) if piece.strip()]
    return _reply_words(text) >= 40 and len(sentences) >= 2


def _asks_for_short_answer(query: str) -> bool:
    """A follow-up that asks for one sentence should stay that short."""
    return bool(
        re.search(
            r"\b(?:one|1) short sentence\b|\bin one sentence\b|\bone sentence\b|\bbriefly\b",
            query or "",
            re.IGNORECASE,
        )
    )


def _note_dump(text: str) -> bool:
    """Raw search text, a TEXT header, or a pasted note block."""
    raw = text or ""
    if re.search(r'(?i)\bthe notes say:', raw):
        return True
    if re.search(r"(?i)\b(?:intro|text)\s*:", raw):
        return True
    return False


def _strip_note_dump(text: str) -> str:
    """Remove a pasted note block and keep the plain sentences around it."""
    kept = []
    for block in re.split(r"\n\s*\n", text or ""):
        piece = block.strip()
        if not piece or _note_dump(piece):
            continue
        kept.append(piece)
    return "\n\n".join(kept).strip()


def _needs_plain_rewrite(answer: str, query: str) -> bool:
    """Rewrite a dump, or a thin answer when the question did not ask for one."""
    if not (answer or "").strip() or _note_dump(answer):
        return True
    if _asks_for_short_answer(query):
        return False
    return not _answers_in_plain_language(answer)


def rewrite_plain_answer(
    query: str,
    draft: str,
    passages: list[dict],
    history: str = "",
    scripture: str = "",
) -> str:
    """One shared rewrite: explain the notes, and do not paste them."""
    context = _passage_context(query, passages) or "(no sermon excerpts found)"
    prior = f"Earlier in this chat:\n{history}\n\n" if history else ""
    scripture_block = f"New King James text:\n{scripture}\n\n" if scripture else ""
    length = (
        "The question asks for a short answer. Give only that short answer."
        if _asks_for_short_answer(query)
        else "Explain the point in short paragraphs of plain language."
    )
    messages = [
        {
            "role": "system",
            "content": (
                "You rewrite a draft answer for Nordin's AI. "
                "Reference the Scripture the notes cite, and add the Nordin commentary "
                "when the excerpts give it. Explain it understandably in your own words. "
                "Credit Pastor Don only with what the excerpts say. "
                "A true detail that does not contradict the sermons may stay, in your own voice. "
                "Do not paste a sermon outline, a TEXT header, a full Bible passage, "
                "or the raw notes. Never return a text dump from the search. "
                "Use short paragraphs and short bullets. Do not add filler. "
                "Unless the question asks for a short answer, finish with a brief conclusion "
                "or one relevant follow-up question. Do not stop in the middle of the explanation. "
                f"{length}"
            ),
        },
        {
            "role": "user",
            "content": (
                f"{prior}{scripture_block}Sermon excerpts:\n{context}\n\n"
                f"Question: {query}\n\nDraft answer:\n{draft}"
            ),
        },
    ]
    return "".join(stream_message_tokens(messages, max_tokens=1400, temperature=0.2)).strip()


def answer_from_passages(draft: str, query: str, passages: list[dict]) -> str:
    """Keep a reply that explains the notes.

    A developed explanation stays. A short answer stays short when the question
    asked for one. Raw sermon notes are not pasted after the reply. When the
    draft cannot be shown, the closest teaching is added in plain sentences,
    without a TEXT header or a pasted note block.
    """
    quote = _from_notes(query, passages)
    source = "\n".join(str(item.get("text") or "") for item in passages)
    missing = _subject_missing(query, passages)
    cleaned = _strip_note_dump(
        _MISSING_WORD_RE.sub(
            "",
            _without_invented_sentences(
                _without_illustration(_without_refusal_sentences(draft), query),
                source,
            ),
        ).strip()
    )
    teaching = _developed_teaching(query, passages) or quote
    if not passages:
        return shape_reply(cleaned or draft or "")
    grounded = bool(cleaned) and (
        _shares_wording(cleaned, quote or source)
        or _overlaps_passage(cleaned, passages)
        or _restates_note(cleaned, passages)
    )
    short = _asks_for_short_answer(query)
    if missing:
        chosen = cleaned if grounded and (_answers_in_plain_language(cleaned) or short) else (teaching or cleaned)
    elif grounded and (_answers_in_plain_language(cleaned) or short):
        chosen = cleaned
    elif grounded and teaching and _reply_words(cleaned) < 40 and not short:
        chosen = f"{cleaned}\n\n{teaching}".strip() if cleaned else teaching
    elif grounded:
        chosen = cleaned
    else:
        chosen = teaching or cleaned
    if (
        teaching
        and not short
        and _reply_words(chosen) < 40
        and teaching not in chosen
    ):
        chosen = f"{chosen}\n\n{teaching}".strip() if chosen else teaching
    chosen = _strip_note_dump(chosen) or chosen
    verified = verify_attributed_claims(chosen, query, passages)
    if _reply_words(verified) < 20 and teaching and teaching not in verified and not short:
        verified = teaching if not verified else f"{verified}\n\n{teaching}".strip()
        verified = verify_attributed_claims(verified, query, passages) or verified
    verified = _strip_note_dump(verified) or verified
    return _drop_folded_empty_heading(shape_reply(verified), verified)


def stream_llm_tokens(
    query: str,
    passages: list[dict],
    history: str = "",
    scripture: str = "",
    started: float | None = None,
) -> Iterator[str]:
    """Yield one reply grounded in the sermon excerpts."""
    started = time.monotonic() if started is None else started
    messages = pastoral_messages(query, passages, history, scripture)
    answer = "".join(stream_message_tokens(messages, max_tokens=1400, temperature=0.2))
    shaped = answer_from_passages(answer, query, passages)
    # A second GPU pass is allowed only while the whole reply can still finish
    # under 15 seconds. The rewrite uses the same excerpts and the same reply.
    if passages and _needs_plain_rewrite(shaped, query) and time.monotonic() - started < 11:
        try:
            rewritten = rewrite_plain_answer(query, shaped or answer, passages, history, scripture)
        except Exception:
            logger.exception("Plain rewrite failed")
            rewritten = ""
        if rewritten:
            shaped = answer_from_passages(rewritten, query, passages)
    yield shaped


def stream_message_tokens(
    messages: list[dict],
    *,
    max_tokens: int,
    temperature: float = 0.2,
) -> Iterator[str]:
    body = {
        "model": vllm_model(),
        "messages": messages,
        "temperature": temperature,
        "max_tokens": max_tokens,
        "stream": True,
    }
    with _post_llm(body) as response:
        for raw in response:
            line = raw.decode("utf-8", errors="replace").strip()
            if not line.startswith("data:"):
                continue
            data = line[5:].strip()
            if not data or data == "[DONE]":
                if data == "[DONE]":
                    break
                continue
            payload = json.loads(data)
            choices = payload.get("choices") or []
            if not choices:
                continue
            delta = choices[0].get("delta") or {}
            text = delta.get("content") or ""
            if text:
                yield text


def source_titles(passages: Iterable[dict]) -> list[str]:
    seen = []
    for passage in passages:
        title = (passage.get("title") or "").strip()
        if title and title not in seen:
            seen.append(title)
    return seen
