# RTX 3090 gpu_unlock on SteamOS — measured, with numbers

Lifts the BF16/FP16 tensor-core cap on an RTX 3090 (GA102) under SteamOS by
writing the GPU's speed selectors before the driver initialises the card. It is
**not** a VBIOS flash and **not** a patched driver: the unmodified NVIDIA
`610.43.03` driver is loaded afterwards, at the unlocked rate.

Everything here was measured on one machine. The numbers are below, including
where it does **not** help.

## Disclaimer

- Experimental and unsupported by NVIDIA and Valve. **No warranty.**
- It has been verified on **one** card: RTX 3090 GA102, driver 610.43.03,
  kernel `7.2.7-valve2-2-neptune-72`, PCIe x8. Other drivers, kernels or boards
  may hang or produce wrong results.
- Upstream `gpu-unlock` has reports of stuck clocks and of silently wrong
  results. Always check numerics, not just speed — the included bench does.
- Worst case is a hard freeze during the unlock. It is recoverable with a power
  cycle, and the boot unit disarms itself *before* unlocking, so the next boot
  is always stock. The machine can still boot to the desktop without the 3090
  driver, so this cannot make the system unbootable.
- Nothing in `/usr`, the bootloader, the kernel command line or the initramfs is
  modified. One file in `/etc/modprobe.d`, one systemd unit, and files under
  `/var/tmp/gpu-unlock`.

## Results (same card, same suite, cold boot for each state)

| metric | stock (locked) | unlocked | change |
|---|---|---|---|
| BF16 GEMM 8192³ | 72.2 / 71.3 TFLOPS | **116.0 TFLOPS** | **1.60–1.63×** |
| FP16 GEMM 8192³ | 70.4 / 69.4 TFLOPS | **115.7 TFLOPS** | **1.65×** |
| TF32 GEMM 8192³ | 38.9 / 38.9 TFLOPS | **65.3 TFLOPS** | **1.68×** |
| FP32 GEMM 8192³ | 25.1 / 25.4 TFLOPS | 25.5 TFLOPS | none (control) |
| INT8 `_int_mm` 4096³ | 70.6 / 69.4 TOPS | 64.7 TOPS | −7% |
| memory copy | 842.9 / 844.7 GB/s | 844.4 GB/s | none (control) |
| peak temp under load | 53 °C | 53 °C | none |
| peak board power | 342–344 W | 349 W | at the 350 W cap |
| peak SM clock | 1875–1980 MHz | 1590 MHz | lower, more work/clock |

Two stock runs are shown because the first thing to check is repeatability:
TF32 and the controls reproduce exactly. FP32 and memory copy are unchanged,
which is what you want to see — the unlock changes the tensor-core issue rate,
not the card's bandwidth or its CUDA-core rate.

Unlocked runs at *lower* clocks (1590 MHz vs ~1900) while doing 1.6× the work,
so performance per watt goes up as well: both states sit against the same 350 W
power limit, and the unlocked card spends that budget on more tensor
throughput instead of more clock.

### This installer, run end-to-end (2026-12-12)

Installed from the published one-liner on the same machine, then:

| step | result |
|---|---|
| `install.sh` arm + reboot | firmware extracted (16 files), driver blacklisted, rebooted |
| cold boot, unlock | `stage=flr ... ss0=0x88888888 ss1=0x8`, `gpu_unlock: unlocked` at 14.5 s |
| BF16 on the installer-unlocked card | **117.4 TFLOPS**, TF32 65.3, numerics correct |
| "Do you see this message?" unanswered | rebooted itself after 30 s |
| after that reboot | stock driver, **BF16 71.8 / FP16 69.6 / TF32 39.0** — baseline restored |
| second run, plain `systemctl reboot` instead of a power-off | unlocked again: **BF16 116.6**, FP16 112.9, TF32 64.9 |
| guard fired on that run too | rebooted, then **BF16 71.9 / FP16 69.5 / TF32 38.9** |
| third run, desktop popups | install popup answered "Continue", unlocked, **BF16 116.6** by the boot unit, guard popup answered "keep" |
| permanent mode, two reboots | auto-unlocked both times, no interaction, detector 136-138 |
| fallback test (module hidden) | stock driver restored, CUDA working, block re-armed for the next boot |
| real app bench, stock vs unlocked | SDXL 5.47 s -> 3.97 s with bit-identical output; LLM prefill 2024 -> 2349 tok/s |
| `install.sh --revert` | blacklist, unit and `/var/tmp/gpu-unlock` all gone |

