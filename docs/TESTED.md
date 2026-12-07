# Tested setups

Each row comes from a test report. Add yours with the *Test report* issue template, or open a pull request that adds a row and links the report.

Result values: ✅ fixed · 🟡 partly (fewer failures, or only with extra settings) · ❌ no change · ⚠️ made it worse · ➖ not needed (the setup never failed)

## Reports

| # | Host | Connection | Enclosure (bridge, firmware) | GPU | OS / kernel | Driver | Result | Link after boot | Reporter / date |
|---|---|---|---|---|---|---|---|---|---|
| 1 | UGREEN DXP480T Plus NAS, Intel Core i5-1235U (Alder Lake-P, integrated TB4), BIOS AMI 5.26 (2024-02-23), 64 GB | Thunderbolt 4, 2 × 20 Gb/s | FEVM FNGT5 PRO (Intel JHL9480 Barlow Ridge, TB5), NVM 68.81 | NVIDIA GeForce RTX 5090 Laptop GPU (GB203M, `10de:2c18`), 24 GB, VBIOS 98.03.5C.00.E3, 150 W default limit | UGOS Pro (Debian 12 base), kernel 6.18.15 | 595.91.07 open kernel module, GSP firmware on; CUDA 12.8; nvidia-container-toolkit 1.19.1; Docker 29.6.2 | ✅ | 16 GT/s x4 on a clean boot (re-confirmed 2026-12-05); 2.5 GT/s x4 after an enclosure re-enumeration | maintainers, 2026-12-03 |

### Report 1 details

- **Firmware evidence:** the NAS's firmware log recorded UGOS Pro `1.21.0.0190` on 2026-11-06. On 2026-12-08, a read-only SSH check confirmed Linux `6.18.15`, NVIDIA driver `595.91.07`, an active boot service and a negotiated Gen4 x4 link. The three installed workaround files matched the December 3 deployment by SHA-256. The newer `1.22.1.0022` build in the [vendor download center](https://www.ugnas.com/support/download-list/product_type%3Dnas%26id%3D8?id=8&product_type=nas&type=2) was outside the test scope.
- **Before:** a host CUDA smoke test recorded Xid 175 and 154 and the GPU needed a reset. A memory-clock increase at idle reproduced the link failure. The NAS also became unreachable during preparation for an earlier Docker test. The reset cause and container startup were unconfirmed.
- **After the NAS-specific deployment:** 120 s stress at about 115–123 W, core 2152–2362 MHz, memory 14001 MHz, sampled PCIe error bits and Xid count both zero. At idle, memory returned to 405 MHz / P8. CUDA inside Docker (`--runtime nvidia --gpus device=<uuid>`) computed correctly. The portable scripts in this repository were exercised on this host only in diagnostic and dry-run modes.
- **Other settings on this host:** `thunderbolt.clx=Y` (default), no extra kernel parameters, the GPU audio function `3d:00.1` held by `vfio-pci`.
- **Same GPU and enclosure on Windows 11** (an AMD USB4 host, root port `1022:14EF`): about 12,400 corrected PCIe errors (WHEA 17, Bad DLLP) on that root port in a roughly 19-hour window. No unexpected Windows reset was logged in that window.
- **Separate topology fault:** using the enclosure with a second PC on its downstream Thunderbolt port coincided with three NAS reboots. The persistent crash log recorded a Thunderbolt XDomain panic in `switch_find_xdomain`. Removing the second computer's cable left the NAS and GPU running.

## Wanted

Reports for any of these would help most:

- other enclosures with the same Barlow Ridge bridge, and enclosures with older Titan Ridge / Goshen Ridge / Maple Ridge bridges
- desktop RTX 50 series cards in an enclosure; RTX 40 series laptop or desktop cards
- OCuLink docks (use `EGPU_BDF`)
- hosts with USB4 on AMD, Thunderbolt 5 hosts
- the proprietary NVIDIA kernel module, other driver branches
- setups where the tool did **not** help
