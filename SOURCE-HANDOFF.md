# run222 源码迁移包

本包取自 Yoga 工作区当前的 `Snapintosh/`、`q1n1/` 和 `tools/`，包括在这些目录里已有的本地改动和新增源码。另附 run221–222 离线联调所需的构建脚本、清单与现有日志。迁移后请打开解压出的 `Snapintosh-X1E` 目录，再读根目录的 `AGENTS.md` 和 `YOGA-STATE.md`。环境和验证命令见 `X86-HANDOFF.md`。

这是工作区源码快照。Git 历史、规则排除的源码和目录、厂商固件生成头文件、macOS 启动镜像及其他构建二进制留在原工作区。完整 monitor/EFI 构建仍需要原工作区的相应输入。USB 控制台回归可从本包独立执行。`HANDOFF-SHA256.txt` 可用于核对迁移后的文件。
