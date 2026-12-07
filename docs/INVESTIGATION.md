# Investigation notes (tested machine, 2026-12-03)

Setup: see report 1 in [TESTED.md](TESTED.md). PCIe chain:

```
00:07.1  Intel Alder Lake-P Thunderbolt 4 root port      [8086:463f]
 └ 3b:00.0  Intel JHL9480 Barlow Ridge (upstream)        [8086:5786]
    └ 3c:00.0  Intel JHL9480 Barlow Ridge (downstream)   [8086:5786]   ← "upstream port" of the GPU
       ├ 3d:00.0  NVIDIA GB203M, RTX 5090 Laptop GPU     [10de:2c18]
       └ 3d:00.1  NVIDIA GB203 HD Audio                  [10de:22e9]
```

## 1. Why there were no logs

- The BIOS keeps AER (`_OSC: platform does not support [AER]`), so the kernel never logged PCIe errors.
- During preparation for an initial Docker CUDA test the NAS lost connectivity and returned after roughly three minutes. No persistent event confirms that the container started. There was no matching Xid or panic record, and the reset reason was unknown. The timing was compatible with the hardware watchdog.
- Sticky error bits showed replay timer timeout and replay number rollover on the GPU and receiver errors on `3c:00.0`, pointing to the bridge-to-GPU segment. The root port also recorded a separate ACS violation.

## 2. Idle is fine

Error bits cleared, then sampled every 20 s for 10 minutes at idle: all zero, link steady at 2.5 GT/s x4 (the driver had already lowered it). The errors happen at transitions, not during steady state.

## 3. Minimal CUDA reproduction on the host (no Docker)

Kernel log streamed over netconsole, link registers sampled every ~0.3 s:

| t (s) | event |
|---|---|
| 0.00 | `cudaGetDeviceCount` starts (returns in 0.25 s) |
| 0.18 | `3c:00.0`: replay timer timeout + replay number rollover (CE `0x1100`) |
| 0.47 | `3c:00.0`: LBMS set (link retrained); GPU CE `0x2000`; root port CorrErr |
| ~6 | GSP heartbeat timeout |
| later | sysmembar timeout, Xid 175 (GSP RPC timeout 10 s), Xid 154 (reset required) |
| 11.7 | `cudaSetDevice` returns "busy or unavailable" |

The link stayed at 2.5 GT/s the whole time, so "the link fails when it speeds up" was ruled out. The host survived this time; the GPU needed a reset (reboot).

## 4. Finding the trigger

| Round | Settings before the test | Result |
|---|---|---|
| 2 | runtime PM on for the whole chain, persistence on, power 60 W, core 180–900 MHz, memory locked at 405 MHz | CUDA works; 60 s stress stable (~12 W) |
| 2b | power 100 W, core ≤ 1800 MHz, **memory unlocked** | first CUDA call fails (Xid 175/154); GPU completion timeout (UE `0x4000`), LBMS on `3c:00.0` |
| 3 | no CUDA at all; idle GPU; `nvidia-smi -lmc 14001,14001` | GPU fails immediately, same retrain + completion timeout |
| 4 | LnkCtl2: GPU `0x0005 → 0x0021`, port `0x0041 → 0x0061` (target 2.5 GT/s, autonomous speed change disabled), then memory 14001 MHz | no errors, P0; then core and power back to default (150 W): 60 s stress stable, core up to 2482 MHz, ~115 W peak, Xid 0 |
| 5 | memory lock removed; idle ↔ full load three times | no errors with both link-control settings, runtime suspend disabled, and persistence enabled |

The tests isolated a memory-clock transition accompanied by PCIe retraining and lost GPU communication. The successful masked write changed both the target speed and autonomous-speed setting. Runtime suspend and persistence changes remained in place, so the experiments did not isolate the effect of each setting.

## 5. Made persistent and verified after reboot

The NAS-specific deployment used a boot service and a udev rule. After a normal reboot with no manual step:

- LnkCtl2 GPU `0x0021`, port `0x0061`; persistence on; the link had trained to 16 GT/s x4 and stayed there.
- minimal CUDA test passes; 120 s stress at 115–123 W, core 2152–2362 MHz, memory 14001 MHz, ~3.16 GB/s PCIe; back to 405 MHz / P8 after 30 s idle; CUDA in Docker correct; PCIe error bits 0, Xid 0.
- The portable repository scripts were checked separately in diagnosis and dry-run modes, with both Link Control 2 values unchanged.

## 6. Later observation: stuck at 2.5 GT/s after re-enumeration

On a later boot after the Thunderbolt panic, the enclosure re-enumerated. The link was already at 2.5 GT/s when the udev rule reapplied the settings and stayed at 2.5 GT/s x4 (~0.67 GB/s). It ran without Xid during that observation window, with slower model loads. After removing the second host from the enclosure chain, a normal reboot with the enclosure attached restored 16 GT/s x4. Recovery without a reboot remains untested.

## Background

- NVIDIA's open driver (`RmCheckForExternalGpu` in `osinit.c`) treats only bridges on a list in the GSP firmware as external-GPU bridges. If Barlow Ridge is not on it, the driver handles the GPU as an internal one and does not take the external-GPU surprise-removal path. This is a reading of the source, not verified on the machine.
