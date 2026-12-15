# iOS16 根卷扩到 128 GiB（HFSX · hosted XNU）——实操实录与踩坑全集

- 日期：2026-12-08 ～ 2026-12-09
- 设备：小米平板 5（nabu / SM8150），宿主 Linux 持久化，WiFi SSH `nabu@192.168.2.37`
- 目标：把真机上 iOS16.7 (20H392) rootfs（HFSX）从 16 GiB 扩到 128 GiB，并在「设置 → 关于本机」生效
- 结果：**成功**。判据三连：
  1. guest console（dmesg 捕获）：`hfsgrow: before: hfs, 16383 MB, 4278 MB free` → `hfsgrow: after: hfs, 131072 MB, 118955 MB free` → `hfsgrow: done`
  2. 设备实测（用户）：总容量 137 GB、可用 124.68 GB
  3. 卷头持久化：改动写在 `/mnt/iosroot/ios16-root-20H392.img` 内，guest 重启后仍生效（非易失）

---

## 0. 一句话结论（先看这个）

扩卷本身只需要让 **XNU 内核**对根卷发一次 `fsctl("/", HFSIOC_RESIZE_VOLUME, &want)`。上游 Bonito 的 `hfsgrow` 二进制早就在设备里，真正卡住我们的只有两件事：**(a) 让 launchd 真的执行它；(b) 让它拿到目标尺寸**。两者都已解决，且**不需要重编任何内核**（现用内核 `2a5cc456…` 自带 `hfs_resize.c`）。

---

## 1. 关键事实与坐标（速查）

| 项 | 值 |
|---|---|
| 在用根卷 | `/mnt/iosroot/ios16-root-20H392.img`（128 GiB 文件，HFSX，块 4096，卷头在文件偏移 1024） |
| guest 内核 | `/lib/firmware/xnu/kernel.macho` = sha256 `2a5cc4566862bf765d5f9fd16f84b960d4bf15e7d1b3cd41d135ecd80b60cf0b`（Bonito CI 产物，含 `hfs_resize.c`/`_hfs_resize_debug`，strings+nm 实证） |
| hfsgrow 二进制 | 卷内 `/usr/local/hfsgrow`（Mach-O arm64，69,344 B，链接 `/usr/lib/libSystem.B.dylib`） |
| launchd 载体 | 卷内 `/System/Library/LaunchDaemons/com.nabu.hfsgrow.plist` |
| 部署脚本 | `/home/nabu/xh-deploy/ios-live.sh` → `w3b3/run-w3b3-board.sh`（bootargs 含 `serial=1 rootrw=1 amfi_allow_any_signature=1 cs_enforcement_disable=1`） |
| 扩容程序源码 | GitHub `BonitoKernelXNU` 仓库 `bonito/userland/hfsgrow/main.c`（`fsctl("/", _IOW('h',2,u64), &want, 0)`） |

---

## 2. 正解链路（本次成功的最短路径）

1. Linux 侧停 guest（`stop_run` → `rmmod xnu/fki`），保证卷未被 XNU 占用。
2. 给卷头 **attributes 置 UNMNT(clean) 位**（详见 §3.1），`insmod hfsplus.ko`，`mount -t hfsplus -o rw,force`。
3. 把**打过补丁的 hfsgrow** 放进 `/usr/local/hfsgrow`（原文件备份为 `hfsgrow.orig`）。
4. 写 `com.nabu.hfsgrow.plist`：Label 用**新名字**（见 §3.3），`ProgramArguments = ["/usr/local/hfsgrow"]`（**直接执行，无参数**），输出到 `/private/var/tmp/hfsgrow.{out,err}`。
5. 卸载卷，跑 `ios-live.sh` 装载 guest。launchd 在开机早期 `exec hfsgrow`，二进制用**内置默认 2^37** 直接 fsctl。
6. console 出现 `before/after/done` 即成功；设置页核对容量。

---

## 3. 踩过的坑（全部实测，按血泪程度排序）

### 3.1 hfsplus 挂 rw：UNMNT 位在卷头 offset 4，不是 offset 8（最大的坑）

- 现象：`mount -o rw,force` 命令成功，但 `/proc/mounts` 显示 `ro`；写文件报 `EROFS`；dmesg：`hfsplus: Filesystem was not cleanly unmounted ... mounting read-only.`
- 根因：HFSPlusVolumeHeader 布局是 `signature(0) version(2) attributes(4) lastMountedVersion(8) journalInfoBlock(12)...`。**attributes 在 offset 4**（文件偏移 1028 起 4 字节大端）。我们此前所有"clean bit 手术"都打在 **offset 8**（lastMountedVersion），等于**从没置对过**，rw 一直靠运气/旧状态。
- 正确操作（一行）：`attrs |= 0x100`（HFSPLUS_VOL_UNMNT = 1<<8，源码 `/root/kbuild-nabu730/include/linux/hfs_common.h:274`）。
- Linux hfsplus 的降级判定链（`fs/hfsplus/super.c`，实测版本行为一致）：
  1. `!(attributes & UNMNT)` → **强制 ro**（即使 `force` 也绕不过）；
  2. `force` 被消费后跳过后续；
  3. `SOFTLOCK`(bit15) → ro；
  4. `JOURNALED`(bit9) 且非 rdonly → ro。
