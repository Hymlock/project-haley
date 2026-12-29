import json, pathlib, runpy, sys, time
import psutil

contract, weights, pcm = sys.argv[1:]
sys.argv = [contract, weights, pcm]
model = runpy.run_path(contract)
np = model["np"]
process = psutil.Process()
pcm = np.zeros((1, 1280), dtype=np.float32)
state = model["warm"]
rss_start = process.memory_info().rss
rss_max = rss_start
wall = time.perf_counter()
cpu = time.process_time()
durations = []
hits = 0
# Paced 20 seconds, one 80-ms 16 kHz synthetic silence frame each cycle.
for n in range(250):
    start = time.perf_counter()
    score, state = model["run"](pcm, state)
    durations.append(time.perf_counter() - start)
    hits += score > .50
    if n % 25 == 0:
        rss_max = max(rss_max, process.memory_info().rss)
    delay = wall + (n + 1)*.08 - time.perf_counter()
    if delay > 0:
        time.sleep(delay)
elapsed = time.perf_counter()-wall
assert hits == 0 and len(durations) == 250
print(json.dumps({"paced_seconds":round(elapsed, 2), "process_cpu_seconds":round(time.process_time()-cpu, 3),
  "step_p95_ms":round(sorted(durations)[237]*1000, 3),
  "process_rss_start_mib":round(rss_start/(1024*1024), 1),
  "process_rss_max_sample_mib":round(rss_max/(1024*1024), 1),
  "missed_frame_budget":sum(x >= .08 for x in durations), "hits":hits}))