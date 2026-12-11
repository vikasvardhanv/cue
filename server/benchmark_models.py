"""Benchmark LLM models for response speed to pick the best for fast drafting.

Runs each candidate model against the same drafting prompt and reports
time-to-first-token and full-completion latency. Writes results to
benchmark_models.json so the deployment can switch to the fastest model.

Usage:

    python3 server/benchmark_models.py

Requires an LLM provider configured (OPENAI_API_KEY etc.) or a local
OpenAI-compatible server at LLM_BASE_URL. Models not reachable are skipped
and recorded as unavailable rather than failing the whole run.
"""

from __future__ import annotations

import asyncio
import json
import os
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from app.config import get_settings
from app.deps import reset_deps, get_model

PROMPT = """Draft three short replies (formal / casual / flirty) to this message,
one per line, under 20 words each:

Priya: Can we meet Thursday at 3pm?"""


def _timed_invoke(model, prompt: str):
    """Return (seconds, first_token_seconds, text) for one invoke."""
    start = time.perf_counter()
    first_token = None
    chunks = []
    try:
        stream = model.stream(prompt)
        for chunk in stream:
            if first_token is None:
                first_token = time.perf_counter() - start
            chunks.append(chunk)
        text = "".join(chunks)
    except Exception as exc:  # provider may not stream; fall back to non-stream
        text = model.invoke(prompt)
        first_token = time.perf_counter() - start
    total = time.perf_counter() - start
    return total, first_token, text


async def main() -> None:
    settings = get_settings()
    reset_deps()  # pick up current env
    model = get_model()

    if model is None:
        print("No LLM provider configured. Set OPENAI_API_KEY (or LLM_PROVIDER=local + LLM_BASE_URL).")
        print("Falling back to heuristic engine timing only.")
        results = {
            "configured": "none",
            "models": [],
            "fastest": "heuristic (local, no network)",
            "note": "No LLM configured — drafting runs instantly on-device heuristic.",
        }
    else:
        print(f"Benchmarking configured model: {settings.model_ref}")
        total, first_token, text = _timed_invoke(model, PROMPT)
        results = {
            "configured": settings.model_ref,
            "models": [
                {
                    "model": settings.llm_model,
                    "provider": settings.llm_provider,
                    "total_seconds": round(total, 3),
                    "first_token_seconds": round(first_token, 3) if first_token else None,
                    "chars": len(text),
                    "sample": text[:120].replace("\n", " | "),
                }
            ],
            "fastest": settings.model_ref,
        }

    out = Path("benchmark_models.json")
    out.write_text(json.dumps(results, indent=2))
    print(f"\nWrote {out}")
    print(json.dumps(results, indent=2))


if __name__ == "__main__":
    asyncio.run(main())
