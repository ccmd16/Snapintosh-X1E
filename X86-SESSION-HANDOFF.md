# Snapintosh-X1E 调试交接

## 发给 x86 端 Codex 的第一条消息

> 请先读当前目录的 `AGENTS.md`、`YOGA-STATE.md`、`X86-HANDOFF.md` 和本文件，从 `snapintosh-x1e` 的 run222 继续。先检查本机工具并跑离线回归。目标是在一次受控的 Yoga 真机启动里验证 USB-C 双向控制台、macOS 命令行编译、GUI 首帧和启动时间。等我明确安排上机后再部署。每轮报告上一轮卡点、本轮改动、预期看到的现象，以及实际验证到哪一步。

## 工程和权限

- 源码在私有仓库 `ccmd16/macos-driver-for-xelite` 的 `snapintosh-x1e` 分支，导入提交 `1af1876ad3544f5dc328bb903e7b999da5cfdd9b`。克隆目录用 `Snapintosh-X1E`，Codex 打开项目根目录。
- x86-64 电脑有 WSL 和约 20 GB 可用空间，可用于开发、离线回归和 Windows 原生串口客户端。Yoga Slim 7x（Snapdragon X1E-78-100）用于真机验证。开发机 WSL 的安装状态以机器实测为准。
- 项目约束见 `AGENTS.md`。禁止读取、解析或反汇编 Apple 二进制与镜像；规则中明确排除的源码先向用户申请。部署只能在用户明确授权后对确认过的 Yoga 外置启动盘进行。严禁写内部 NVMe Disk 0 或修改 `guest_image.bin`。Windows 盘符须在部署机重新核对。完整 EFI 和 monitor 重建需要部分 Yoga 原工作区输入。

## 当前状态

- run221 真机已运行，slot 147 / sequence 148。早期启动完成后到首条 WindowServer 输出为 265.155 s，Metal 初始化为 389.926 s。run220 对应 271.470 s 和 357.311 s。前一段加快，Metal 仍有波动。约 721 s 是整轮诊断窗口。
- run221 已看到首笔 GPU 渲染完成，GPU fault 和 IB error 为零。WindowServer 有数字模式查询错误，面板发布统计为空。显示探针在 +524 s 开始、+583 s 返回 `rc=124`，卡住的具体调用未知，OLED 首帧尚未确认。
- run222 是最新的 **本地 EFI 候选，Hardware NOT RUN，未替换启动盘**。EFI 为 384,000 字节，SHA-256 `e9dc9c61865ea48c345bc69789447a44ceed8f14930603d6a7a5b08d14f1a8e1`。沿用已部署的 monitor、签名显示探针及 27 GiB guest 布局。源代码、manifest 和回归记录在 Git；EFI 成品在 Yoga 原工作区 `build/yoga-vhe-run222/`。
- run222 使用 Yoga **左侧靠前**的 USB-C 接 x86，**右侧**接启动盘。固件已选择设备角色且时钟可用时才接管。第二台看到 `YOGA_USB_SHELL_READY` 后可发命令。枚举失败时从 SNAPLOG 的 `YOGACDC1` 读取控制器状态。显示探针超时时保留最后的阶段标记。
- 来宾观察器约 +430 s 检查 Clang/SDK 并编译、运行小 C 程序，`YOGA_CC status=PASS` 才证明来宾编译成功。Linux 测试夹具已跑通，macOS 工具链仍待确认。约 +520 s 运行显示探针。

## 接手顺序

1. 在 x86 WSL 跑 `bash tools/check-usb-console.sh`。如缺依赖，按 `X86-HANDOFF.md` 处理。核对 run222 manifest 和现有日志。当前只做离线准备。
2. 实机获准后，Windows 原生 Python 装 pySerial，使用 `py -m serial.tools.list_ports -v` 查串口。用 `py tools/yoga-usb-console.py --device COM5 --log yoga-run222-console.log --interactive` 连接，把 `COM5` 改成实际值。看到 shell 就绪标记后可执行 `printf 'YOGA_USB_ECHO %s\n' OK` 核实回显。
3. 同一轮采集宿主串口输出、编译状态、显示探针最后一步、GPU 与启动分段时间。若没有串口，回到 Windows 后收 sequence >148 的 SNAPLOG 和 `-GuiRun222` 观察器日志。继续 GUI 与启动性能两条线，使用可比的计时区间，记录全局锁、页表和存储成本，有证据再做下一轮硬件变更。
