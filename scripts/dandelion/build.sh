#!/bin/bash
# Build dandelion 7.3.8 kernel Image, modules and canonical DTB in WSL.
# Usage (in WSL):
#   KBUILD_BUILD_VERSION=216 scripts/dandelion/build.sh [OUT_DIR]
set -euo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT="${1:-/root/src/dandelion-repo-out}"
JOBS="${JOBS:-$(nproc)}"
VER="${KBUILD_BUILD_VERSION:-216}"
KREL="${KBUILD_KERNELRELEASE:-7.3.8-userxd+}"

# 调试：删掉旧输出，避免脏构建干扰
rm -rf "$OUT"
mkdir -p "$OUT"
cp "$REPO/configs/dandelion-7.3.8.config" "$OUT/.config"

# Keep embedded FDT identical to canonical DTS before compiling
python3 "$REPO/scripts/dandelion/sync_fdt.py"
python3 "$REPO/scripts/dandelion/sync_fdt.py" --check

# 加 V=1 打开详细编译日志
make -C "$REPO" O="$OUT" ARCH=arm64 LLVM=1 V=1 KBUILD_BUILD_VERSION="$VER" olddefconfig KERNELRELEASE="$KREL"
make -C "$REPO" O="$OUT" ARCH=arm64 LLVM=1 V=1 KBUILD_BUILD_VERSION="$VER" -j"$JOBS" \
    Image modules dtbs KERNELRELEASE="$KREL"

# GPU DDK module ABI invariants (must match lockdep DDK pvrsrvkm.ko / pvr7_compat.ko)
rel="$(cat "$OUT/include/config/kernel.release")"
echo "kernel.release=$rel"
[ "$rel" = "7.3.8-userxd+" ] || { echo "unexpected kernel.release=$rel"; exit 1; }
for sym in CONFIG_LOCKDEP=y CONFIG_PROVE_LOCKING=y CONFIG_PREEMPTION=y CONFIG_SMP=y CONFIG_MODULE_UNLOAD=y; do
    grep -q "^${sym}\$" "$OUT/.config" || { echo "ABI config missing: $sym"; exit 1; }
done
grep -q '^# CONFIG_MODVERSIONS is not set$' "$OUT/.config" || { echo "CONFIG_MODVERSIONS must stay off"; exit 1; }

# Verify the exact embedded bringup_board_dtb byte array is inside uncompressed kernel Image.
# (Kernel kbuild dtbs target compiles with -@ when CONFIG_OF_OVERLAY=y, which appends __symbols__;
# sync_fdt.py writes the canonical blob embedded by bringup_fdt_override.c.)
python3 - "$OUT/arch/arm64/boot/Image" "$REPO/drivers/misc/bringup_fdt_blob.h" <<'PY'
import hashlib, re, sys
img = open(sys.argv[1], 'rb').read()
hdr = open(sys.argv[2], encoding='utf-8').read()
arr = hdr[hdr.index('{'):hdr.rindex('}')]
dtb = bytes(int(x, 16) for x in re.findall(r'0x([0-9a-f]{2})', arr))
assert img[56:60] == b'ARMd', 'not an arm64 Image'
assert dtb[:4] == b'\xd0\x0d\xfe\xed' and dtb in img, 'embedded bringup_board_dtb not byte-exact inside Image!'
print(f"IMAGE_DTB_OK image_bytes={len(img)} embedded_dtb_bytes={len(dtb)} dtb_sha256={hashlib.sha256(dtb).hexdigest()}")
PY