### PCIe x8, not x16

This card is on a **PCIe x8** link (the slot can do x16, only 8 lanes are
trained). That does **not** reduce the numbers above: tensor-core GEMM happens
on the card and this suite transfers nothing per iteration. It does mean
everything PCIe-bound — model load time, host↔device copies, multi-GPU or
offload setups — is already limited by the slot, and someone with the same card
on x16 should expect the same compute gain plus faster transfers. Any
"benefit" numbers you see elsewhere that include loading a model will look
worse than these for that reason.

## Real workload shapes, not just 8192³

Same card, same code, one boot per state:

| shape | stock | unlocked | change |
|---|---|---|---|
| FFN layer 1024 x 11008 x 4096 (BF16) | 57.7 TFLOPS, 1.600 ms | **110.5 TFLOPS, 0.835 ms** | **1.91×** |
| decode GEMV 1 x 11008 x 4096 (BF16) | 164.5 µs | **109.0 µs** | **1.51×** |

The FFN shape is what a transformer actually does per token batch, and the gain
there is larger than the 8192³ number. The decode-shaped GEMV sits at the
memory roofline once unlocked (~844 GB/s), so treat that one with suspicion:
it is a single run per state and memory-bound work should not care.

## Real applications: image generation and LLM tokens

The pipelines that actually run on this machine. Stock rows were taken the same
day on the same rig with the same model files, seeds and harness; unlocked rows
after the permanent install. Different boots, identical software.

SDXL 1024x1024, 20 steps, euler/normal, cfg 6, batch 1 (Juggernaut-XL v9),
ComfyUI's own `execution_start` -> `execution_success`, 3-5 measured runs per cell:

| config | server time | vs stock, no flags |
|---|---|---|
| stock, no extra flags | 5.47 s | - |
| stock + ComfyUI `--fast fp16_accumulation autotune` | 4.35 s | 1.26x |
| **unlocked, no extra flags** | **3.97 s** | **1.38x** |
| **unlocked + `fp16_accumulation autotune`** | **3.79 s** | **1.44x** |

Two things worth knowing:

- The unlock alone beats the userspace flag alone (3.97 s vs 4.35 s), and the flag
  on top is only another 5 %. Both address the same dimmer - fp16 GEMMs that
  accumulate in fp32 - but the unlock does it in hardware.
- **The image is bit-identical.** Same seed, stock vs unlocked with no flags:
  max pixel difference 0, 100 % of pixels identical, on all three seeds measured
  (`results/sdxl-pixel-diff.json`). The unlock changes only how fast the same
  arithmetic runs. (`fp16_accumulation` is the setting that changes output:
  1.2-1.8/255 mean pixel drift, max 175/255.)

LLM tokens through llama.cpp, qwen4-35b Q4_K_M, 2038-token prompt, 200 generated,
temperature 0, `-b 4096 -ub 1024`, 3 runs:

| | prefill tok/s | decode tok/s | VRAM on the card |
|---|---|---|---|
| stock | 2024 | 73.1 | 23167 MiB |
| unlocked | 2349 (+16 %) | 78.8 (+8 %) | 23109 MiB |

Both states used the same `-b 4096 -ub 1024` config and the same layer split
(58 MiB apart), so the delta is the card, not the model placement.

Prefill is tensor-core bound and gains; decode is mostly memory-bandwidth bound
and gains little. Both sit below the 1.6x GEMM figure because sampling, host sync
and KV-cache work are unaffected. SDXL holds 349 W in both states, so the 350 W
board limit - not the tensor cores - is what caps image generation.

## Downsides and limits