- 副产物：本卷 attributes 实测 `0x80002000`（SOFTLOCK+JOURNALED 都在）⇒ 必须 `rw,force`，且**每轮都要重置换 UNMNT**（hfsplus 正常卸载时会清掉）。
- **旧经验更正**：`secondary volume header` 尾扇区复制、fsync 静止态手术（`grow-final.sh` 那一套）**在本轮不是必需条件**；真正卡点是上面的 attributes 位。

### 3.2 launchd 到底执不执行我们的 job（旧结论推翻一半）

- 旧结论「独立 LaunchDaemons plist 从不执行」**错误**。实测：plist 放进 `/System/Library/LaunchDaemons/`、guest 起来后 **dmesg 出现 `fki: xnu] exec hfsgrow`**。机制是通的。
- 但它**只在特定时机/形态下**成功过数次里的少数几次。可复现的成功形态是 **§3.4 的 r4**（直接执行二进制 + 无参 + 新 Label）。中间失败过的形态见 §3.4，便于日后识别。
- `/bin/sh` 在这个 iOS16 rootfs 里**不存在**（`/bin/` 只有 `df`、`ps`；`/usr/local/bin` 为空）。所以 `ProgramArguments=["/bin/sh","-c","..."]` 永远失败——别再用。

### 3.3 launchd 只传 argv[0]（参数丢失）

- 现象：plist 写 `["/usr/local/hfsgrow","137438953472"]`，程序却打印 `usage: hfsgrow BYTES`。
- 判据：main 反汇编第一句是 `cmp w0,#2 ; b.lt usage`，usage 出现在 `strtoull` **之前** ⇒ 真的是 argc<2，参数没送到（不是程序读错）。
- 结论：**不要依赖 launchd 传参**。改为让二进制自带默认值（§4）。

### 3.4 plist 演进记录（r1–r4，别再重复试错）

| 轮次 | ProgramArguments | 结果 |
|---|---|---|
| r1 | `["/usr/local/hfsgrow","137438953472"]` | **exec 成功**，但 `usage`（argc<2，§3.3） |
| r2 | `["/bin/sh","-c","/usr/local/hfsgrow 137438953472"]` | 无 exec（`/bin/sh` 不存在） |
| r3 | 同 r2 + 换新 Label | 无 exec |
| r4 | `["/usr/local/hfsgrow"]` + 补丁二进制 + 新 Label | **成功**：`before/after/done` |

要点：**换新 Label 并不能稳定触发**（r3 反例）；成功要素是「直接执行 + 二进制自带默认值」。RunAtLoad/KeepAlive 用 `true/false` 即可，输出务必指向 **`/private/var/tmp/`**（不要用 `/tmp`，该目录在此 rootfs 不可靠）。

### 3.5 设备重启后的两个环境变化

- 内核变成 **`7.3.0-sm8150+`**（此前 6.8），`/lib/modules/7.3.0-sm8150+/kernel/fs/hfsplus/` 为空 ⇒ **hfsplus 没了**，需手动 `sudo insmod /home/nabu/xh-deploy/hfsplus.ko`（该 .ko 是上轮编译好的，7.6 MB，仍在）。
- 重启后 `/mnt/snap`（旧快照挂载点）不再自动挂载；要读旧副本需自己 `losetup` + `mount -o ro,force`。
- sshd 在高负载时会出现 "Connection timed out during banner exchange"（端口通但不回话）⇒ 耐心等，别物理操作。

### 3.6 二进制签名

- hfsgrow 带 `LC_CODE_SIGNATURE`（dataoff 50016）。改 `__text` 字节会让 CDHash 失效；设备 boot-args 已含 `amfi_allow_any_signature=1` + `cs_enforcement_disable=1`，实测**坏签名照跑**，无需处理。

### 3.7 工具链与环境坑（本机 WSL ↔ 设备）

- **PowerShell 会吞掉/劫持远端命令**：`$VAR`、`grep -E "^xnu|^fki"`（`^`）、含 `|` 或裸词的 grep、heredoc 嵌套，都会被 pwsh 层解释而报错或静默变异。**纪律：所有上板命令写成脚本文件，scp 到设备后 `bash /tmp/xxx.sh` 执行。**
- `wsl -- bash script.py` 会把 .py 当 shell 跑 ⇒ 用 `wsl -- python3 script.py`。
- 别在命令里放 `scp 大图`（曾误写 `scp …/ios16-root-20H392.img`，128 GiB，及时中止；磁盘无恙）。
- 卷内文件读写前，**先备份**（`cp -n … hfsgrow.orig`），并记录原始 sha。

### 3.8 曾经走过的死路（勿重走）

