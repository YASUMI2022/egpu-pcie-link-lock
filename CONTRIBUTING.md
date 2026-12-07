# Contributing

Thanks for helping. This project only becomes useful with results from many setups.

## 1. Test reports (most wanted)

1. Run `sudo sh ./egpu-diagnose.sh` **before** installing and save the output.
2. Install, reboot, and try your normal GPU workload, plus `nvidia-smi -lmc <max memory clock>`.
3. Run `sudo sh ./egpu-diagnose.sh` again.
4. Open an issue with the **Test report** template and paste both outputs.

Negative results ("did not help", "made it worse") are just as valuable as positive ones. Please check the outputs before posting: the script avoids serial numbers, UUIDs, MAC and IP addresses and hostnames, but your kernel log lines may contain other details.

Accepted reports are added as a row in [docs/TESTED.md](docs/TESTED.md). You can also open a pull request that adds the row yourself and links the issue.

## 2. Code

Open questions where help is welcome:

- returning to full link speed after a re-enumeration without triggering the failure
- detecting OCuLink and other non-removable external links safely
- enclosures with an extra PCIe switch between the Thunderbolt bridge and the GPU
- packaging (deb, rpm, AUR, NixOS module)

Rules for changes to the scripts:

- POSIX `sh`, no bashisms; must pass `shellcheck -s sh`.
- Every register write must be masked to the bits it needs and logged with its old and new value.
- `--dry-run` must stay write-free, and `egpu-diagnose.sh` must stay read-only.
- New behavior that has not been tested on real hardware stays off by default.
- Describe in the pull request which hardware you tested it on.

## 3. Upstream

If your report adds something to the NVIDIA driver issues (see README references), post it there too, with a link back here.