Nothing got hotter or hungrier: 53 °C peak and 342-349 W in both states, because
both sit against the same 350 W limit. What you do take on:

- **Driver pinned to 610.43.03.** The module's firmware path is compiled in. A
  driver update means `update.sh` will refuse until gpu_unlock supports it, and
  you run stock (with the safety net) until then.
- **Module is per kernel.** A kernel update needs a rebuild (`update.sh`);
  without it the fallback runs stock.
- **Upstream instability reports** (stuck clocks, one silent-wrong-results case)
  apply to this too. `detect.py` and `bench/benches.py` check numerics, use them.
- **PCIe x8**: not a factor for these numbers, but any model-loading or offload
  benchmark will be slot-limited regardless of the unlock.
- This was verified on **one** card and **one** SteamOS build.

## What it is actually worth

Benefit only where the kernel is bound by tensor-core issue rate. Real workloads:

- **BF16/FP16 training or inference with large GEMMs**: real ~1.6× win.
- **Image generation (SDXL, 1024², 20 steps)**: **1.38× of stock as measured
  here**, 1.44× with ComfyUI's fp16-accumulation flag on top. Short of 1.6×
  because the board sits against its 350 W limit.
- **Quantized GGUF**: prefill +16 %, decode +8 % - decode is memory-bandwidth
  bound and the upstream repo quotes 0 % for it, which is close to what we see.
- **FP32 work**: unchanged.

## Requirements

- SteamOS 3.x on x86_64, an RTX 3090 (`10de:2204`), NVIDIA driver **610.43.03**
  (the firmware path is compiled into the module).
- `podman` or `docker` **only if** there is no prebuilt module for your exact
  kernel. This repo ships one for `7.2.7-valve2-2-neptune-72`.
- ~400 MB of download and ~800 MB free under `/var/tmp` for the firmware
  extraction (the NVIDIA installer is fetched but never executed or installed).
  Everything is staged under `/var/tmp/gpu-unlock` because SteamOS gives `/var`
  only 230 MB, which cannot hold the 109 MB firmware tree.

## Permanent install (opt-in, after you have seen it work)

```sh
sudo bash install.sh --permanent     # unlocks on every boot, survives reboots
sudo bash detect.py                  # "UNLOCKED" / "STOCK" verdict
sudo bash update.sh && sudo reboot   # after a SteamOS or driver update
sudo bash install.sh --revert        # remove everything
```

What permanent mode adds:

| piece | why |
|---|---|
| `gpu-unlock.service` | unlocks before any driver binds, on every boot, quietly |
| `gpu-unlock-fallback.timer` (45 s) | if nvidia is not loaded by then, restores the stock driver and re-arms for the next boot |
| `block.sh` on every boot | keeps the driver block present, so udev cannot win the race |
| `update.sh` | rebuilds the module for the new kernel and re-extracts firmware after an update |

**A SteamOS update cannot leave you without a GPU driver.** If the module no
longer matches the kernel, or the driver is no longer 610.43.03, the boot phase
detects it, drops the block, loads the stock driver, runs `nvidia-modprobe` so
CUDA device nodes exist, and re-arms for the next boot. Verified by hiding the
module and rebooting: stock driver, `torch.cuda.is_available() == True`, and the
block was restored automatically.

`detect.py` is the "is it real?" check, and it needs no ML framework: it JITs a
few lines of PTX through `libcuda` and runs tensor-core `mma.sync` flat out.
Calibrated so a stock 3090 reads its documented rate:

```
stock  70.1 TFLOPS -> STOCK
unlocked 136-138 TFLOPS -> UNLOCKED
```

## Install

From a checkout of this repo:

```sh
sudo bash install.sh              # arm, countdown, reboot
# the machine comes back on its own; the unlock runs once and asks you a question
sudo bash install.sh --revert     # undo everything
sudo bash install.sh --dry-run    # checks only, changes nothing
```

Or as a one-liner, once you have published your own copy:

```sh
curl -fsSL https://raw.githubusercontent.com/AmongJaded/rtx3090-gpu-unlock-steamos/main/run.sh \
  | sudo bash
```

