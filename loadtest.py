#!/usr/bin/env python3
"""Small streaming load test for the vLLM endpoint. Standard library only.

Sends 2 x concurrency requests per level, each forced to 256 output tokens, and prints
time to first token (median and slowest) and total output tokens per second.

Run it inside the pod, so your own network does not affect the timings:
  kubectl exec -i deploy/qwen3-1-7b-vllm -- python3 - http://localhost:8000 1 32 128 320 < loadtest.py

Usage: python3 loadtest.py [url] [concurrency ...]
"""
import json
import statistics
import sys
import time
import urllib.request
from concurrent.futures import ThreadPoolExecutor

URL = sys.argv[1] if len(sys.argv) > 1 else "http://localhost:8000"
LEVELS = [int(x) for x in sys.argv[2:]] or [1, 32, 128, 320]
MAX_TOKENS = 256


def one_request(n):
    body = json.dumps({
        "model": "Qwen/Qwen3-1.7B",
        "messages": [{"role": "user", "content": f"Request {n}: explain how a Kubernetes scheduler places a pod."}],
        "max_tokens": MAX_TOKENS,
        "ignore_eos": True,
        "stream": True,
        "stream_options": {"include_usage": True},
    }).encode()
    req = urllib.request.Request(f"{URL}/v1/chat/completions", body, {"Content-Type": "application/json"})
    start, first, tokens = time.perf_counter(), None, 0
    with urllib.request.urlopen(req, timeout=300) as resp:
        for line in resp:
            if not line.startswith(b"data: ") or b"[DONE]" in line:
                continue
            event = json.loads(line[6:])
            if event["choices"] and first is None:
                first = time.perf_counter() - start
            if event.get("usage"):
                tokens = event["usage"]["completion_tokens"]
    assert tokens == MAX_TOKENS, f"expected {MAX_TOKENS} tokens, got {tokens}"
    return first, tokens


print("concurrency  ttft_p50_ms  ttft_max_ms  output_tokens_per_s")
for level in LEVELS:
    start = time.perf_counter()
    with ThreadPoolExecutor(level) as pool:
        results = list(pool.map(one_request, range(level * 2)))
    wall = time.perf_counter() - start
    ttft = [r[0] * 1000 for r in results]
    print(f"{level:11d}  {statistics.median(ttft):11.0f}  {max(ttft):11.0f}  {sum(r[1] for r in results) / wall:19.0f}")
