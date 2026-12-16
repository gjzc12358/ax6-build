#!/bin/bash
# 在 FanchmWrt 25.12.6 源码上打「stock 大分区布局」补丁，编译红米 AX6 固件。
# 产物：openwrt/bin/targets/qualcommax/ipq807x/
set -euo pipefail

SRC_REPO="https://github.com/fanchmwrt/fanchmwrt.git"
SRC_BRANCH="fanchmwrt-25.12.6"

HERE="$(cd "$(dirname "$0")" && pwd)"
WORK="${HERE}/openwrt"
JOBS="${JOBS:-$(nproc)}"

if [ ! -d "$WORK/.git" ]; then
	git clone --depth 1 --branch "$SRC_BRANCH" "$SRC_REPO" "$WORK"
fi
cd "$WORK"
echo "== 源码提交: $(git rev-parse HEAD)"

echo "== 1/6 添加 stock 布局 DTS"
DTS_DIR="target/linux/qualcommax/files/arch/arm64/boot/dts/qcom"
cp -f "$HERE/files/ipq8071-ax6-stock.dts" "$DTS_DIR/ipq8071-ax6-stock.dts"

echo "== 2/6 预置 overlay（LAN=192.168.100.1）"
mkdir -p files
cp -a "$HERE/overlay/." files/

echo "== 3/6 注册 redmi_ax6-stock 设备"
MK="target/linux/qualcommax/image/ipq807x.mk"
if ! grep -q '^define Device/redmi_ax6-stock$' "$MK"; then
	awk -v blk="$(cat "$HERE/files/device-block.mk")" \
		'{ print } /^TARGET_DEVICES \+= redmi_ax6$/ { print blk }' "$MK" > "$MK.new"
	mv "$MK.new" "$MK"
fi
grep -q '^define Device/redmi_ax6-stock$' "$MK"

echo "== 4/6 新板名 redmi,ax6-stock 接入各板名分流文件"

# 把 "redmi,ax6|\" 或 "redmi,ax6)" 这一行改成同时包含 -stock 的两行。
alias_ax6_stock() {
	local f="$1"
	[ -f "$f" ] || { echo "!! 缺文件: $f"; exit 1; }
	grep -q 'redmi,ax6-stock' "$f" && return 0
	sed -i 's/^\([[:space:]]*\)redmi,ax6|\\$/\1redmi,ax6-stock|\\\n\1redmi,ax6|\\/' "$f"
	sed -i 's/^\([[:space:]]*\)redmi,ax6)$/\1redmi,ax6-stock|\\\n\1redmi,ax6)/' "$f"
	grep -q 'redmi,ax6-stock' "$f" || { echo "!! 往 $f 插入板名失败"; exit 1; }
	echo "   patched: $f"
}

# 网络接口划分（LAN1-3 / WAN）
alias_ax6_stock "target/linux/qualcommax/ipq807x/base-files/etc/board.d/02_network"
# LED
alias_ax6_stock "target/linux/qualcommax/ipq807x/base-files/etc/board.d/01_leds"
# WiFi 校准提取（0:art 0x1000 0x20000），漏了会没有无线
alias_ax6_stock "target/linux/qualcommax/ipq807x/base-files/etc/hotplug.d/firmware/11-ath11k-caldata"
# fw_env.config，升级时 fw_setenv 依赖它
alias_ax6_stock "package/boot/uboot-tools/uboot-envtools/files/qualcommax_ipq807x"

# 升级逻辑：stock 布局内核和 rootfs 都在同一个 rootfs UBI 里（两个卷），
# 不能沿用 redmi,ax6 的 ubi_kernel 分卷写法，需要单独分支（照搬 ImmortalWrt）。
PLATFORM="target/linux/qualcommax/ipq807x/base-files/lib/upgrade/platform.sh"
if ! grep -q 'redmi,ax6-stock' "$PLATFORM"; then
	SNIP="$(mktemp)"
	cat > "$SNIP" <<'EOF'
	redmi,ax6-stock)
		part_num="$(fw_printenv -n flag_boot_rootfs)"
		if [ "$part_num" -eq "1" ]; then
			CI_UBIPART="rootfs_1"
			target_num=1
			fw_setenv flag_try_sys2_failed 0
		else
			CI_UBIPART="rootfs"
			target_num=0
			fw_setenv flag_try_sys1_failed 0
		fi
		fw_setenv flag_boot_rootfs "$target_num"
		fw_setenv flag_last_success "$target_num"
		fw_setenv flag_boot_success 0
		nand_do_upgrade "$1"
		;;
EOF
	awk -v snip="$SNIP" '
		BEGIN { while ((getline l < snip) > 0) buf = buf l "\n" }
		!d && /^[[:space:]]*spectrum,sax1v1k\)[[:space:]]*$/ { printf "%s", buf; d=1 }
		{ print }
	' "$PLATFORM" > "$PLATFORM.new"
	mv "$PLATFORM.new" "$PLATFORM"
	rm -f "$SNIP"
	grep -q 'redmi,ax6-stock' "$PLATFORM" || { echo "!! platform.sh 插入失败"; exit 1; }
	echo "   patched: $PLATFORM"
