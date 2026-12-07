# 绿联 DXP480T Plus 外接 RTX 5090 Laptop：雷电掉卡与重启排查

[English](README.md) · [日本語](README.ja.md) · [测试环境](docs/TESTED.md) · [排查记录（英文）](docs/INVESTIGATION.md)

绿联 NAS 通过雷电线连接 FEVM FNGT5 PRO 外置显卡整机，里面搭载 NVIDIA RTX 5090 Laptop GPU（下文简称 5090M）。FEVM FNGT5 PRO 是整机系列及系统枚举的雷电设备名，5090M 是 NVIDIA 芯片型号。[FEVM 产品资料](https://www.fevm.store/products/fngt5-pro/)

| 现象 | 对应处理 |
| --- | --- |
| `nvidia-smi` 能列出显卡，首次 CUDA 调用或显存升频时掉卡。日志出现 `Xid 175` 和 `Xid 154` | 在显卡和紧邻它的坞内 PCIe 端口两端禁用硬件自主变速，开机和驱动重新绑定时应用 |
| 显卡坞下行雷电口接了第二台电脑，NAS 连续重启。崩溃记录含 `switch_find_xdomain` | 拔掉第二台电脑至显卡坞的雷电线，保留 NAS 到显卡坞的单主机接法 |

**实测范围**：DXP480T Plus（Thunderbolt 4）→ FEVM FNGT5 PRO 外置显卡整机（内置 RTX 5090 Laptop GPU 24 GB，Intel Barlow Ridge 雷电桥固件 NVM 68.81）。系统为 UGOS Pro，Linux 6.18.15，NVIDIA 开源内核模块 595.91.07，CUDA 12.8。[完整硬件和软件版本](docs/TESTED.md)

## 故障一：识别正常，开始计算就掉卡

在 UGOS 将显示功能切到「NAS 系统使用」并重启后，显卡由 `nvidia` 接管。第一次准备试跑 Docker CUDA 时，NAS 失联，之后发生非正常重启。持久日志未确认容器是否已启动，复位原因仍未知。

随后改用宿主机上的最小 CUDA 计算，不经过 Docker。约 0.18 秒时，坞内 PCIe 端口记录重放超时和重放次数翻转。约 0.47 秒时出现链路带宽管理事件，随后 GPU 的管理处理器 GSP 失联，驱动报 `Xid 175`（GSP 通信超时）和 `Xid 154`（需要复位）。这次宿主仍有响应，显卡需要复位。整个过程中链路维持 **Gen1 x4（2.5 GT/s）**。

只提高显存频率、不运行 CUDA，也触发了相同的链路事件和完成超时。禁用两端的硬件自主变速后，显存可以正常跨越 405 → 14001 MHz。这个对照把触发条件收窄到显存升频伴随的 PCIe 链路重训练。板内信号、供电和驱动各自的作用尚未分离。[逐轮实验和时间线](docs/INVESTIGATION.md)

### 已验证的处理

1. 等 `nvidia` 绑定后，在显卡和紧邻它的坞内 PCIe 端口上，对 `Link Control 2` 做掩码写入。设置 **Hardware Autonomous Speed Disable**，并把 **Target Link Speed** 设为 2.5 GT/s。两端只写掩码 `0x002f` 覆盖的字段。
2. 同一套配置把沿途设备的运行时电源管理设为 `power/control=on`，保持设备处于运行状态，并开启 NVIDIA persistence mode。核心频率、显存频率和功耗限制维持默认。运行时电源管理和持久模式的独立贡献未单独测试。
3. 开机由 systemd 的一次性服务在使用 GPU 的容器和虚拟机前应用。驱动重新绑定显卡后，由 udev 规则再次应用。

寄存器中的 **目标速度**和 **当前速度**是两个字段。生产脚本没有主动触发重训练。正常开机先协商到 Gen4 x4，应用设置后仍保持 16 GT/s x4。一次重新枚举后，规则生效时链路已在 Gen1 x4，实测约 0.67 GB/s。带着显卡坞正常重启后恢复 Gen4 x4。运行中强制恢复 Gen4 尚未验证。[Linux PCIe 寄存器定义](https://codebrowser.dev/linux/linux/include/uapi/linux/pci_regs.h.html)

## 故障二：第二台电脑接在显卡坞下行口，NAS 连续重启

NAS 将下行雷电口的另一台电脑识别为 **XDomain**（雷电对端主机）。三次重启后，`pstore`（跨重启保留的内核日志）记录了雷电驱动在 `switch_find_xdomain` 处报错并触发 kernel panic。

拔掉第二台电脑到显卡坞的雷电线后，NAS 保持运行，外置显卡整机和内部的 5090M 都仍可见。验证通过的接法是 **NAS → 雷电线 → 内置 5090M 的 FEVM 外置显卡整机**。PCIe 变速设置只处理前一类掉卡故障。

## 排查与验收

先从仓库目录运行两条只读命令。需要 Linux、`pciutils` 和已加载的 NVIDIA 驱动。确认显卡和紧邻端口是预期设备，查看 `LnkSta`（当前速度和宽度）、`LnkCtl2`（链路控制设定）、PCIe 错误位、Xid 和 XDomain 提示。首次故障可能留不下日志，查看 `pstore` 和 PCIe 状态也很重要。

```sh
sudo sh ./egpu-diagnose.sh
sudo sh ./egpu-link-lock.sh --dry-run
```

仓库里的通用脚本是实验版，在这台 NAS 上实测过只读预演和诊断。以下结果来自同一台 NAS 上单独部署的设备版脚本。通用安装、卸载和自动应用流程尚未做实机验收。

| 历史验收 | 实测结果 |
| --- | --- |
| 正常重启，自动应用 | Gen4 x4；主机与显卡间实测约 **3.16 GB/s** |
| 宿主最小 CUDA 计算、120 秒负载 | 计算正确，负载约 **115–123 W**，显存达到 14001 MHz，回到空闲后降至 405 MHz |
| Docker CUDA | 限定 5090M 的 UUID 后，容器内计算正确 |
| 错误检查 | 当轮 PCIe 错误位为 0，Xid 为 0 |

设备版回退时，停用开机服务，移除该方案新增的脚本、unit 和 udev 规则，重载 udev 后在维护窗口重启。固件升级后复查服务、规则和实际链路状态。

NVIDIA 上游有其他配置的相似报告，可用于对照首个 CUDA 操作触发的症状。[Thunderbolt 5 / RTX 5080](https://github.com/NVIDIA/open-gpu-kernel-modules/issues/979) · [OCuLink / RTX 5060 Ti](https://github.com/NVIDIA/open-gpu-kernel-modules/issues/1247)

[MIT 许可证](LICENSE)
