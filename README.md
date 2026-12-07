# UGREEN DXP480T Plus with an RTX 5090 Laptop eGPU

A field-tested workaround for a Thunderbolt eGPU that appears in `nvidia-smi` and drops out when CUDA starts. A second failure in the same setup caused the entire NAS to reboot when a second computer was connected to the enclosure.

The UGREEN DXP480T Plus is the host NAS. **FEVM FNGT5 PRO** is the external graphics unit's product family and its name in the NAS Thunderbolt device list. The tested unit contains an **NVIDIA GeForce RTX 5090 Laptop GPU (24 GB)**, as identified by the NVIDIA driver. [FEVM product listing](https://www.fevm.store/products/fngt5-pro/)

[Deployment and rollback](docs/DEPLOYMENT.md) · [Tested setup](docs/TESTED.md) · [Investigation](docs/INVESTIGATION.md) · [中文说明](README.zh-CN.md) · [日本語](README.ja.md)

The host-specific deployment passed host CUDA, Docker CUDA and reboot tests on one NAS. The portable scripts in this repository were exercised on that NAS in read-only diagnosis and dry-run modes. The portable install and uninstall paths remain experimental.

## Identify the failure

| Evidence | Action |
| --- | --- |
| The GPU is visible when idle. Starting CUDA makes it unavailable. The bridge reports PCIe replay or completion errors and the driver may report Xid 175 or 154. | Inspect the GPU-to-enclosure PCIe link and follow [the deployment guide](docs/DEPLOYMENT.md). |
| The entire NAS reboots with a second host on the enclosure's downstream Thunderbolt port. The persistent log points to `switch_find_xdomain`. | Disconnect the second host's cable. Keep a single Thunderbolt host attached to the enclosure. |
| The GPU is healthy but negotiates Gen1 x4 after the enclosure reappears. | Record the negotiated speed. A maintenance reboot with the enclosure attached restored Gen4 x4 on the tested NAS. |

### GPU loss when computation starts

All of these together point to the failure this tool targets:

- `nvidia-smi` sees the external GPU and the driver loads without errors.
- When the GPU first starts work, it can become unavailable. The host-side reproduction recorded `Xid 175` (GSP RPC timeout) and `Xid 154` (GPU needs reset). An earlier loss of the NAS during Docker CUDA test preparation left too little evidence to identify the reset cause.
- At that moment the enclosure's downstream PCIe port shows a link retrain (`LnkSta: ... LBMS` / "Link Bandwidth Management Status") and correctable errors (replay timer timeout, replay number rollover), sometimes a completion timeout on the GPU.

Raising the memory clock reproduced PCIe link events, completion timeouts and loss of the GPU System Processor (GSP). The host CUDA test failed even while the negotiated link stayed at 2.5 GT/s. Disabling autonomous speed changes at both ends allowed the GPU to reach its usual memory clock. The underlying electrical, power and driver contributions remain undetermined. [Investigation notes](docs/INVESTIGATION.md)

### NAS reboots with a second Thunderbolt host

The NAS treats a downstream computer as a Thunderbolt peer, called an XDomain. The external graphics unit stayed attached and the GPU remained visible after the second computer was disconnected. The single-host wiring used for validation was **NAS → Thunderbolt cable → FEVM FNGT5 PRO external graphics unit with built-in RTX 5090 Laptop GPU**. The PCIe link workaround addresses the GPU-loss case.

## Apply the workaround

For every NVIDIA GPU that the kernel marks `removable` (it sits below a Thunderbolt / USB4 port) and that is bound to the `nvidia` driver:

1. **Disables autonomous link speed changes.** Sets *Hardware Autonomous Speed Disable* and *Target Link Speed* in `Link Control 2` on the GPU and the bridge port directly above it. The masked write preserves the other fields.
2. **Disables runtime suspend** (`power/control = on`) for the GPU functions and bridges up to the root port.
3. **Enables persistence mode** (`nvidia-smi -pm 1`), so the driver does not tear the GPU down and bring it back up between jobs.

Clocks and power limits stay at their defaults. The tested GPU went from 405 MHz idle to 14001 MHz under load with its 150 W default limit. The 120-second run reached about 123 W.

How it is applied:

| File | Role |
|---|---|
| `egpu-link-lock.sh` → `/usr/local/sbin/` | does the three steps, logs to `/var/log/egpu-link-lock.log` and the kernel log |
| `systemd/egpu-link-lock.service` | runs once at boot, before Docker, containerd and libvirt can start CUDA work |
| `udev/99-egpu-link-lock.rules` | runs again whenever the `nvidia` driver re-binds the GPU (reset, re-enumeration) |
| `egpu-diagnose.sh` | read-only report of the GPU, its upstream bridge, Thunderbolt topology and kernel errors |

## Read-only diagnosis

```sh
sudo sh ./egpu-diagnose.sh
sudo sh ./egpu-link-lock.sh --dry-run
```

Run from the repository directory on Linux with `pciutils` (`setpci`, `lspci`) and the NVIDIA driver loaded. The [deployment guide](docs/DEPLOYMENT.md) gives the decision points, install and read-back commands, a CUDA calculation and rollback.

Options (environment variables):

| Variable | Default | Meaning |
|---|---|---|
| `EGPU_BDF` | auto | lock only this GPU, e.g. `0000:3d:00.0`. Needed for OCuLink and other links the kernel does not mark `removable` |
| `EGPU_TARGET_SPEED` | `1` (2.5 GT/s) | Target Link Speed written to LnkCtl2, 1–5. Only `1` is tested. See *Known limitations* |
| `EGPU_NO_PERSISTENCE` | `0` | set to `1` to skip persistence mode |
| `EGPU_LOG` | `/var/log/egpu-link-lock.log` | log file |

For boot-only overrides, use `systemctl edit egpu-link-lock.service` and set `Environment=...` under `[Service]`. A systemd service override does not change the environment of the udev rule.

## Verify

After a maintenance reboot with the enclosure attached, check the service and read back link settings:

```sh
systemctl is-active egpu-link-lock.service
sudo sh ./egpu-diagnose.sh
```

Once the link settings are confirmed, validate a small CUDA calculation on the host and, if applicable, in a container limited to the eGPU UUID. Check results, PCIe error status, and kernel Xid messages before and after load. See the [historical results](docs/TESTED.md).

## Known limitations

- **The target and negotiated speeds can differ.** A clean boot on the tested NAS negotiated 16 GT/s x4 (about 3.16 GB/s measured host↔GPU). After one enclosure re-enumeration the link settled at 2.5 GT/s x4 (about 0.67 GB/s) and model loads took longer. A normal reboot with the enclosure attached restored Gen4 x4. Forcing a retrain at runtime remains untested.
- **Detection relies on the kernel's `removable` flag.** OCuLink and some other external links are not marked removable; use `EGPU_BDF`.
- **Only the GPU and the port directly above it are locked.** Enclosures with an extra PCIe switch between the bridge and the GPU may need more.
- **Firmware or OS updates may remove the files.** Appliance-style systems (NAS operating systems in particular) can overwrite `/usr/local` and `/etc` on update. Check `systemctl is-enabled egpu-link-lock` after updates.
- **Newer UGOS firmware.** The vendor download page lists 1.22.1.0022 for DXP480T Plus. This case study has no CUDA or deployment test on that build. [UGREEN Download Center](https://www.ugnas.com/support/download-list/product_type%3Dnas%26id%3D8?id=8&product_type=nas&type=2)

## Rollback

The host-specific rollback disables the boot service, removes the added files, reloads the udev rules, and reboots during maintenance to restore the default runtime settings. Review the bundled uninstall script before considering it on other systems.

## Contributing

Report your exact firmware, kernel, driver, enclosure and GPU with the *Test report* issue template. Include the relevant lines from `sudo sh ./egpu-diagnose.sh` after removing any identifiers you do not want to publish. [Contributing](CONTRIBUTING.md)

Developers are welcome on the open questions: a safe way to get back to full link speed after a re-enumeration, detection for non-removable links, packaging for distributions. See [CONTRIBUTING.md](CONTRIBUTING.md).

## References

- NVIDIA open-gpu-kernel-modules issues [#979](https://github.com/NVIDIA/open-gpu-kernel-modules/issues/979) and [#1247](https://github.com/NVIDIA/open-gpu-kernel-modules/issues/1247): external Blackwell GPUs failing on the first CUDA operation under Linux.
- [Linux PCIe register definitions](https://codebrowser.dev/linux/linux/include/uapi/linux/pci_regs.h.html) for the Link Control 2 fields.

## Disclaimer

This tool writes PCIe configuration registers as root. It is provided as is, without warranty (see [LICENSE](LICENSE)). Try `--dry-run` first and keep a way to reach the machine if it hangs.

## License

[MIT](LICENSE)