fi

# 每次开机把 flag_boot_success 置回 1，否则升级后 U-Boot 会一直认为启动失败。
BOOTCOUNT="target/linux/qualcommax/ipq807x/base-files/etc/init.d/bootcount"
if ! grep -q 'redmi,ax6-stock' "$BOOTCOUNT"; then
	SNIP="$(mktemp)"
	cat > "$SNIP" <<'EOF'
	redmi,ax6-stock)
		# OTA handling should not be used. Reset it just in case.
		fw_setenv flag_ota_reboot 0
		# Not strictly needed but useful to handle partition crash condition
		fw_setenv flag_boot_success 1
		;;
EOF
	awk -v snip="$SNIP" '
		BEGIN { while ((getline l < snip) > 0) buf = buf l "\n" }
		!d && /^[[:space:]]*esac[[:space:]]*$/ { printf "%s", buf; d=1 }
		{ print }
	' "$BOOTCOUNT" > "$BOOTCOUNT.new"
	mv "$BOOTCOUNT.new" "$BOOTCOUNT"
	rm -f "$SNIP"
	grep -q 'redmi,ax6-stock' "$BOOTCOUNT" || { echo "!! bootcount 插入失败"; exit 1; }
	echo "   patched: $BOOTCOUNT"
fi

echo "== 5/6 feeds 与 .config"
./scripts/feeds update -a
./scripts/feeds install -a
cp -f "$HERE/configs/redmi_ax6-stock.config" .config

# 先把上游 feeds 里已知的循环依赖源头显式关掉，避免 kconfig 反复报错
cat >> .config <<'EOF'
# prevent kconfig recursive dependency from upstream feeds bug
# (luci-app-weechat <-> weechat-full <-> weechat-minimal)
# weechat 是 IRC 客户端，AX6 路由器完全用不到
CONFIG_PACKAGE_luci-app-weechat=n
CONFIG_PACKAGE_weechat-full=n
CONFIG_PACKAGE_weechat-minimal=n
CONFIG_PACKAGE_prosody=n

# 解决 fanchmwrt 自家 fwx 翻译包和上游 luci 翻译包路径冲突：
# fwx-dashboard-zh-cn 和 luci-i18n-dashboard-zh-cn 都装
# usr/lib/lua/luci/i18n/dashboard.zh-cn.lmo，apk 拒绝覆盖。
# 留 fwx 自家的，禁掉上游 dashboard 中文翻译，其它模块不受影响。
CONFIG_PACKAGE_luci-i18n-dashboard-zh-cn=n
EOF

if [ -f "$HERE/packages.list" ]; then
	while IFS= read -r pkg; do
		case "$pkg" in ''|\#*) continue ;; esac
		echo "CONFIG_PACKAGE_${pkg}=y" >> .config
	done < "$HERE/packages.list"
fi
make defconfig
grep -q '^CONFIG_TARGET_qualcommax_ipq807x_DEVICE_redmi_ax6-stock=y$' .config \
	|| { echo "!! defconfig 后设备 redmi_ax6-stock 选择丢失，检查补丁"; exit 1; }
if [ -f "$HERE/packages.list" ]; then
	while IFS= read -r pkg; do
		case "$pkg" in ''|\#*) continue ;; esac
		grep -q "^CONFIG_PACKAGE_${pkg}=y$" .config || echo "!! 该分支没有此包，已跳过: $pkg"
	done < "$HERE/packages.list"
fi

# 6/6 编译前再钉死 dashboard 中文冲突：
# packages.list / defconfig 可能把 luci-i18n-dashboard-zh-cn 作为依赖拉回来，
# 它和 fwx 自家 luci-i18n-fwx-dashboard-zh-cn 安装同一文件会导致 apk 拒绝覆盖、
# 在 package/install 阶段整体失败。这里在 defconfig 之后再次强制关闭。
sed -i 's/^CONFIG_PACKAGE_luci-i18n-dashboard-zh-cn=y$/CONFIG_PACKAGE_luci-i18n-dashboard-zh-cn=n/' .config
echo "== dashboard i18n 最终状态:"
grep '^CONFIG_PACKAGE_luci-i18n-dashboard-zh-cn' .config || echo "  (未声明)"
grep '^CONFIG_PACKAGE_luci-i18n-fwx-dashboard-zh-cn' .config || echo "  (fwx 包未声明)"

echo "== 6/6 编译（并行 ${JOBS}）"
make -j"$JOBS" download || true
# 先并行编一遍；如果失败，回退到 -j1 V=s 抓详细日志
if ! make -j"$JOBS"; then
	echo "!! 并行编译失败，回退单线程详细日志模式"
	make -j1 V=s
fi

echo "== 产物:"
find bin/targets/qualcommax/ipq807x -maxdepth 1 -type f -printf '%f  %s bytes\n' | sort
