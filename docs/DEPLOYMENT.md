# Deployment and acceptance checklist

This procedure is for the CUDA-triggered PCIe link failure described in the [case study](../README.md). It uses a maintenance window because PCIe configuration is written as root and an unstable enclosure can hang the NAS. Have local recovery access before making changes. Apply the published scripts as an experimental deployment. See [TESTED.md](TESTED.md) for exactly what ran on hardware.

## 1. Verify the topology and identify the device

1. Connect the NAS to the FEVM external graphics unit with a Thunderbolt cable. This unit already contains the 5090 Laptop GPU. Keep a single host connected. If the report shows an XDomain peer, remove the second computer's cable and diagnose again.
2. For UGOS, use the NAS's own GPU management to make the display function available to the NAS. If `lspci -k` shows `vfio-pci` on the display function, switch that function to NAS use and confirm that `nvidia` binds after the maintenance reboot. Leave the separate GPU audio function alone.
3. From the repository directory on the NAS, collect a baseline and preview the device selection. Record the UGOS firmware build, kernel, NVIDIA driver, enclosure and link state.

```sh
uname -r
lspci -Dnnk -d 10de:
sudo sh ./egpu-diagnose.sh
sudo sh ./egpu-link-lock.sh --wait 5 --dry-run
```

Proceed when the preview identifies exactly one intended external NVIDIA GPU and its immediate upstream PCI bridge. The PCI addresses in the investigation are examples from one boot. Resolve them on each host. Stop if the GPU is absent, the bridge is wrong, an XDomain remains on the chain, or the output would affect another GPU. This default installation uses the same automatic selection at boot and on driver bind.

## 2. Install the workaround for the next boot

The proven host configuration disabled hardware-autonomous speed changes on the eGPU and its upstream PCI bridge. It wrote `0x0021` with mask `0x002f` to PCIe Link Control 2 on both devices, set `power/control` to `on` along the PCIe chain, and enabled NVIDIA persistence mode. The mask preserves unrelated bits. These settings leave GPU clocks and power limits at their defaults. The script does not trigger a forced retrain.

Check for existing deployments before using the installer. If any destination below exists, inspect and back it up separately before replacing it. An existing working deployment can be verified in place using step 3.

```sh
for path in \
  /usr/local/sbin/egpu-link-lock.sh \
  /usr/local/sbin/egpu-diagnose.sh \
  /etc/systemd/system/egpu-link-lock.service \
  /etc/udev/rules.d/99-egpu-link-lock.rules
do
  if [ -e "$path" ] || [ -L "$path" ]; then
    printf 'Review existing file: %s\n' "$path"
  fi
done
```

For a clean install, with GPU workloads drained, run the installer and check that systemd enabled the boot service.

```sh
sudo sh ./install.sh
systemctl is-enabled egpu-link-lock.service
```

Reboot with the enclosure attached during the maintenance window. The boot service is ordered before Docker and libvirt. The udev rule reapplies the settings when the NVIDIA driver binds again.

## 3. Read back the settings and validate actual compute

```sh
systemctl show egpu-link-lock.service -p UnitFileState -p ActiveState -p Result
sudo sh ./egpu-diagnose.sh
nvidia-smi --query-gpu=pci.bus_id,name,pcie.link.gen.current,pcie.link.width.current,persistence_mode --format=csv
```

Expect `UnitFileState=enabled`, `ActiveState=active`, and `Result=success`. Confirm the GPU and bridge both have `(LnkCtl2 & 0x002f) == 0x0021` and that persistence is enabled on the intended GPU. The tested NAS read back `0021` on the GPU and `0061` on the bridge. An active service alone can also mean that no matching GPU was found, so use the register read-back to confirm.

Record the actual width and speed from `LnkSta`. It can show 16 GT/s x4 while the target field says 2.5 GT/s. If the GPU is stable at Gen1 x4 after re-enumeration, schedule a normal reboot with the enclosure attached to try to restore Gen4. The case study did not validate a forced retrain while running.

For a minimal compute check, select the intended GPU by PCI address first. Enter only the address confirmed above. Then resolve the matching GPU UUID, NVIDIA's stable per-card identifier.

```sh
printf 'Confirmed eGPU PCI address: '
read -r GPU_BDF
GPU_UUID=$(nvidia-smi -i "$GPU_BDF" --query-gpu=uuid --format=csv,noheader)
printf 'Selected GPU: %s\n' "$GPU_UUID"
```

Verify that the query returned exactly one GPU UUID before continuing. With CUDA 12.8 or later and an existing host Python environment with CUDA-enabled PyTorch, check that a calculation returns the expected result.

```sh
CUDA_VISIBLE_DEVICES="$GPU_UUID" python3 -c 'import torch; value = (torch.tensor([19], device="cuda") + 23).item(); assert value == 42, value; print("CUDA result:", value)'
```

If deployed with Docker, repeat the calculation inside a known CUDA-enabled PyTorch image with support for the RTX 5090 Laptop's `sm_120` architecture. Set `CUDA_SMOKE_IMAGE` to the name or digest of that image. Pass only this eGPU to the container.

```sh
: "${CUDA_SMOKE_IMAGE:?Set CUDA_SMOKE_IMAGE to a CUDA-enabled PyTorch image with sm_120 support}"
docker run --rm --network none --runtime nvidia --gpus "device=$GPU_UUID" \
  --entrypoint python3 "$CUDA_SMOKE_IMAGE" \
  -c 'import torch; value = (torch.tensor([19], device="cuda") + 23).item(); assert value == 42, value; print("CUDA result:", value)'
```

Expect `CUDA result: 42` for each path you use. If the calculation fails, the GPU vanishes, or new Xid or PCIe errors appear, stop at that stage and capture the diagnostics. If the smoke tests pass, run the intended workload, then rerun the diagnosis. Compare PCIe error status and Xid messages with the same-boot baseline. On firmware that retains PCIe Advanced Error Reporting (AER) control, read the device error bits as well as the kernel log. The original NAS passed a 120-second CUDA load and returned to idle afterward.

## 4. Roll back or qualify another firmware version

For a clean installation that added all four files, stop GPU workloads and run the following from the repository directory. If you replaced a prior deployment, restore its saved files instead. Reboot in maintenance to reset runtime PCIe settings and reread the service and link state.

```sh
sudo sh ./uninstall.sh
systemctl is-enabled egpu-link-lock.service
```

After any UGOS update, confirm that the script, boot service and udev rules still exist. Repeat the register read-back, the host and container compute checks and the load-to-idle test. Report the exact UGOS build, kernel and NVIDIA driver. A new build has passed only after the expected calculation completes and the link and error checks pass.
