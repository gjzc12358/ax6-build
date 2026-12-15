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

echo "== 4/6 新板名加入网络默认配置"
NET="target/linux/qualcommax/ipq807x/base-files/etc/board.d/02_network"
if ! grep -q 'redmi,ax6-stock' "$NET"; then
	sed -i 's/^\([[:space:]]*\)redmi,ax6|\\$/\1redmi,ax6-stock|\\\n\1redmi,ax6|\\/' "$NET"
fi
grep -q 'redmi,ax6-stock' "$NET"

echo "== 5/6 feeds 与 .config"
./scripts/feeds update -a
./scripts/feeds install -a
cp -f "$HERE/configs/redmi_ax6-stock.config" .config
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

echo "== 6/6 编译（并行 ${JOBS}）"
make -j"$JOBS" download || true
make -j"$JOBS"

echo "== 产物:"
find bin/targets/qualcommax/ipq807x -maxdepth 1 -type f -printf '%f  %s bytes\n' | sort