- **原地改卷头**：Linux 侧改完，XNU 挂载 rw 后会回写旧值（时序实测：guest +5s 新值、+10s 变旧值）⇒ 死路。
- **整卷复制/rsync 到新卷**：232 处 ENOENT 特殊节点 + installcoordinationd EACCES + mobileactivationd 崩溃 ⇒ 死路（已回滚）。
- **`cma=8G/2G` cmdline 预留**：Failed to reserve ⇒ 内存走 `mem=3700M + carve_base/carve_mb` 方案（既有成果，勿动）。
- **`-s` 单用户 + rc.normal**：iOS launchd 二进制里明写 `LAUNCH_KEY_SINGLEUSER never did anything anyway` ⇒ 不跑 rc 脚本，死路。
- **debugserver 通道**：`/usr/libexec/debugserver` 从未被 launchd 拉起（plist 多种写法全败），放弃。

---

## 4. 二进制补丁（可复现）

目标：argc<2 时用默认 `2^37 = 137438953472`（128 GiB），其余逻辑不动。

- 文件：`/root/hg.bin`（源自卷内 `/usr/local/hfsgrow`），产物 `/root/hg.patched`，备份 `/root/hg.bin.orig`
- 符号：`_main @ 0x100004000`、`_say @ 0x100004120`、`_size @ 0x1000041e0`
- `__text`：vmaddr `0x100004000` ↔ 文件偏移 `0x4000`
- 覆写点：usage 分支入口 **`0x100004044`（文件 0x4044）起 16 字节**

原指令（0x4044）：
```
90000000  adrp x0, <usage str>
910d1000  add  x0, x0, #0x344
94000035  bl   _say
52800040  mov  w0, #2        ; return 2
```

替换为：
```
d2800000  movz x0, #0
f2c00400  movk x0, #0x20, lsl #32   ; x0 = 0x2_00000000 = 2^37
f9000fe0  str  x0, [sp, #0x18]      ; 与原 strtoull 结果同槽位
14000005  b    0x100004064          ; 进入“当前尺寸 vs 目标”主逻辑
```
- `0x100004064` 处是 `mov x19, x0`（尺寸载入），随后 `_size()` 比较：若当前 ≥ 目标则打印 `already that large: nothing done`（幂等、安全）。
- 校验：`llvm-objdump -d --start-address=0x100004000 --stop-address=0x100004080 /root/hg.patched` 逐条核对。
- 脚本留档：`D:\CatPaw\Projects\e66ae29db0093a49d041383178b34fc2\nabu\tmp\hg-patch.py`

---

## 5. 设备侧操作 Runbook（下次直接照抄）

```bash
# —— 一次性：把脚本与补丁件推上去（本机 WSL 执行）——
scp -q /mnt/d/.../nabu/tmp/hg-round4.sh nabu@192.168.2.37:/tmp/
scp -q /root/hg.patched            nabu@192.168.2.37:/tmp/

# —— 设备上 ——
bash /tmp/hg-round4.sh     # 停 guest → insmod hfsplus → 置 UNMNT → rw 挂载
                           # → 换二进制(自动备份 .orig) → 写 r4 plist → 卸载 → 重装并盯 2 分钟 console
```
判读：dmesg 出现 `hfsgrow: before: ... after: hfs, 131072 MB ... done` 即成功；失败看 `/private/var/tmp/hfsgrow.err`（guest 内需再挂卷查看）。

回滚：
- 二进制：`cp /usr/local/hfsgrow.orig /usr/local/hfsgrow`（需在卷 rw 状态下）
- plist：删除或改 `RunAtLoad=false`（它幂等，留着也只是每次报 already that large）
- 卷本身：`ios16-root-20H392.img.bak16g`（16 GiB 旧卷快照，设备 `/mnt/iosroot/`）

---

## 6. 现状与遗留

- 已生效：卷 16 GiB → **128 GiB**（131072 MB），可用约 124.68 GB（用户实测）。
- 内核仍是 `2a5cc456…`，**没有重编任何东西**；并行推进的「8796 树重建」（vendor staging 完成度：sweet_hfs 78、sweet_bearssl 30、sweet_libpthread 41+桩头）目前**不再需要**，可作为后续内核维护的储备。
- 残留清理候选（未做，低优先）：设备 `/mnt/iosroot/` 下 `log-snap*.img`、`ios16-root-128g-{broken,new}.img`；卷内 `hfsgrow.orig`；`/tmp/hg-*` 脚本。
- 挂起项（与本次无关）：壁纸缺失、软键盘只出候选条、`-s` 之后Guest 行为差异。

---

## 7. 方法论沉淀（给下一次）

1. **先证能力再动手**：`strings/nm` 证实内核自带 `hfs_resize.c` ⇒ 排除"重编内核"这个大坑。
2. **state 判据 vs 因果判据**：dmesg 的 `exec hfsgrow` 是因果证据；`before/after` 是状态证据；两者齐备才宣布成功。
3. **静态否决优先于动态试错**：`/bin/sh` 存在性、launchd 单用户行为、hfsplus 源码判定链，都是只读就否掉整条路线的。
4. **单一变量**：r1–r4 每轮只动一处（参数形态 / 解释器 / Label），才定位出真因。
5. **一切上板动作可回滚、有备份**：真机红线（禁止 flash/erase/写分区；reboot 须当场同意）全程遵守。
