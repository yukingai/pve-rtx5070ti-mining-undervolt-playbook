**English** | [简体中文](./rtx5070ti-undervolt-tuning-report.md)

# Dual RTX 5070 Ti (PVE + Ubuntu) `+400 MHz` Undervolt & Locked-Clock Exploration Log and Reuse Guide

> **Test platform**: PVE host (ASUS AM5 board with `nct6799` sensor + AMD Ryzen 9 9950X + 64 GB DDR5) + Ubuntu 24.04.3 LTS VM with 2× NVIDIA GeForce RTX 5070 Ti passed through, driver `nvidia-driver-620-server-open` `620.70.06`  
> **Load model**: `krig-miner v1.8.2` running PearlHash (a Tensor Core matrix-multiply-intensive workload with hardware load characteristics very close to local LLM prefill / fine-tuning)  
> **Companion script**: [`scripts/gpu/gpu_undervolt.py`](../scripts/gpu/gpu_undervolt.py) (zero external dependencies, usable as-is on AI workstations)

---

## 1. Key Conclusions (Final Settings)

After 5 stages and multiple rounds of wall-meter-calibrated measurements, the optimal profiles for this machine's dual RTX 5070 Ti cards per scenario are:

| Scenario | Core offset | Clock cap | Power limit | Measured wall power (system) | Per-card power / temp / fan | Notes |
| :--- | :---: | :---: | :---: | :---: | :---: | :--- |
| **Silent daily care / 24h mining** (`eco`) | **`+400 MHz`** | **`2450 MHz`** | 250W | **392W** | 143W / 144W · **62 °C** · 39–52% | True system efficiency **`0.853 TH/W`** (+47% vs. stock) |
| **Recommended for local LLM inference** (`llm`) | `+250 MHz` | `2550 MHz` | 250W | ~430W | ~165W · ~64 °C · ~55% | Near-zero loss in token speed, +150 MHz of stability headroom |
| **Fine-tuning / long training runs** (`train`) | `+150 MHz` | `2650 MHz` | 250W | ~470W | ~185W · ~67 °C · ~60% | Prioritizes 100% numerical stability, no training `NaN`s |
| **Stock defaults (reference)** (`reset`) | `+0 MHz` | Uncapped (~2767) | 300W (min 250W) | ~648W | 250W / 250W · **82 °C** · 90–97% | Loud, extremely hot, system efficiency only `0.58 TH/W` |

---

## 2. Why "Positive Offset + Locked Clock Cap" Must Be Combined

1. **Hardware floor discovery**: Measured via `nvidia-smi -q -d POWER`, these two RTX 5070 Ti cards have the vBIOS minimum power limit hard-locked at **250W** — it cannot be lowered directly with `-pl 200`.
2. **Limits of clock-locking alone**: Using only `nvidia-smi -lgc 300,2400` (at `+0` offset) does drop power to ~175W and temperatures to ~68 °C, but the hashrate falls to `330 TH/s`.
3. **V/F curve shifting (undervolt overclocking) principle**:
   - **`--offset +400 MHz`**: Shifts the entire voltage-frequency curve up by 400 MHz so the chip reaches the target frequency at a lower voltage (this is what **saves power and lowers temperature**).
   - **`--max-clock 2450 MHz`**: Fits the card with a speed limiter, preventing it from riding the raised curve up into the unstable high-voltage region above `3100+ MHz` (this is what keeps it **stable, off the power ceiling, and away from driver crashes**).
   - **Neither works without the other**: Adding only the offset without a clock cap causes power to bounce back to 250W and the card to crash instantly in the high-frequency range.

---

## 3. Complete Exploration & Measurement Log

