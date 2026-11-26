# TASK-08: Long-run Soak, Hot-Switching Chaos, Rate Saturation & Benchmarking

## Task Information
- **Task ID**: `TASK-08`
- **Title**: Long-run Soak, Hot-Switching Chaos, Rate Saturation & Performance Benchmarking
- **Phase**: Phase 4 (Integration, Loopback Harness & Soak Testing)
- **Status**: Ready for Implementation

---

## Problem / Objective

Production radar deployments require unwavering long-term stability, zero memory leaks over multi-day sessions, resilience against aggressive transport switching, and deterministic behavior under maximum sampling rate saturation (100 Hz).

This task implements the soak, chaos, and performance benchmarking framework:
1. **Long-Run Soak Test Runner (`soak_chaos_runner.py`)**:
   - Executes multi-hour stress runs (standard 2-hour benchmark processing > 720,000 CSI frames @ 100 Hz).
   - Monitors edge node memory leak via telemetry `heap_free`, macOS host RSS memory consumption, sequence number monotonicity, and dropped frame counters.
2. **Hot-Switching Chaos Engine**:
   - Aggressively hammers the system with random, non-deterministic state changes:
     - High-frequency transport flipping (`USB` $\longleftrightarrow$ `UDP` $\longleftrightarrow$ `BOTH`) at 2 to 5 Hz.
     - Dynamic rate modulation between 10 Hz, 20 Hz, 50 Hz, and 100 Hz.
     - Dynamic target IP flipping between DHCP gateway and static targets.
     - Noise injection: introduces bit flips, truncated COBS frames, invalid CRC-16 checksums, and random byte bursts.
3. **Throughput & Latency Benchmark Suite (`benchmark_throughput.py`)**:
   - Benchmarks raw ingest capacity, parsing throughput (frames/sec), DSP pipeline latency, and end-to-end frame turnaround time on macOS.
4. **Swift Native Soak & Stress Test Suite (`SoakStressTests.swift`)**:
   - Comprehensive headless stress test verifying that `TransportManager`, `WireProtocolParser`, and `PresenceDetector` operate indefinitely without memory accumulation or deadlocks.
5. **Python Benchmark Test Suite (`test_performance_benchmarks.py`)**:
   - Pytest suite asserting performance SLAs (latency < 2 ms, parsing rate > 10,000 frames/sec in memory).

---

## File Ownership

This task exclusively owns the following 4 files. No other task in Phase 4 or any other phase may modify these files:
- [tools/soak_chaos_runner.py](../../../../tools/soak_chaos_runner.py)
- [tools/benchmark_throughput.py](../../../../tools/benchmark_throughput.py)
- [macOS/CSIRadarTests/SoakStressTests.swift](../../../../macOS/CSIRadarTests/SoakStressTests.swift)
- [tests/test_performance_benchmarks.py](../../../../tests/test_performance_benchmarks.py)

---

## Technical Specifications & Architecture

### 1. Long-Run Soak & Chaos Runner (`soak_chaos_runner.py`)
- **Execution Profile**:
  - Connects to physical hardware or mock node.
  - Locks rate to **100 Hz Max Performance**.
  - Logs telemetry at 1.0 Hz to CSV/JSON:
    - Host timestamp, ESP sequence, `heap_free`, `uptime_ms`, `actual_hz`, `dropped_frames`, macOS memory RSS.
- **Chaos Injection Mode**:
  - Probability-driven state perturbations:
    - $P(\text{Switch Transport}) = 0.05$ per second.
    - $P(\text{Modulate Rate}) = 0.05$ per second.
    - $P(\text{Corrupt Packet}) = 0.02$ per packet.
  - Asserts that both node and host recover framing lock automatically following corruption.

### 2. Throughput & Latency Benchmarking (`benchmark_throughput.py`)
- Measures:
  1. **Link Utilization**:
     - At 100 Hz with 152-byte CSI frames:
       $$\text{Raw Baud Rate Required} = 100 \times (152 + 2\text{ COBS} + 2\text{ delim}) \times 10\text{ bits} = 156.0\text{ kbps}$$
       At 921,600 baud, link utilization is $\approx 16.9\%$, leaving ample headroom.
  2. **Parser Throughput**:
     - Measures how many frames/sec `COBSDecoder` and `WireProtocolParser` can decode in memory. Target: $> 50,000\text{ frames/sec}$ on Apple Silicon.
  3. **End-to-End Pipeline Latency**:
     - Evaluates delay from byte ingestion to presence state computation. Target: $< 2.0\text{ ms}$.

### 3. Swift Native Soak & Stress Tests (`SoakStressTests.swift`)
- Ingests 100,000 synthetic frames into `TransportManager` and `PresenceDetector` in a tight loop.
- Asserts that macOS process memory delta $\Delta \text{RSS} < 5\text{ MB}$ (verifying no circular references or uncollected buffers in the ring buffer or view models).
- Asserts zero deadlock under concurrent command dispatch and packet ingestion.

---

## Acceptance Criteria

1. **2-Hour 100 Hz Soak Stability**:
   - System runs continuously for 2.0 hours (720,000 frames @ 100 Hz) with:
     - Zero unhandled exceptions or crashes.
     - `dropped_frames` counter on node remains $\le 0.01\%$ of total frames.
     - ESP32 free heap remains flat (net leakage $\Delta \text{heap} = 0$).
     - macOS host memory RSS delta $< 10\text{ MB}$ over the 2-hour duration.
2. **Chaos Hot-Switching Resilience**:
   - Rapidly switching transport between USB, UDP, and BOTH at 5 Hz over 500 iterations results in 0 parser lockups or thread deadlocks.
3. **Corrupted Packet Recovery**:
   - Ingesting intentionally corrupted packets (truncated frames, random garbage, inverted CRC bytes) results in safe frame drops with zero crashes.
   - Host re-synchronizes framing lock within $\le 2$ delimiter bytes (`0x00`) upon receipt of valid data.
4. **Latency & Throughput SLA**:
   - End-to-end DSP processing latency is $< 2.0\text{ ms}$ per frame at 100 Hz.
   - macOS host CPU usage is $< 8\%$ on Apple Silicon during 100 Hz continuous processing.

---

## Test Plan & Verification Criteria

### Step 1: Execute Performance Benchmarks
Run Python performance benchmark suite:
```bash
python3 tools/benchmark_throughput.py --target-hz 100 --duration 60
pytest tests/test_performance_benchmarks.py -v
```
*Verification Criteria*: Average parser latency < 100 µs; zero dropped frames at 100 Hz.

### Step 2: Swift Soak Stress Test
Execute the Swift memory and concurrency stress test:
```bash
swift test --filter SoakStressTests
```
*Verification Criteria*: 100,000 frames processed; memory stable; all assertions pass.

### Step 3: Run Soak & Chaos Runner (15-Minute CI Smoke / 2-Hour Soak)
Execute the chaos test runner:
```bash
python3 tools/soak_chaos_runner.py --duration 900 --chaos --report-file soak_report.json
```
*Verification Criteria*: Zero crashes; `soak_report.json` indicates 0 unrecovered frame errors, 0 memory leaks, and 100% command ACK receipt.
