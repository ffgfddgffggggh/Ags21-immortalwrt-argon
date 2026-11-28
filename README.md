# AGS21 自编 ImmortalWrt 25.12.2 固件（Argon 版）—— 编译材料包

这套材料的作用：把 AGS21 的**真实硬件差异**（1 WAN + 2 LAN、正确的 LED/按键、
1 GB 内存、正确机型名）编进 ImmortalWrt 25.12.2，出一份自己的
`sysupgrade.itb`。在此之前设备上跑的是官方 RAX3000M 通用镜像，能开机但
LED 全错、多出空网口、机型显示 CMCC。

设备支持来自 AGS21 设备树 `mt7981b-aigo-ags21.dts`，加上 ImmortalWrt
25.12.2 上游源码；三处板级补丁（filogic.mk、02_network、platform.sh）
和开机/板级脚本随仓库一起提供。

和基础版（同一设备、同一版本、不带 Argon）的区别只有两处：LuCI 默认主题
换成 **Argon**，以及装了 **UPnP**（miniupnpd-nftables + 界面）。其余配置相同：
ddns-go、homeproxy、sing-box **不装**。

---

## 0. 本版有什么

- **LuCI 默认主题 Argon**（`luci-theme-argon` + `luci-app-argon-config` 设置页），
  刷完机打开 LuCI 就是 Argon；`luci-theme-bootstrap` 保留作备用，主题出问题时
  还能在 LuCI 里切回去。默认主题的切换由 `build/99-ags21-argon-default`
  在首次开机执行（`uci set luci.main.mediaurlbase=/luci-static/argon`），
  只在当前主题还是出厂默认时才改，手动换过的主题不会被它改回去。
- **UPnP**（`miniupnpd-nftables` + `luci-app-upnp` 界面），支持 IGD / PCP / NAT-PMP。
- 首页「温度」「CPU 使用率」两行：ImmortalWrt 的 `luci-mod-status` **自带**
  这两行（数据来自 `autocore` 的 `/sbin/tempinfo`、`/sbin/cpuinfo`），
  所以本版不用注入补丁、不用额外的 ACL 包，只要把 `autocore` 选进固件就行。

**一句话：本版 = 基础版 + Argon 默认主题 + UPnP。补丁只有三处
（filogic.mk、02_network、platform.sh），全是设备本身的。**

---

## 1. 目标源码

- 仓库：`https://github.com/immortalwrt/immortalwrt.git`
- 分支/标签：**`v25.12.2`**（钉死标签；写这套材料时是 25.12 系列最新的稳定版）
- 想跟进就把 `VERSION` 改成更新的 `v25.12.x` 标签，
  或改成 `openwrt-25.12` 分支（滚动）。
- 内核：ImmortalWrt 25.12 的 mediatek 用 kernel **6.12**。
  DTS 依赖的内核补丁 `117-complete-mt7981b-dtsi.patch`
  （提供 `reg_3p3v`、`int_gbe_phy`）在 ImmortalWrt 25.12 的 mediatek 树里
  本来就有，所以 `mt7981b-aigo-ags21.dts` 不用改。

---

## 2. 怎么跑

在 Linux 里（**不要**在 `/mnt/c` 下编译）：

```bash
B=<本仓库的 build 目录>

# ① 拉源码 + 打补丁（几十秒，先确认补丁能干净应用）
bash $B/build-ags21-immortalwrt.sh --stage=sync

# ② 只验设备树，DTS 语法/标签错误会在这步暴露（几秒出结果，不编内核）
bash $B/build-ags21-immortalwrt.sh --stage=dtb

# ③ 完整编译，出固件（1-3 小时不等）
bash $B/build-ags21-immortalwrt.sh
```

源码树默认落在 `~/immortalwrt-ags21-argon`（`--workdir=` 可以改）。
脚本**幂等**，重复跑不会重复打补丁；锚点对不上会明确报错而不是乱改文件。

编译完脚本会自己打印产物路径、sha256，并调 `fit_configs.py` 告出
**U-Boot 的 bootconf 该设成什么**（见第 4 节，这一步很关键）。

云编译：GitHub Actions，见 `.github/workflows/build-ags21-immortalwrt.yml`
（工作流名 Build AGS21 ImmortalWrt Argon），手动点按钮跑
（`all` / `dtb` / `sync` 三档），产物和日志进 artifact。

### 编出来的固件里有什么

- **LuCI 网页界面**，走 HTTPS（`luci-ssl` = uhttpd + px5g 自签证书），
  默认主题 **Argon**（bootstrap 备用）
- **UPnP**（`miniupnpd-nftables` + `luci-app-upnp`）
- **简体中文界面**（`CONFIG_LUCI_LANG_zh_Hans=y` 那个语言开关；
  注意：直接写 `CONFIG_PACKAGE_luci-i18n-base-zh-cn=y` 是**没用的**，
  `make defconfig` 会默默把它丢掉 —— 那个符号的默认值被 LuCI 生成成
  `default LUCI_LANG_zh_Hans||(ALL&&m)`，必须写语言开关才行）
- 设备上带 apk 软件源（`CONFIG_FEED_*`），刷完还能 `apk add` 装东西
- **首页自带「温度」「CPU 使用率」两行**（ImmortalWrt 原生，靠 autocore）
- **WireGuard**（`kmod-wireguard` + `wireguard-tools` + `luci-proto-wireguard`）
- **ddns-go、homeproxy、sing-box 不装**（用户决定不用）
- **qrencode**（`/usr/bin/qrencode` 命令行二维码工具）
- **不保留配置刷完，无线默认就是开的**（SSID `OpenWrt`，无密码，
  见 `build/04-ags21-wifi-defaults`）

### 磁盘与时间