`run.sh` prints the disclaimer, asks for `yes`, downloads the repo tarball and
runs `install.sh`.

## What happens at boot, and the reboot question

The unlock must run before any driver touches the card. On the machine this was
built on, a plain **reboot** is enough: the GPU comes back with its selectors
zeroed and WPR2 clear (`stage=gfw ss0=0x0 ss1=0x0 wpr2_hi=0x0`), which is the
state the module needs — verified by unlocking twice, once after a power-off and
once after a `systemctl reboot`. So the installer reboots and never powers the
machine off: it always comes back by itself, and the "Do you see this message?"
guard also reboots rather than shutting down.

If your board does not reset the card on reboot, the module refuses with a WPR2
error. In that case power the machine fully **off**, wait a few seconds, and
power it on again — that is the guaranteed reset.

On that power-on, `gpu-unlock-once.service` runs before SteamOS's own
`nvidia-compute-*` units (those `modprobe nvidia` directly, which a `modprobe.d`
blacklist cannot stop) and:

1. deletes the blacklist and disables itself — this happens **before** anything
   risky, so even a freeze leaves the next power-on stock;
2. overlays the firmware onto read-only `/usr/lib/firmware`;
3. loads `gpu_unlock.ko` for `0000:04:00.0`, then the stock driver on top;
4. schedules a desktop popup 60 s later, once the session is up:

   > **Do you see this message?**
   > The 3090 has been unlocked. If you do not answer, this device reboots in
   > 45 seconds and the GPU goes back to the stock driver.
   > Continue = keep it unlocked. Cancel = reboot to stock now.

The same prompt appears *before* the reboot too, at install time, so the reboot
is never a surprise you only discover afterwards. Both are real kdialog/zenity
dialogs on the desktop session (plus a critical toast); the console text is only
a fallback for a machine with no desktop.

If nobody answers the guard — the display being dead is exactly the case this
guards — the machine reboots itself, which restores the stock driver. That is
the point of the prompt: a blind machine heals without a human.

## How it works

Upstream `gpu-unlock` (v2.0.0) builds a pre-driver kernel module that:

- reads FWSEC-FRTS from the card's boot ROM,
- runs a Booter with the V67 signature,
- writes selector **SS0 = 0x88888888** (full BF16/FP16 rate) and
  **SS1 = 0x8** (IMLA4),
- issues an FLR, then hands the device to the untouched `nvidia` driver.

The module is inert unless it is loaded with `targets=`, which this repo does
for the 3090's PCI address only. The AMD card that drives the display is never
touched.

## Revert / recovery

```sh
sudo bash install.sh --revert
```

or just `rm /etc/modprobe.d/99-gpu-unlock.conf`. A power cycle clears the
hardware state — the speed selectors are not written to any flash.

## Layout

```
run.sh                        one-liner entry (disclaimer, download, exec)
install.sh                    arm / --revert / --dry-run
unlock-once.sh                boot phase + the "Do you see this message?" guard
build.sh                      module build for the running kernel (containerised)
firmware/extract.sh           firmware extraction from the NVIDIA installer
firmware/*.py                 upstream extraction scripts (GPL-2.0, see below)
bench/benches.py              the measurement suite used for the table
prebuilt/                     module built for 7.2.7-valve2-2-neptune-72
systemd/gpu-unlock-once.service
results/                      raw JSON from all three runs
```

Reproduce the numbers: `python3 bench/benches.py --label unlocked` in each state.

## Credits and licenses

- Mechanism: [Zagitta/gpu-unlock](https://github.com/Zagitta/gpu-unlock) v2.0.0
  (MIT). `firmware/*.py` are copied verbatim from it and carry
  `SPDX-License-Identifier: GPL-2.0-only`, so those three files are GPL-2.0.
- This repo's own scripts (`run.sh`, `install.sh`, `unlock-once.sh`, `build.sh`,
  `firmware/extract.sh`, `bench/benches.py`) are MIT — see `LICENSE`.
- NVIDIA firmware blobs are **not** redistributed here; `firmware/extract.sh`
  extracts them from the NVIDIA installer at install time.