### Stage 1: Platform noise reduction (PVE host)
Before touching the GPUs, eliminate idle host power draw and heat-soak interference (now baked into the PVE `/root/pve-mode.sh` script):
- **CPU noise reduction**: PVE's default `performance` governor made the idle 9950X repeatedly boost to 5.5 GHz (~46W). Switching to `powersave` + `power` preference + disabling `boost` brought CPU package power down to **~26W** (near the hardware floor for dual CCD + I/O die).
- **Onboard WiFi unload**: `modprobe -r mt7921e` to unload the idle MT7922 wireless card.
- **Case exhaust takeover**: Loaded the `nct6775` module to expose the ASUS board's `nct6799` sensors, identified `pwm2` (linked to `Fan2 + Fan5`) as case exhaust, with one-shot settings of `60% / 80% / 100%`.

### Stage 2: Progressive probing of the offset safety margin (`+0 → +250 → +300 → +350`)
| Stage | Settings (offset / clock) | Dual-card hashrate | GPU power | Estimated/measured wall power | Temp / fan | Verdict |
| :--- | :---: | :---: | :---: | :---: | :---: | :--- |
| ① Baseline | `+0` / 250W uncapped | 377.8 TH/s | 500W | ~648W | 82 °C / 80 °C (90–97%) | Too hot, too loud; system efficiency only `0.58 TH/W` |
| ② Clock lock only | `+0` / `2100 MHz` | 288.0 TH/s | 264W | ~370W | 63.7 °C / 62.9 °C | Confirmed clock-locking drops temperatures immediately |
| ③ Clock lock only | `+0` / `2400 MHz` | 329.8 TH/s | 354W | ~469W | 67–71 °C | Balanced, but undervolt headroom remained |
| ④ Undervolt step 1 | `+250` / `2700 MHz` | 371.1 TH/s | 418W | ~540W | 71–74 °C | Ran 1h19m straight with `188 accepted / 0 rejected` |
| ⑤ High clock, side panel off | `+300` / `2850 MHz` | 391.4 TH/s | 461W | ~587W | 72–74 °C | Beat stock hashrate, but efficiency fell to `0.67 TH/W` |
| ⑥ Low-temp, high-efficiency | `+350` / `2600 MHz` | 356.1 TH/s | 333W | **446W (measured)** | 64 °C / 64 °C | First time system efficiency broke `0.80 TH/W` |

### Stage 3: Two rounds of wall-meter-calibrated sweeps at `+350 MHz`
With the offset fixed at `+350 MHz`, each of `2300 / 2450 / 2600 / 2750 MHz` ran 2 rounds (35 s each) while wall power was logged manually:

| Step (`+350`) | Two wall readings | Avg wall power | Avg hashrate | **True system efficiency** | Marginal efficiency vs. next step |
| :--- | :---: | :---: | :---: | :---: | :---: |
| `2300 MHz` | 373 / 375W | 374.0W | 314.9 TH/s | 0.842 TH/W | Baseline |
| **`2450 MHz`** | 403 / 405W | **404.0W** | **335.4 TH/s** | **0.830 TH/W** | **+30W buys +20.5 TH/s (0.68 TH/W)** |
| `2600 MHz` | 449 / 443W | 446.0W | 355.7 TH/s | 0.798 TH/W | +42W buys +20.3 TH/s (0.48 TH/W) |
| `2750 MHz` | 513 / 516W | 514.5W | 376.7 TH/s | 0.732 TH/W | +68.5W buys +21.0 TH/s (0.31 TH/W) |

> **Knee point found**: Above `2450 MHz`, the power cost of each additional ~20 TH/s jumped steeply from `30W` to `42W → 68.5W`.

### Stage 4: Pushing to `+400 MHz` — three calibrated sweeps and thermal-lag verification
After the pool accumulated **`2260 Valid / 0 Invalid`** shares confirming good silicon, `+400 MHz` was tested further (35 s × 3 rounds per step, zero errors, zero dropped cards):