- 完整编译约需 **20-25 GB**（用 `--depth=1` 浅克隆省掉 ~1.3 GB 历史）
- 必须编在 Linux 原生文件系统里，`/mnt/c` 会有大小写敏感、符号链接、9p 性能三个坑
- 内存建议 ≥4 GB，`-j$(nproc)` 默认吃满核数

---

## 3. 补丁都改了什么

三处，全是设备本身的：

| 补丁 | 文件 | 内容 |
|---|---|---|
| 4.1 | `target/linux/mediatek/image/filogic.mk` | 追加 `define Device/aigo_ags21`：DTS 名、厂家 AIGO/AGS21、eMMC 分区、`IMAGE_SIZE`。结构照 `cmcc_rax3000m_common` 抄的，ImmortalWrt 里那段和官方版一致 |
| 4.2 | `.../filogic/base-files/etc/board.d/02_network` | 单独给 `aigo,ags21` 加分支：`ucidef_set_interfaces_lan_wan "lan1 lan2" eth1`（1 WAN + 2 LAN，名字对齐面板丝印） |
| 4.3 | `.../filogic/base-files/lib/upgrade/platform.sh` | 把 `aigo,ags21` 并进 `cmcc,rax3000m` 的 3 条 case 列表（升级 / 校验 / 保留配置） |

另外四个开机/板级脚本：

| 脚本 | 装机位置 | 作用 |
|---|---|---|
| `99-ags21-port-rename` | `/etc/uci-defaults/` | LAN 口改名后的一次性配置迁移（旧 `lan2/lan3` → 新 `lan1/lan2`） |
| `99-ags21-luci-cachebust` | `/etc/uci-defaults/` | 首启改 `/lib/apk/db/installed` 的 mtime，让 LuCI 的 `?v=` 每次刷机都变，逼浏览器重取前端资源（ImmortalWrt 的 `runtime.uc:182` 和官方版是同一行，照样有效） |
| `99-ags21-argon-default` | `/etc/uci-defaults/` | 首启把 LuCI 默认主题设成 Argon（只在当前主题还是出厂默认时才改） |
| `04-ags21-wifi-defaults` | `/etc/board.d/` | 不保留配置刷完，无线默认开（2G/5G，country CN，无密码） |

---

## 4. 刷机前必做：改 U-Boot 的 bootconf

本镜像是单 DTS、无 overlay，FIT 里只有 **`config-1`** 一个配置节点。
`sysupgrade` 只写 FIT 分区，不会动 `bootconf`，所以刷之前必须进 U-Boot：

```
setenv bootconf config-1
saveenv
```

不改的话，重启后引导不了（官方镜像的 bootconf 是
`config-1#mt7981b-cmcc-rax3000m-emmc`，和本镜像对不上）。

---

## 5. 本版内容清单

| 项目 | 本版 |
|---|---|
| 源码 | `immortalwrt/immortalwrt` @ `v25.12.2` |
| 内核 | 6.12 |
| DTS / LED / 按键 / 网口 / 内存 | 来自 `mt7981b-aigo-ags21.dts` |
| filogic.mk / 02_network / platform.sh | 3 处补丁（锚点已在 ImmortalWrt 树上核对） |
| 10_system.js 注入「温度」「CPU」 | **无**（ImmortalWrt 自带，靠 autocore） |
| LuCI 主题 | **Argon 默认**（`luci-theme-argon` + `luci-app-argon-config`），bootstrap 备用 |
| UPnP | **有**（`miniupnpd-nftables` + `luci-app-upnp`） |
| ddns-go / luci-app-ddns-go | **不装**（用户决定不用） |
| luci-app-homeproxy / sing-box | **不装**（用户决定不用） |
| WireGuard / 中文 / qrencode | 有（相同） |
| OpenClash | **没有**（见第 6 节） |
| 产物 | `...-aigo_ags21-squashfs-sysupgrade.itb` |

---

## 6. 没做的事（待定）

- **OpenClash 没装。** ImmortalWrt 自家没有 OpenClash，要加得从第三方源
  （比如 `OpenClash` 的 release 包或 `passwall`/`ssr-plus` 这类
  ImmortalWrt 常见的代理包）另行接入，没在没实测的情况下往固件里塞。
- **没在真机上验证。** 这套材料只做了静态核对（脚本语法、DTS 编译、
  补丁锚点、包名存在性），**没有跑完整编译，也没有上机测试**。
  第一次刷之前，务必先跑 `--stage=dtb`，再跑完整编译，刷机时备好串口。
- **eMMC 频率还是 26 MHz 保守值**（dts 里的待定项），104 MHz 要等
  第一版启动验证通过再改。

---

## 7. 文件清单

```
.
├── README.md                          本文件
├── mt7981b-aigo-ags21.dts             设备树
├── build/
│   ├── build-ags21-immortalwrt.sh     本地构建入口（sync / dtb / all）
│   ├── filogic.mk.add                 设备定义（追加进 filogic.mk）
│   ├── 04-ags21-wifi-defaults         board.d：无线默认开
│   ├── 99-ags21-port-rename           uci-defaults：LAN 口改名迁移
│   ├── 99-ags21-luci-cachebust        uci-defaults：LuCI 缓存清除
│   ├── 99-ags21-argon-default         uci-defaults：LuCI 默认主题 Argon
│   ├── fit_configs.py                 读 FIT 配置节点名（定 bootconf 用）
│   └── fit_extract.py                 拆 FIT 镜像的辅助工具
├── ci/
│   ├── ci-build-immortalwrt.sh        CI 构建入口（调上面的脚本）
│   └── config.seed                    .config 种子（和脚本里的清单保持同步）
└── .github/workflows/
    └── build-ags21-immortalwrt.yml    GitHub Actions 工作流（Build AGS21 ImmortalWrt Argon）
```
