# 驱动接入一律走 ko/宿主服务，guest 内核冻结基线（方案）

> 2026-12-09 用户拍板方向：上游驱动**不要往 guest XNU 内核里塞**；改造集中在 `.ko` 与宿主服务，guest `kernel.macho` 冻结为可复现基线件。
> 状态：待细化/开工。本文件是方案 + 落地清单，按单变量推进。

## 1. 架构原则

三层既成事实：宿主 CachyOS（原生 Linux 驱动接管全部硬件，不可改）→ `fki.ko`/`xnu.ko` 插件桥 → guest XNU（跑 iOS）。因此：

- **硬件能力全部来自宿主 Linux 原生驱动**；guest 侧只做「协议桥 + 触发」。
- 任何新增驱动通路优先落在：① `fki-ko`（宿主侧桥/代理）；② `xnu-ko`（guest 侧 IOKit 对接）；③ 宿主用户态服务（如 backlightd/fbkms/evdev 注入）。
- guest `kernel.macho` 冻结为 **CI 基线 `2a5cc456…`**（可复现件）；不再为本机需求重编 guest 内核（nbl stage 的云端 run 只作证据保留）。
- 例外才动内核：仅当必须改变 XNU 自身行为（启动顺序/内存布局/异常语义）且无法用 boot-arg、sysctl、hostcall 参数化时，进最小 patch 集，并单独报批。

## 2. 驱动落点映射表（批量推进用）

| 驱动/能力 | 上游来源 | 落点（不动 guest 内核） | 现状 |
|---|---|---|---|
| GPU | xnulinux / Bonito sweet-gpu | `xnu-ko` XnuDrm 桥直驱宿主 msm DRM | 已在跑 |
| 显示帧导出/面板镜像 | Bonito SWEET FB | `xnu-ko` fb_dump 桥 + 宿主 `fbkms` | 部分在跑（内容为黑/白屏待查） |
| 背光 | nablight hostcall → 宿主服务 | **已完成**：默认值由 `fki.ko`（nbl 参数）设置；iOS 滑块链路（`_BKSDisplayBrightnessSet` 补丁 + dsc.05 页哈希 + `xnu-brightd`）已写入，待一次调光触发验证 |
| 息屏/锁屏 | dispowerd 跟随 display off/on 写 bl_power | **已完成**（实测严格同步） |
| 电池 | 宿主 state_in 文件注入真实 power_supply 数据 | **已完成**（真实值）；延迟已由 30s 轮询改 3s 的内核补丁再降（`3c6b3deb…` 已上机） |
| 网络 | Bonito linux64wifi/net | `xnu-ko` linux64net/linux64wifi 桥 | 部分在跑 |
| HID/输入 | evdev-to-input | 宿主注入进程/input_in 通道 | 部分在跑 |
| 音频 | — | 待定（走宿主 ALSA/Pulse 桥） | 未接 |
| 蓝牙 | — | 待定（走宿主 BlueZ 桥） | 未接 |

## 3. nablight 下沉到 ko（首个样板）——✅ 已落地（2026-12-09）

实现（源码 `E:\linux-ios17\xnu-host\bonito-shim\fki-ko\fki_backlight.c`，Makefile 加入该 .o，`fki_mod.c` 挂 `fki_nbl_init/exit`）：
- `module_param_cb(nbl)`（默认 80，%），insmod 即写 sysfs；运行中可 `echo N > /sys/module/fki/parameters/nbl` 立即生效；`nbl=-1` 关闭。
- 写 `/sys/class/backlight/ktz8866-backlight/{max_brightness,brightness}`（`filp_open`+`kernel_read/write`）。

**真机实测（冻结态）**：guest 内核 = CI 基线 `2a5cc456…`（未改一行）；仅换 `fki.ko` 后 dmesg：
```
fki: nablight 80% -> ktz8866-backlight raw=1638 (max=2047)
```
`/sys/class/backlight/ktz8866-backlight/brightness` = 1638 稳定；guest 正常起（SpringBoard/backboardd/WorldClockWidget、SWEET FB fence、monitor 正常）。
⇒ 证明「驱动全在 ko、guest 内核冻结」路线成立，nablight 不再需要 guest 内核改动（云端 stage 9998 降级为备用，不启用）。

## 4. 设备部署口径（"内核冻结"后的标准状态）

- guest：`/lib/firmware/xnu/kernel.macho` = CI 基线 `2a5cc456…`（两处路径一致 + 备份）。
- 宿主模块：`w3b3/fki.ko`、`w3b3/xnu.ko`（VM 另有 bonito-shim73 vermagic 版）。
- 宿主服务：`backlightd`（若 ko 内置则改为仅控制/兜底）、`fbkms`、evdev 注入按需启停。

## 5. 单变量与纪律

- 每轮只动一处；记录 sha/备份；≤10 s 轮询读 dmesg（见 `docs/上板测试纪律.md` D1）。
- 先静态对照再上板；失败先自行多次重试再上报。

## 6. 待办顺序

1. fki-ko 加 nbl 控制（编译 vermagic 7.3.0-sm8150+ 设备版 + 7.3.6-0-krjy VM 版）。
2. 真机：装 fki（不动 guest 内核）→ 验亮度与启动。
3. 回填映射表其余项，逐驱动批量推进。
