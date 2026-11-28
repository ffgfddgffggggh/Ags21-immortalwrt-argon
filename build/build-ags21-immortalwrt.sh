#!/usr/bin/env bash
# ============================================================================
#  AGS21 自编 ImmortalWrt 固件 —— 在 Linux 里跑
#
#  基于 ImmortalWrt 25.12.2；设备支持来自 AGS21 设备树
#  mt7981b-aigo-ags21.dts（1 WAN + 2 LAN、LED/按键、1 GB 内存、eMMC 分区）。
#  目标源码：https://github.com/immortalwrt/immortalwrt.git ，钉在 v25.12.2。
#
#  用法（必须在 Linux 原生文件系统里编译，不能放 /mnt/c）：
#      B=<本仓库的 build 目录>
#      bash $B/build-ags21-immortalwrt.sh --stage=sync   # 只拉源码 + 打补丁
#      bash $B/build-ags21-immortalwrt.sh --stage=dtb    # 再验设备树能否编过
#      bash $B/build-ags21-immortalwrt.sh                # 默认 --stage=all，出完整固件
#
#  stage=sync : 拉源码 + 装 feeds + 打补丁（用来确认补丁能干净应用）
#  stage=dtb  : 再跑 target/linux/prepare + 主机 dtc 验 DTS（不编内核）
#  stage=all  : 完整编出 ...-aigo_ags21-squashfs-sysupgrade.itb
#
#  脚本幂等：重复跑不会重复追加内容；补丁锚点对不上会明确报错而不是乱改。
#
#  设计要点（详见仓库根目录 README.md）：
#    1) 源码是 ImmortalWrt v25.12.2，所有包都直接从 ImmortalWrt 自家的
#       feed 里选，不用从别处搬包 —— ddns-go、luci-app-homeproxy、
#       sing-box 本版不装（用户决定不用）。
#    2) 首页「温度」「CPU 使用率」不用注入 —— ImmortalWrt 的
#       luci-mod-status 自带这两行（靠 autocore 的 /sbin/tempinfo、
#       /sbin/cpuinfo），只要把 autocore 选进固件就行。
#    3) 设备本身的东西（DTS、filogic.mk、02_network、platform.sh、
#       四个开机/板级脚本、fit 工具）来自 AGS21 设备树与板级配置，
#       锚点已在 ImmortalWrt openwrt-25.12 分支上逐一核对过。
#    4) LuCI 默认主题是 Argon（luci-theme-argon + luci-app-argon-config，
#       bootstrap 留作备用），另装 miniupnpd-nftables + luci-app-upnp 提供 UPnP。
# ============================================================================
set -euo pipefail

VERSION="v25.12.2"
REPO="https://github.com/immortalwrt/immortalwrt.git"
WORKDIR="${AGS21_WORKDIR:-$HOME/immortalwrt-ags21-argon}"
STAGE="all"

for a in "$@"; do
	case "$a" in
		--stage=*)   STAGE="${a#--stage=}" ;;
		--workdir=*) WORKDIR="${a#--workdir=}" ;;
		-h|--help)   sed -n '2,20p' "$0"; exit 0 ;;
		*) echo "未知参数：$a"; exit 2 ;;
	esac
done

HERE="$(cd "$(dirname "$0")" && pwd)"
DTS_SRC="$HERE/../mt7981b-aigo-ags21.dts"
MK_ADD="$HERE/filogic.mk.add"