| Step (`+400`) | 3 wall readings | 3-round avg / steady-state | 3-round avg hashrate | 3-round avg GPU power | **Steady-state system efficiency** |
| :--- | :---: | :---: | :---: | :---: | :---: |
| `2300 MHz` | 368 / 382 / 379W | 376.3W *(cold steady ~368W)* | 314.8 TH/s | 271.4W | ~0.855 TH/W |
| **`2450 MHz`** (final) | 396 / 402 / 399W | 399.0W ***(steady-state measured 392W)*** | **334.2 TH/s** | **286.3W** | **`0.853 TH/W`** 🏆 |
| `2600 MHz` | 439 / 438 / 440W | 439.0W | 355.5 TH/s | 328.1W | 0.810 TH/W |
| `2750 MHz` | 505 / 503 / 499W | 502.3W | 378.2 TH/s | 385.7W | 0.753 TH/W |

#### Key experimental observations (avoid these pitfalls on retests)
- **Thermal lag and fan inertia**: In rounds 2 and 3, jumping straight from the hot `2750 MHz` step (68 °C / 60% fan) back to `2300 MHz` consumed an extra **10–14W** within 35 s due to residual silicon heat (thermal leakage) and fans that hadn't yet slowed down.
- **Steady-state calibration**: After idling locked at `2450 MHz (+400)` for 5 minutes, actual steady-state wall power settled back to **`392W`**, with both cards sitting neatly at **62 °C / 143W & 144W / fans 52% & 39%**.
- **Final comparison (`2450` vs `2600`)**: Moving up to `2600 MHz` costs **+47W (+12% system power)** for only **+21.3 TH/s (+6.4% hashrate)** — marginal efficiency falls to `0.453 TH/W`. Hence **`2450 MHz (+400)`** was locked in for the long-duration stability soak.

---

## 4. Using `gpu_undervolt.py` on an AI Workstation

Copy [`scripts/gpu/gpu_undervolt.py`](../scripts/gpu/gpu_undervolt.py) onto your Ubuntu AI workstation VM (e.g. `/usr/local/bin/gpu_undervolt.py`). **No third-party Python packages are required** — just run it:

```bash
# 1. Local LLM inference with Ollama / vLLM / llama.cpp (recommended: +250 MHz / 2550 MHz)
sudo python3 gpu_undervolt.py llm

# 2. LoRA fine-tuning / long training runs (NaN-safe: +150 MHz / 2650 MHz)
sudo python3 gpu_undervolt.py train

# 3. Ultra-quiet daily care (validated on this box: +400 MHz / 2450 MHz, wall ~392W / 62 °C)
sudo python3 gpu_undervolt.py eco

# 4. Arbitrary custom settings (e.g. only GPU 0 at +300 MHz / 2500 MHz)
sudo python3 gpu_undervolt.py custom --gpus 0 --offset 300 --max-clock 2500 --pl 250

# 5. Show current offsets, clocks, power and temperature for all GPUs
python3 gpu_undervolt.py status

# 6. One-shot restore to factory defaults (a VM reboot also restores automatically)
sudo python3 gpu_undervolt.py reset
```

### A General 4-Step Methodology for Tuning New Cards the Same Way
1. **Find the floor**: Start with `nvidia-smi -q -d POWER` to read the vBIOS's minimum/default power limits.
2. **Offset first, then lock the clock**: Begin from a conservative offset (e.g. `+150 → +250 → +300`) while capping a mid-high clock (e.g. the frequency corresponding to ~70% TDP); watch for 30 minutes to confirm zero CUDA errors.
3. **Evenly-spaced sweep + wall-meter calibration**: Fix the offset and measure 3–4 points spaced `150 MHz` apart (sweep from low to high frequency, or allow ~2 minutes of thermal soak per step to cancel fan/heat-lag effects); use **true performance ÷ wall system power** to locate the marginal-efficiency knee.
4. **Layer margins per scenario**: For the final 24/7 or inference profile, back off `50–150 MHz` of offset from the measured stability limit to guarantee zero crashes around the clock.
