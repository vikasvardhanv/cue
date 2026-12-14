"""Benchmark drafting models served by an Ollama server, for the Cadence keyboard.

For each model it runs the same drafting prompts, then reports:
  - first call time (includes loading the model into memory),
  - warm median total seconds per reply,
  - generated tokens per second,
  - a format check: non-empty, one to three short lines, no preamble, no
    leftover reasoning tags.

The format check is a heuristic. Read the saved samples before you pick a model.

Usage (run it through envcrypt if the base URL lives in an encrypted file):

    python3 benchmark_models.py --base-url http://<host>:11434 \
        --models qwen3.6:35b-a3b,qwen3-coder:latest \
        --out /path/to/results.json

Models that do not answer are recorded as unavailable and the run goes on.
"""

from __future__ import annotations

import argparse
import json
import re
import statistics
import time
import urllib.error
import urllib.request

SYSTEM = (
    "You are the user's keyboard. Write only the text they should send, in a "
    "natural tone. No quotes, no preamble, no explanation. Three short lines at most."
)

PROMPTS = [
    ("Priya: Can we meet Thursday at 3pm?", "Say I am free Thursday at 3pm, casual."),
    ("Tom: Did you send the contract?", "Say not yet, I will send it tonight, formal."),
    ("Mum: Are you eating properly?", "Reassure her warmly in two lines."),
    ("Recruiter: Are you open to a call next week?", "Say yes, propose Tuesday or Wednesday, professional."),
    ("Friend: Party on Saturday, you coming?", "Say I cannot make it, sorry, suggest coffee next week."),
]

_THINK = re.compile(r"<think>|</think>", re.I)
_PREAMBLE = re.compile(r"^\s*(sure|certainly|here are|here is|of course)\b", re.I)


def _generate(base_url: str, model: str, screen: str, instruction: str, timeout: float) -> dict:
    body = {
        "model": model,
        "system": SYSTEM,
        "prompt": f"Message on screen:\n{screen}\n\nInstruction:\n{instruction}",
        "stream": False,
        "think": False,
        "options": {"temperature": 0.4, "num_predict": 160},
    }
    req = urllib.request.Request(
        f"{base_url.rstrip('/')}/api/generate",
        data=json.dumps(body).encode(),
        headers={"Content-Type": "application/json"},
    )
    start = time.perf_counter()
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        data = json.loads(resp.read())
    elapsed = time.perf_counter() - start
    tokens = data.get("eval_count") or 0
    eval_seconds = (data.get("eval_duration") or 0) / 1e9
    return {
        "text": (data.get("response") or "").strip(),
        "seconds": elapsed,
        "tokens_per_second": (tokens / eval_seconds) if eval_seconds else None,
    }


def _format_ok(text: str) -> bool:
    if not text or _THINK.search(text) or _PREAMBLE.search(text):
        return False
    lines = [line for line in text.splitlines() if line.strip()]
    return 1 <= len(lines) <= 3 and all(len(line.split()) <= 30 for line in lines)


def benchmark(base_url: str, model: str, timeout: float) -> dict:
    runs = []
    try:
        for screen, instruction in PROMPTS:
            runs.append(_generate(base_url, model, screen, instruction, timeout))
    except (urllib.error.URLError, TimeoutError, OSError) as exc:
        return {"model": model, "available": False, "error": str(exc)[:200]}

    warm = [r["seconds"] for r in runs[1:]]
    speeds = [r["tokens_per_second"] for r in runs if r["tokens_per_second"]]
    passed = sum(_format_ok(r["text"]) for r in runs)
    return {
        "model": model,
        "available": True,
        "first_call_seconds": round(runs[0]["seconds"], 2),
        "warm_median_seconds": round(statistics.median(warm), 2) if warm else None,
        "tokens_per_second_median": round(statistics.median(speeds), 1) if speeds else None,
        "format_pass": f"{passed}/{len(runs)}",
        "samples": [{"prompt": p[0], "reply": r["text"][:300]} for p, r in zip(PROMPTS, runs)],
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--base-url", required=True, help="Ollama server, e.g. http://host:11434")
    parser.add_argument("--models", required=True, help="Comma-separated model tags")
    parser.add_argument("--out", required=True, help="Where to write the JSON results")
    parser.add_argument("--timeout", type=float, default=300.0)
    args = parser.parse_args()

    results = []
    for model in [m.strip() for m in args.models.split(",") if m.strip()]:
        print(f"benchmarking {model} ...", flush=True)
        result = benchmark(args.base_url, model, args.timeout)
        print(json.dumps({k: v for k, v in result.items() if k != "samples"}), flush=True)
        results.append(result)

    with open(args.out, "w") as fh:
        json.dump(results, fh, indent=2)
    print(f"wrote {args.out}")


if __name__ == "__main__":
    main()