log()  { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m[!] %s\033[0m\n' "$*"; }
die()  { printf '\033[1;31m[x] %s\033[0m\n' "$*" >&2; exit 1; }

# ---------------------------------------------------------------- 0. 环境体检
log "环境体检"
[ -f "$DTS_SRC" ] || die "找不到 $DTS_SRC"
[ -f "$MK_ADD" ]  || die "找不到 $MK_ADD"

case "$WORKDIR" in
	/mnt/*) die "WORKDIR 在 /mnt 下（$WORKDIR）。OpenWrt/ImmortalWrt 必须编在 Linux 原生文件系统里，
     否则大小写敏感、符号链接、9p 性能都会出问题。换路径，例如 \$HOME/immortalwrt-ags21-argon。" ;;
esac
[ "$(uname -s)" = "Linux" ] || die "要在 Linux 里跑，当前是 $(uname -s)"

echo "  内核     : $(uname -r)"
echo "  发行版   : $( (. /etc/os-release 2>/dev/null && echo "$PRETTY_NAME") || echo 未知)"
echo "  工作目录 : $WORKDIR"
echo "  CPU 核数 : $(nproc)"
echo "  可用空间 : $(df -h "$HOME" | awk 'NR==2{print $4}')（完整编译约需 20-25 GB）"
echo "  内存     : $(awk '/MemTotal/{printf "%.1f GB\n",$2/1048576}' /proc/meminfo)"

# ---------------------------------------------------------------- 1. 依赖
log "检查构建依赖"
MISSING=""
for c in gcc g++ make perl python3 git rsync unzip gawk gettext file wget; do
	command -v "$c" >/dev/null 2>&1 || MISSING="$MISSING $c"
done
if [ -n "$MISSING" ]; then
	warn "缺少：$MISSING —— 用 apt 安装"
	sudo apt-get update
	sudo apt-get install -y build-essential clang flex bison g++ gawk \
		gcc-multilib g++-multilib gettext git libncurses-dev libssl-dev \
		python3-distutils python3-setuptools rsync swig unzip zlib1g-dev \
		file wget
else
	echo "  依赖齐全"
fi

# ---------------------------------------------------------------- 2. 拉源码
log "准备源码树 ImmortalWrt $VERSION"
if [ -d "$WORKDIR/.git" ]; then
	echo "  已存在，跳过 clone：$WORKDIR"
else
	git clone --depth=1 --single-branch -b "$VERSION" \
		"$REPO" "$WORKDIR"
fi
cd "$WORKDIR"
[ -f target/linux/mediatek/image/filogic.mk ] || die "源码树不完整，缺 filogic.mk"
# 确认拉到的是 ImmortalWrt 而不是官方 OpenWrt（feeds.conf.default 里
# packages/luci 必须指向 immortalwrt 自己的仓库，否则后面选包会缺东西）
grep -q "github.com/immortalwrt/packages.git" feeds.conf.default \
	|| die "feeds.conf.default 里没有 immortalwrt/packages —— 源码树不对"

# ---------------------------------------------------------------- 2.5 装 feeds
# ImmortalWrt 的 feeds.conf.default：
#   packages -> immortalwrt/packages.git;openwrt-25.12
#   luci     -> immortalwrt/luci.git;openwrt-25.12
#   routing / telephony / video -> openwrt 官方同名仓库;openwrt-25.12
# ddns-go / sing-box 在 immortalwrt/packages 里，
# luci-app-homeproxy / luci-app-ddns-go 在 immortalwrt/luci 里，
# 都是 ImmortalWrt 自家的包，不用再从别处搬。
log "准备 feeds（packages / luci / routing …）"
if [ ! -d feeds/luci ]; then
	./scripts/feeds update -a
	./scripts/feeds install -a
else
	echo "  已存在，跳过：$WORKDIR/feeds/luci"
fi

# ---------------------------------------------------------------- 3. 放 DTS
log "安装设备树"
cp -v "$DTS_SRC" target/linux/mediatek/dts/mt7981b-aigo-ags21.dts

# ------------------------------------------------- 3.5 放 uci-defaults 迁移脚本
# 端口改名（lan2/lan3 -> lan1/lan2）后，已存在配置里的 br-lan ports 不会自动跟着变
# （/etc/config/network 只在不存在或为空时生成）。这个脚本在升级后首次开机跑一次，
# 把旧名字原地换成新名字；不装的话桥会去桥不存在的 lan3，那个 LAN 口直接失效。
log "安装 uci-defaults 迁移脚本"
UCI_SRC="$HERE/99-ags21-port-rename"
[ -f "$UCI_SRC" ] || die "找不到 $UCI_SRC"
UCI_DEST="target/linux/mediatek/filogic/base-files/etc/uci-defaults"
mkdir -p "$UCI_DEST"
install -m 0755 "$UCI_SRC" "$UCI_DEST/99-ags21-port-rename"
echo "  $(ls -l "$UCI_DEST/99-ags21-port-rename" | awk '{print $1, $NF}')"

# ------------------------------------- 3.52 放 LuCI 前端资源缓存清除脚本
# 目的：让 LuCI 的 ?v= 在**每次刷机后**都变，逼浏览器重新拉取 /luci-static/ 下的
#       全部资源。ImmortalWrt 的 luci-base 里 runtime.uc:182 也是同一行：
#         pkgs_update_time = stat('/lib/apk/db/installed')?.mtime ?? ...
#       和官方 OpenWrt 一字不差，所以这个脚本在 ImmortalWrt 上照样有效。
log "安装 uci-defaults 缓存清除脚本（让 LuCI 的 ?v= 逐次刷机失效）"
CB_SRC="$HERE/99-ags21-luci-cachebust"
[ -f "$CB_SRC" ] || die "找不到 $CB_SRC"
install -m 0755 "$CB_SRC" "$UCI_DEST/99-ags21-luci-cachebust"
echo "  $(ls -l "$UCI_DEST/99-ags21-luci-cachebust" | awk '{print $1, $NF}')"

# ------------------------------------- 3.53 放 LuCI 默认主题脚本
# 目标：刷完机打开 LuCI，默认就是 Argon 主题（而不是 bootstrap）。
# 机制与 99-ags21-port-rename 相同：放进 target 覆盖层的
# /etc/uci-defaults/，首启执行一次后自删。脚本本身只在当前主题还是
# 出厂默认（bootstrap / 未设置）时才改，手动换过的主题不会被它改回去。
log "安装 uci-defaults 默认主题脚本（LuCI 默认用 Argon）"
AG_SRC="$HERE/99-ags21-argon-default"
[ -f "$AG_SRC" ] || die "找不到 $AG_SRC"
install -m 0755 "$AG_SRC" "$UCI_DEST/99-ags21-argon-default"
echo "  $(ls -l "$UCI_DEST/99-ags21-argon-default" | awk '{print $1, $NF}')"

# ------------------------------------------------- 3.55 放 board.d 无线默认值
# 目标：不保留配置刷完后，无线默认就是开的（SSID/密码见脚本里的注释）。
# 机制与官方版相同：/lib/wifi/mac80211.uc 生成 /etc/config/wireless 时，
# wifi-iface 的 disabled 取 `defaults ? 0 : 1`，defaults 来自
# /etc/board.json 的 wlan.defaults；必须在 board.d 这一层补上。
log "安装 board.d 无线默认值（不保留配置也默认开无线）"
BD_SRC="$HERE/04-ags21-wifi-defaults"
[ -f "$BD_SRC" ] || die "找不到 $BD_SRC"
BD_DEST="target/linux/mediatek/filogic/base-files/etc/board.d"
mkdir -p "$BD_DEST"
install -m 0755 "$BD_SRC" "$BD_DEST/04-ags21-wifi-defaults"
echo "  $(ls -l "$BD_DEST/04-ags21-wifi-defaults" | awk '{print $1, $NF}')"

# ---------------------------------------------------------------- 4. 打补丁
log "打补丁（幂等 + 锚点校验）"
python3 - "$WORKDIR" "$MK_ADD" <<'PYEOF'
import pathlib, sys

root   = pathlib.Path(sys.argv[1])
mk_add = pathlib.Path(sys.argv[2]).read_text(encoding='utf-8')

def apply(path, fn, desc):
    p = root / path
    if not p.exists():
        raise SystemExit('  [失败] 缺文件 %s' % path)
    src = p.read_text(encoding='utf-8')
    new, changed = fn(src)
    if changed:
        p.write_text(new, encoding='utf-8')
        print('  [改动] %-58s %s' % (path, desc))
    else:
        print('  [跳过] %-58s %s' % (path, desc + '（已打过）'))

# --- 4.1 filogic.mk：追加 Device/aigo_ags21 --------------------------------
# ImmortalWrt 的 filogic.mk 里同样有 define Device/cmcc_rax3000m_common，
# 结构与官方版一致（DEVICE_DTS_DIR、--pad 4096、LOADADDR、KERNEL、
# IMAGES、IMAGE_SIZE、emmc-gpt.bin），所以这份设备定义不用改。
def patch_filogic(src):
    if 'aigo_ags21' in src:
        return src, False
    if not src.endswith('\n'):
        src += '\n'
    return src + '\n' + mk_add, True

apply('target/linux/mediatek/image/filogic.mk', patch_filogic,
      '新增 Device/aigo_ags21')

# --- 4.2 02_network：单独给 aigo,ags21 加分支 ------------------------------
# 锚点在 ImmortalWrt openwrt-25.12 分支上核对过，一字不差：
#   mediatek_setup_interfaces() { local board="$1" <空行> case $board in
# 分支内容必须与 dts 里声明的 label 严格一致：
#   WAN = eth1（gmac1 + SoC 内置 PHY），LAN = 面板 LAN1/LAN2 = MT7531 PHY1/PHY2
#   = dts 里 label 的 lan1/lan2（名字对齐面板丝印，不是「PHY 号 + 1」）。
BOARD_CASE = ('mediatek_setup_interfaces()\n'
              '{\n'
              '\tlocal board="$1"\n'
              '\n'
              '\tcase $board in\n')

AIGO_BLOCK = (
    '\taigo,ags21)\n'
    '\t\t# AGS21：1 WAN + 2 LAN（实测定稿，别照抄 cmcc 的 3 LAN）\n'
    '\t\t#   WAN = eth1（gmac1 + SoC 内置 GbE PHY，mdio 地址 0）\n'
    '\t\t#   LAN = 面板 LAN1/LAN2 = MT7531 PHY1/PHY2 -> dts 里 label 是 lan1 / lan2\n'
    '\t\t#（端口名对齐面板丝印，与上游 rax3000m 的做法相同：名字不是 PHY 号 + 1）\n'
    '\t\t# 必须与 target/linux/mediatek/dts/mt7981b-aigo-ags21.dts 严格一致！\n'
    '\t\t# 改名后已存在配置的迁移见 /etc/uci-defaults/99-ags21-port-rename\n'
    '\t\tucidef_set_interfaces_lan_wan "lan1 lan2" eth1\n'
    '\t\t;;\n'
)

def patch_02network(src):
    # 幂等 + 可升级：若已有 aigo 分支，整块换成当前版本。
    i = src.find('\taigo,ags21)\n')
    if i != -1:
        j = src.find('\t\t;;\n', i)
        if j == -1:
            raise SystemExit(
                '  [失败] 02_network 里 aigo,ags21 分支找不到结束标记（两个制表符 + ;;），请人工确认。')
        j += len('\t\t;;\n')
        if src[i:j] == AIGO_BLOCK:
            return src, False
        return src[:i] + AIGO_BLOCK + src[j:], True

    n = src.count(BOARD_CASE)
    if n != 1:
        raise SystemExit(
            '  [失败] 02_network 里锚点（mediatek_setup_interfaces + case）出现 %d 次，预期 1 次。\n'
            '         上游文本可能变了，请人工确认后再跑。' % n)
    return src.replace(BOARD_CASE, BOARD_CASE + AIGO_BLOCK, 1), True

apply('target/linux/mediatek/filogic/base-files/etc/board.d/02_network',
      patch_02network, '新增 aigo,ags21 网口分支')

# --- 4.3 platform.sh：并进 cmcc,rax3000m 的 3 条 case 列表 -------------------
# 这三处都是纯 case 列表（同样的处理动作），所以并进去是正确的：
#   platform_do_upgrade    -> fit_do_upgrade    （eMMC 上的 FIT 升级）
#   platform_check_image   -> fit_check_image
#   platform_copy_config   -> emmc_copy_config  （保留配置）
# ImmortalWrt openwrt-25.12 分支上核对过：锚点恰好出现 3 次。
ANCHOR = '\tcmcc,rax3000m|\\\n'
INSERT = '\taigo,ags21|\\\n'

def patch_platform(src):
    if 'aigo,ags21|' in src:
        return src, False
    n = src.count(ANCHOR)
    if n != 3:
        raise SystemExit(
            '  [失败] platform.sh 里锚点 %r 出现 %d 次，预期 3 次。\n'
            '         上游文本可能变了，请人工确认后再跑。' % (ANCHOR.strip(), n))
    return src.replace(ANCHOR, INSERT + ANCHOR), True

apply('target/linux/mediatek/filogic/base-files/lib/upgrade/platform.sh',
      patch_platform, 'fit_do_upgrade / fit_check_image / emmc_copy_config')

# --- 4.4 没有 10_system.js 注入 --------------------------------------------
# 官方 LuCI 的 10_system.js 没有「温度」「CPU 使用率」这两行。
# ImmortalWrt 的 luci-mod-status 自带这两行
# （getTempInfo / getCPUUsage 两个 rpc，数据来自 autocore 的
# /sbin/tempinfo、/sbin/cpuinfo），所以本版**不打这个补丁**。
# 只要 .config 里选上 autocore，首页就有温度和 CPU 使用率。
print()
print('  补丁后确认：')
PYEOF

grep -n "^define Device/aigo_ags21\|^TARGET_DEVICES += aigo" target/linux/mediatek/image/filogic.mk
grep -n "aigo,ags21" target/linux/mediatek/filogic/base-files/etc/board.d/02_network
echo "  platform.sh 命中 aigo,ags21 次数：$(grep -c 'aigo,ags21|' target/linux/mediatek/filogic/base-files/lib/upgrade/platform.sh)"

# DTS 里引用的所有 label，确认它们在整棵 dts 里都有定义（廉价的自检）
python3 - "$WORKDIR" <<'PYEOF'
import pathlib, re, sys
root = pathlib.Path(sys.argv[1])
dts = (root / 'target/linux/mediatek/dts/mt7981b-aigo-ags21.dts').read_text(encoding='utf-8')
# 我们只能校验本文件内部的自洽性；mt7981b.dtsi 里的定义要等编 dtb 才知道
defined = set(re.findall(r'^\s*([a-z_][a-z0-9_]*):\s', dts, re.M))
used = set(re.findall(r'<&([a-z_][a-z0-9_]*)', dts))
missing = sorted(used - defined)
print('  本文件内定义的 label：%s' % (', '.join(sorted(defined)) or '无'))
print('  <&...> 引用但本文件没定义（应由内核 mt7981b.dtsi + 补丁 117 提供，编 dtb 时才能验）：')
print('    %s' % (', '.join(missing) or '无'))
PYEOF

# 网口名一致性自检：02_network 写进 br-lan 的口，必须在 dts 里有同名 label。
# 不一致的后果不是「少个口」这么轻 —— br-lan 会去桥不存在的接口，桥起不来，
# 设备直接失去网络，只能靠串口救。这是本项目最致命的坑，所以每次编都强制校验。
python3 - "$WORKDIR" <<'PYEOF'
import pathlib, re, sys
root = pathlib.Path(sys.argv[1])
dts = (root / 'target/linux/mediatek/dts/mt7981b-aigo-ags21.dts').read_text(encoding='utf-8')
net = (root / 'target/linux/mediatek/filogic/base-files/etc/board.d/02_network').read_text(encoding='utf-8')

labels = set(re.findall(r'label\s*=\s*"(lan\d+)"', dts))

blk = re.search(r'\taigo,ags21\)\n(.*?)\t\t;;\n', net, re.S)
if not blk:
    raise SystemExit('  [失败] 02_network 里找不到 aigo,ags21 分支')
m = re.search(r'ucidef_set_interfaces_lan_wan\s+"([^"]*)"\s+"?([^"\s]+)"?', blk.group(1))
if not m:
    raise SystemExit('  [失败] aigo 分支里没有 ucidef_set_interfaces_lan_wan')

lan = m.group(1).split()
wan = m.group(2)
bad = [p for p in lan if p not in labels]
print('  02_network: LAN = %s    WAN = %s' % (' '.join(lan), wan))
print('  dts 里的 LAN label: %s' % (', '.join(sorted(labels)) or '无'))
if bad:
    raise SystemExit('  [失败] 这些 LAN 口在 dts 里没有对应 label：%s\n'
                     '         dts 里只有：%s' % (' '.join(bad), ', '.join(sorted(labels))))
if sorted(lan) != sorted(labels):
    raise SystemExit('  [失败] 02_network 的 LAN 列表 %s 与 dts 的 LAN label %s 不一致'
                     % (lan, sorted(labels)))
if wan in labels:
    raise SystemExit('  [失败] WAN 设备 %r 与某个 LAN label 重名' % wan)
print('  [OK] 02_network 与 dts 的网口名一致（LAN %s / WAN %s）' % (' '.join(lan), wan))
PYEOF

# 无线默认值自检：「不保留配置也开无线」全靠 board.json 里的 wlan.defaults。
python3 - "$WORKDIR" <<'PYEOF'
import pathlib, re, sys
p = (pathlib.Path(sys.argv[1]) /
     'target/linux/mediatek/filogic/base-files/etc/board.d/04-ags21-wifi-defaults')
if not p.exists() or p.stat().st_size == 0:
    raise SystemExit('  [失败] %s 不存在或为空（第 3.55 步没装成功）' % p)
src = p.read_text(encoding='utf-8')

blk = re.search(r'aigo,ags21\)\n(.*?)\nesac\n', src, re.S)
if not blk:
    raise SystemExit('  [失败] board.d 无线默认值脚本里没有 aigo,ags21 分支')
body = blk.group(1)

bands = re.findall(r'ucidef_set_wireless\s+(\S+)', body)
if '2g' not in bands or '5g' not in bands:
    raise SystemExit('  [失败] 缺 2g/5g 的 ucidef_set_wireless（实际：%s）'
                     % (','.join(bands) or '无'))
if 'ucidef_set_country' not in body:
    raise SystemExit('  [失败] 没设 country —— mac80211.uc 里 '
                     '`if (!country && band_name != \'2g\') defaults = null`，'
                     '5G 的 defaults 会被丢掉、5G 仍然不启用')
if 'psk2' in body or re.search(
        r'ucidef_set_wireless[ \t]+\S+[ \t]+\S+[ \t]+\S+', body):
    raise SystemExit('  [失败] 无线默认值里给了 encryption/key —— '
                     '当前要求是「OpenWrt 默认设置，无密码」，'
                     '确实要改成加密网络的话，请先改掉 build-ags21-immortalwrt.sh 里的这条断言')
print('  [OK] 无线默认值：bands=%s，country 已设，无密码（上游默认 SSID）'
      % ','.join(bands))
PYEOF

if [ "$STAGE" = "sync" ]; then
	log "stage=sync 完成（拉源码 + 打补丁）"
	exit 0
fi

# ---------------------------------------------------------------- 5. 配置
log "生成 .config（aigo_ags21 + LuCI）"
# 必选配置清单：缺哪行补哪行，已存在的不动。
REQUIRED_CONF=(
	'CONFIG_TARGET_mediatek=y'
	'CONFIG_TARGET_mediatek_filogic=y'
	'CONFIG_TARGET_mediatek_filogic_DEVICE_aigo_ags21=y'
	# ---- LuCI 网页界面 ----
	'CONFIG_PACKAGE_luci=y'
	'CONFIG_PACKAGE_luci-ssl=y'
	# 中文界面。必须写 CONFIG_LUCI_LANG_zh_Hans=y（只写
	# CONFIG_PACKAGE_luci-i18n-base-zh-cn=y 会被 make defconfig 静默丢掉，
	# 原因见 ci/config.seed 里的注释）。
	'CONFIG_LUCI_LANG_zh_Hans=y'
	# ---- 设备上的 apk 仓库列表 ----
	'CONFIG_PER_FEED_REPO=y'
	'CONFIG_FEED_packages=y'
	'CONFIG_FEED_luci=y'
	'CONFIG_FEED_routing=y'
	'CONFIG_FEED_telephony=y'
	'CONFIG_FEED_video=y'
	# ---- autocore：首页温度 / CPU 使用率的数据来源 ----
	# ImmortalWrt 的 luci-mod-status 自带这两行，数据来自 autocore 的
	# /sbin/tempinfo、/sbin/cpuinfo。没有 autocore，这两行会显示 '?'。
	'CONFIG_PACKAGE_autocore=y'
	# ---- LuCI 默认主题：Argon（bootstrap 留作备用） ----
	# 默认主题的切换由 build/99-ags21-argon-default 在首启执行
	# （uci set luci.main.mediaurlbase=/luci-static/argon）。
	'CONFIG_PACKAGE_luci-theme-argon=y'
	'CONFIG_PACKAGE_luci-app-argon-config=y'
	'CONFIG_PACKAGE_luci-theme-bootstrap=y'
	# ---- UPnP：miniupnpd-nftables + 界面 ----
	'CONFIG_PACKAGE_miniupnpd-nftables=y'
	'CONFIG_PACKAGE_luci-app-upnp=y'
	# ---- 应用：WireGuard ----
	'CONFIG_PACKAGE_kmod-wireguard=y'
	'CONFIG_PACKAGE_wireguard-tools=y'
	'CONFIG_PACKAGE_luci-proto-wireguard=y'
	# ddns-go / homeproxy / sing-box：用户说不用（2026-11-28），已排除。
	'CONFIG_PACKAGE_kmod-nf-conntrack-netlink=y'
	'CONFIG_PACKAGE_kmod-nft-tproxy=y'
	'CONFIG_PACKAGE_kmod-nft-socket=y'
	'CONFIG_PACKAGE_kmod-tun=y'
	'CONFIG_PACKAGE_kmod-inet-diag=y'
	'CONFIG_PACKAGE_firewall4=y'
	'CONFIG_PACKAGE_ucode-mod-digest=y'
	# ucode-mod-math：homeproxy 的 generate_client.uc 用到了 math，
	# 但上游 LUCI_DEPENDS 只声明了 +ucode-mod-digest，漏了 math。
	# 显式写一行，免得哪天 luci-base 不再顺带带上它。
	'CONFIG_PACKAGE_ucode-mod-math=y'
	# ---- qrencode：命令行二维码工具 ----
	'CONFIG_PACKAGE_libqrencode=y'
	'CONFIG_QRENCODE_PNG=y'
	'CONFIG_PACKAGE_qrencode=y'
)
for _line in "${REQUIRED_CONF[@]}"; do
	if grep -qxF "$_line" .config 2>/dev/null; then
		continue
	fi
	echo "  [补配置] $_line"
	printf '%s\n' "$_line" >> .config
done
unset _line

make defconfig

# 回读校验：make defconfig 会把它**不认识**的符号静默丢弃 ——
# 上游改名 / 包被移除 / 依赖不满足都会让上面「补配置」那一步白做，
# 而编译照样成功、日志照样漂亮，只有刷完机发现少功能才知道。
# 所以这里逐行回读，缺一条就退出，把问题挡在编译之前而不是刷机之后。
_missing=()
for _line in "${REQUIRED_CONF[@]}"; do
	grep -qxF "$_line" .config || _missing+=("$_line")
done
if [ "${#_missing[@]}" -gt 0 ]; then
	warn "以下必选配置在 make defconfig 之后消失了（符号不存在或依赖不满足）："
	printf '     %s\n' "${_missing[@]}" >&2
	die "有 ${#_missing[@]} 项必选配置没进 .config，固件会缺功能"
fi
echo "  [OK] 必选配置回读通过：${#REQUIRED_CONF[@]} 项都在 .config 里"
unset _line _missing

echo "  最终配置："
grep -E 'CONFIG_TARGET_mediatek_filogic_DEVICE_aigo_ags21|CONFIG_TARGET_ROOTFS_PARTSIZE|^CONFIG_PACKAGE_luci|^CONFIG_LUCI_LANG_' .config || true

if [ "$STAGE" = "dtb" ]; then
	log "stage=dtb：只验设备树（主机 cpp + dtc，几秒出结果，不编内核）"
	DTC="$(command -v dtc 2>/dev/null || true)"
	if [ -x "$WORKDIR/staging_dir/host/bin/dtc" ]; then
		DTC="$WORKDIR/staging_dir/host/bin/dtc"
	fi
	if [ -z "$DTC" ]; then
		die "找不到 dtc。Ubuntu 上：sudo apt install device-tree-compiler"
	fi
	echo "  dtc      : $DTC"

	KDIR="$(ls -d "$WORKDIR"/build_dir/target-*/linux-mediatek_filogic/linux-* 2>/dev/null | head -1 || true)"
	if [ -z "$KDIR" ]; then
		warn "还没有内核树，先跑一次 prepare（几分钟）"
		make -j"$(nproc)" target/linux/prepare 2>&1 | tail -3
		KDIR="$(ls -d "$WORKDIR"/build_dir/target-*/linux-mediatek_filogic/linux-* 2>/dev/null | head -1 || true)"
	fi
	[ -n "$KDIR" ] || die "prepare 之后仍找不到内核树"
	echo "  内核树   : $(basename "$KDIR")"

	cp -f "$WORKDIR/target/linux/mediatek/dts/mt7981b-aigo-ags21.dts" \
	      "$KDIR/arch/arm64/boot/dts/mediatek/"

	PRE=/tmp/ags21.pre.dts
	OUT=/tmp/ags21-check.dtb
	DLOG=/tmp/ags21-dtc.log

	( cd "$KDIR" && cpp -nostdinc \
		-I scripts/dtc/include-prefixes \
		-I arch/arm64/boot/dts \
		-I arch/arm64/boot/dts/mediatek \
		-I include \
		-undef -D__DTS__ -x assembler-with-cpp \
		arch/arm64/boot/dts/mediatek/mt7981b-aigo-ags21.dts -o "$PRE" )
	echo "  预处理   : $(wc -l < "$PRE") 行"

	rm -f "$OUT"
	"$DTC" -I dts -O dtb -o "$OUT" "$PRE" 2>"$DLOG" || true

	# mt7981b.dtsi 是内核自带的，它的既有告警与我们无关，单独滤掉
	if grep -v 'mt7981b\.dtsi' "$DLOG" | grep -q .; then
		warn "与我们 dts 相关的告警："
		grep -v 'mt7981b\.dtsi' "$DLOG" | head -20
	else
		echo "  告警     : 无（mt7981b.dtsi 自带的告警已忽略）"
	fi

	if [ ! -f "$OUT" ]; then
		warn "dtb 没生成，dtc 完整输出："
		cat "$DLOG"
		exit 1
	fi
	echo
	echo "  ✓ 设备树编译通过：$(wc -c < "$OUT") 字节"

	$DTC -I dtb -O dts "$OUT" > /tmp/ags21-check.dts 2>/dev/null || true
	echo
	echo "  回读核对："
	printf '    %-34s %s\n' "model = \"AIGO AGS21\"" "$(grep -c 'AIGO AGS21' /tmp/ags21-check.dts)"
	printf '    %-34s %s\n' 'compatible aigo,ags21' "$(grep -c 'aigo,ags21' /tmp/ags21-check.dts)"
	printf '    %-34s %s\n' 'memory@40000000 (1GB)' "$(grep -c 'memory@40000000' /tmp/ags21-check.dts)"
	printf '    %-34s %s\n' 'gpio-leds / gpio-keys' "$(grep -c 'gpio-leds\|gpio-keys' /tmp/ags21-check.dts)"
	printf '    %-34s %s\n' 'switch port lan label' "$(grep -c 'label = "lan' /tmp/ags21-check.dts)"
	printf '    %-34s %s\n' 'eMMC partname (factory/production)' "$(grep -c 'partname = ' /tmp/ags21-check.dts)"
	printf '    %-34s %s\n' 'rootdisk' "$(grep -c 'rootdisk' /tmp/ags21-check.dts)"
	echo
	echo "  反编译结果已保存：/tmp/ags21-check.dts"
	exit 0
fi

# ---------------------------------------------------------------- 6. 编译
log "开工编译（第一次要下工具链和源码包，1-3 小时不等）"
START=$(date +%s)
# 用 world，不要手搓步骤。
# 两个坑（实测踩过的）：
#   ① 顺序不能省。target/install 会去生成 root.squashfs，而
#      build_dir/target-*/root-mediatek 这个目录是 package/install 填出来的。
#   ② 不传 PROFILE=：.config 里已经用 DEVICE_ 语法精确选了 aigo_ags21，
#      再传 PROFILE 会触发一次 defconfig 重写，反而可能把设备选择冲掉。
make -j"$(nproc)" world
echo "  耗时 $(( ($(date +%s) - START) / 60 )) 分钟"

# ---------------------------------------------------------------- 7. 结果
log "产物"
ITB=$(ls -1 bin/targets/mediatek/filogic/*aigo_ags21*sysupgrade.itb 2>/dev/null | head -1 || true)
if [ -z "$ITB" ]; then
	warn "没找到 sysupgrade.itb，bin/targets/mediatek/filogic/ 内容："
	ls -l bin/targets/mediatek/filogic/ | head -30
	exit 1
fi
ls -l "$ITB"
echo
sha256sum "$ITB"
echo
python3 "$HERE/fit_configs.py" "$ITB"
