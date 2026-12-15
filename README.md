# nabu — 小米平板 5（SM8150）托管 XNU / iPadOS 桌面

在小米平板 5（nabu，Snapdragon SM8150-AC）上，以 CachyOS（ARM，Linux）为宿主，通过自研 `fki.ko` / `xnu.ko` 把真实 XNU 内核加载进运行中的 arm64 Linux，运行 iOS(iPadOS) rootfs，并进入可触摸的桌面。路线为「Linux 直驱硬件、iOS 只做使用者」：宿主原生驱动（背光、电量、网络、输入）优先服务 guest，guest 内核冻结为 CI 基线，新能力一律落 ko / 宿主服务 / rootfs 用户态件。

> 本仓库是 fork `Lux12138/BonitoKernelXNU` 上的 **nabu(SM8150) 真机线**；内核血统见文末。上游 README（Pixel 3a XL / bonito 的原始介绍）已被本页取代。

## 架构

```
CachyOS (Linux, ARM)  ──原生驱动──►  面板背光 / 电池 / 网络 / 输入
        │ fki.ko / xnu.ko（桥）
        ▼
guest XNU（iPadOS rootfs，冻结基线 kernel 2a5cc456…）
        │ 需要内核改动时 → fork 云端最小补丁 CI（hosted=true, macos 13.5, SWEET）
```

- 宿主内核模块：`w3b3/fki.ko`（含 nablight 背光）、`w3b3/xnu.ko`。
- guest 侧内核打印经 fki 进宿主 ring；宿主服务据此驱动面板与状态栏。

## 当前状态（2026-12-09）

已闭环（实测）：进入桌面并可触摸；rootfs 扩到 128 GiB（hfsgrow）；电量计真实值 + 内核 3 s 轮询（guest 显示真实 SOC/mV）；息屏断电（display off → bl_power=4）；背光 ko 化 nablight（默认 80%，sysfs 运行时设）；输入注入器带 1600×2560→1080×2160 缩放、单实例幂等。

待验证：亮度滑块（iOS 实际入口＝IOMobileFramebuffer userclient selector 79，补丁已上机，差一次拖滑块取证）；自动锁屏（iOS idle timer 未启动，排查中）；电量插拔跟随延迟；42 张壁纸 PNG 显示。

挂起：重力感应（宿主无 IMU 枚举，另立项）；音频（方案 v2 已定稿：AudioServerPlugIn + hostcall PCM，见 `docs/音频接入方案.md`）。

## 目录与文档索引

- `docs/设备现状-20261209.md` — 当前部署标准态与待验清单（交接用）
- `docs/IOS16-ROOTFS-128G-hfsgrow-实录.md` — 128 GiB 扩容完整实录（坑/Runbook/回滚）
- `docs/上板测试纪律.md` — D1–D16 上板测试纪律
- `docs/操作事故与纪律-20261209.md` — 犯过的蠢事与红线
- `docs/驱动接入走ko-内核冻结方案.md` — 内核冻结、驱动走 ko 的立项方案
- `docs/上游驱动批量移植方案.md` — 参考 xnulinux/Bonito 上游驱动批量移植
- `docs/音频接入方案.md` — 音频接入方案 v2（HAL 插件 + hostcall PCM）
- `docs/iDroid-研究-20261209.md` — tiann/iDroid 完整评估（外部参考）
- `docs/工作日志-20261209.md` / `docs/本机8796构建-阶段结论-20261209.md` — 过程记录
- `scripts/ios-live.sh` / `scripts/evdev-inject.py` — 设备侧标准启动与输入注入
- `screenshots/` — 设备实拍证据

## 上板与运行

```bash
# 健康检查（宿主侧）
ssh nabu@192.168.2.37 'bash /tmp/dev-health-final.sh'
```

部署位置：guest 内核 `/lib/firmware/xnu/kernel.macho`（备份 `.bak-*` 齐）；宿主模块与服务在 `/home/nabu/xh-deploy/`（dispowerd / battd / xnu-brightd / evdev-inject.py）。

## 内核补丁（fork 分支，云端 CI 构建）

`xnu/patches/`：`9998-nabu-nbl-stage.sh`、`9999-nabu-nablight.patch`（背光）、`9999-sweetbattery-poll.patch`（电量 3 s）、`9999-sweetfb-brightness.patch`（亮度 sel79）。分支：`nablight` / `batt-ms` / `bright-sel79` / `nbl-cloud`，由 workflow（hosted=true / DEVELOPMENT / SWEET / macos 13.5）构建。

## 纪律（摘要）

单变量实验；禁 flash/erase/写分区，上板只用 `fastboot boot`；运行期禁删/重建 `input.bin`（guest 按 inode 读增量）；判读必须贴当轮日志证据；失败即回点名备份。详见 `docs/上板测试纪律.md` 与 `docs/操作事故与纪律-20261209.md`。

## 血统与许可

本 fork 源自 `Lux12138/BonitoKernelXNU`（xnu-8796.141.3，hosted on Pixel 3a XL "bonito" 的实验），并在其上扩展 nabu(SM8150) 真机线。上游代码与文档的版权归各自作者；本轮文档、脚本与补丁为项目工作记录。
