# Snapintosh-X1E 在第二台电脑上的工作目录

解压后直接用 Codex 打开 `Snapintosh-X1E` 目录。该目录的 `AGENTS.md` 是原工作区 `CODEX.instructions.md` 的可迁移版本。它沿用原规则，只把作用域改成当前项目目录。原文件、`GEMINI.md` 和两个子项目的 `AGENTS.md` 也随包保留。开始工作前先读 `YOGA-STATE.md`。

## Windows 上收发控制台

待 Yoga 真机验证获准后，右侧接启动盘，左侧靠前的 USB-C 用数据线接这台电脑。在 Windows 原生 Python 环境中安装 pySerial，先查看串口列表，再用实际的 `COM` 号替换示例。

```powershell
py -m pip install pyserial
py -m serial.tools.list_ports -v
py tools/yoga-usb-console.py --device COM5 --log yoga-run222-console.log --interactive
```

等收到 `YOGA_USB_SHELL_READY` 后可以输入命令。只收日志时省略 `--interactive`。`run222` 仍是未部署的离线候选版，接口枚举和来宾 C 程序执行都待真机验证。

## WSL2 中做离线修改和回归

在第二台电脑已有的 x86‑64 Ubuntu 24.04 WSL 中安装缺失工具。`qemu-aarch64` 运行 ARM64 的控制器模型，Windows 控制台客户端可以独立运行。

```bash
sudo apt install build-essential gcc-aarch64-linux-gnu libc6-dev-arm64-cross qemu-user python3
bash tools/check-usb-console.sh
```

回归覆盖 Yoga CDC 双向传输、重连、环形缓冲区、默认 A16 路径、来宾编译脚本分支及主机客户端。它在 Linux 上实际编译和执行小 C 程序。历史验证的 Bash 3.2 日志在 `build/yoga-vhe-run222/guest-shell.txt`，迁移包的语法回归使用目标机现有 Bash。

## 构建和运行所需输入

本包保留 USB 控制台、UEFI loader 相关源码、显示探针源码和 CI 配置、run221–222 的必要构建清单与已导出的日志。`build/yoga-vhe-run199/build-run199.py` 是构建参考。这份工作副本可以独立运行 USB 控制台回归。

完整 EFI 重建还需要 Yoga 原工作区的 GPU 固件生成头文件和固定版本的已签名显示探针。源码包省去了这些生成输入，也省去了启动 EFI、monitor、macOS 镜像、APFS 分区、旧构建缓存和 WSL 虚拟磁盘。完整系统继续在 Yoga 的外置启动盘上验证。`HANDOFF-SHA256.txt` 记录包内每个其他文件的 SHA-256。
