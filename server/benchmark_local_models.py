"""Benchmark the on-device MLX models in the Cadence app, on a Mac.

The phone runs the same MLX 4-bit checkpoints (see ios/Cue/LocalModelCatalog.swift).
This script runs them with mlx-lm on Apple silicon, using the same prompts and
format check as benchmark_models.py. It is a proxy: an iPhone has less memory and
a different GPU, so measure on the phone before you set a default.

Setup (scratch venv, not the server venv):

    python3 -m venv mlxenv && mlxenv/bin/pip install mlx-lm

Usage, one model at a time so disk and memory stay small:

    mlxenv/bin/python benchmark_local_models.py \
        --models mlx-community/Qwen2.5-0.5B-Instruct-4bit \
        --out results_local.json
"""

from __future__ import annotations

import argparse
import json
import statistics
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from benchmark_models import PROMPTS, SYSTEM, _format_ok  # noqa: E402

MAX_TOKENS = 160


def _prompt_text(tokenizer, screen: str, instruction: str) -> str:
    messages = [
        {"role": "system", "content": SYSTEM},
        {"role": "user", "content": f"Message on screen:\n{screen}\n\nInstruction:\n{instruction}"},
    ]
    try:
        return tokenizer.apply_chat_template(messages, add_generation_prompt=True, enable_thinking=False)
    except TypeError:
        return tokenizer.apply_chat_template(messages, add_generation_prompt=True)


def benchmark(repo: str) -> dict:
    from mlx_lm import generate, load

    start = time.perf_counter()
    try:
        model, tokenizer = load(repo)
    except Exception as exc:  # noqa: BLE001 - record and move on
        return {"model": repo, "available": False, "error": str(exc)[:200]}
    load_seconds = time.perf_counter() - start

    runs = []
    for screen, instruction in PROMPTS:
        prompt = _prompt_text(tokenizer, screen, instruction)
        t0 = time.perf_counter()
        text = generate(model, tokenizer, prompt=prompt, max_tokens=MAX_TOKENS, verbose=False)
        elapsed = time.perf_counter() - t0
        tokens = len(tokenizer.encode(text))
        runs.append({"text": text.strip(), "seconds": elapsed, "tokens": tokens})

    warm = [r["seconds"] for r in runs[1:]]
    speeds = [r["tokens"] / r["seconds"] for r in runs if r["seconds"] > 0 and r["tokens"]]
    passed = sum(_format_ok(r["text"]) for r in runs)
    return {
        "model": repo,
        "available": True,
        "load_seconds": round(load_seconds, 2),
        "first_call_seconds": round(runs[0]["seconds"], 2),
        "warm_median_seconds": round(statistics.median(warm), 2) if warm else None,
        "tokens_per_second_median": round(statistics.median(speeds), 1) if speeds else None,
        "format_pass": f"{passed}/{len(runs)}",
        "samples": [{"prompt": p[0], "reply": r["text"][:300]} for p, r in zip(PROMPTS, runs)],
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--models", required=True, help="Comma-separated Hugging Face repo ids")
    parser.add_argument("--out", required=True)
    args = parser.parse_args()

    results = []
    for repo in [m.strip() for m in args.models.split(",") if m.strip()]:
        print(f"benchmarking {repo} ...", flush=True)
        result = benchmark(repo)
        print(json.dumps({k: v for k, v in result.items() if k != "samples"}), flush=True)
        results.append(result)

    with open(args.out, "w") as fh:
        json.dump(results, fh, indent=2)
    print(f"wrote {args.out}")


if __name__ == "__main__":
    main()
