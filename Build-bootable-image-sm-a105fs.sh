#!/usr/bin/env bash
set -Eeuo pipefail

# ============================================================
# Tinos-mobile build and packaging
#
# Outputs:
#   build_artifacts/uefi_boot.img
#   build_artifacts/uefi_boot.tar
#   build_artifacts/tinos-mobile-twrp.zip
#   build_artifacts/cosmos-payload.fat
#
# Uses the original Samsung boot image as its base.
# ============================================================

# ---------------- CONFIGURATION -----------------------------

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

COSMOS_PROJ="$ROOT_DIR/Tinos_mobile.kernel/Tinos_mobile.kernel.csproj"
COSMOS_OUT="${COSMOS_OUT:-$ROOT_DIR/Tinos_mobile.kernel/output-arm64}"

EDK2_DIR="$ROOT_DIR/edk2-exynos7885"
EDK2_PATCHES=(
    "$ROOT_DIR/patches/edk2-exynos7885/001-embedded-cosmos-boot.patch"
    "$ROOT_DIR/patches/edk2-exynos7885/002-gicv2-acpi-madt.patch"
)
EDK2_COMMON_PATCHES=(
    "$ROOT_DIR/patches/edk2/002-virtual-rtc-epoch-diagnostic.patch"
)
EDK2_UEFI="$EDK2_DIR/workspace/UEFI"
EDK2_FD="$EDK2_DIR/workspace/Build/EXYNOS7885Pkg/DEBUG_GCC5/FV/EXYNOS7885PKG_UEFI.fd"

STOCK_BOOT="$ROOT_DIR/stock_boot/boot.img"

LIMINE_EFI="$ROOT_DIR/staging/BOOTAA64.EFI"
LIMINE_BUILD_EFI="$ROOT_DIR/Limine/bin/BOOTAA64.EFI"
LIMINE_CFG="$ROOT_DIR/Tinos_mobile.kernel/Bootloader/limine.conf"

AIK_DIR="${AIK_DIR:-$ROOT_DIR/Android-Image-Kitchen}"

BUILD_DIR="${BUILD_DIR:-$ROOT_DIR/build_artifacts}"
AIK_WORK="$BUILD_DIR/aik-work"

OUTPUT_IMG="$BUILD_DIR/uefi_boot.img"
OUTPUT_TAR="$BUILD_DIR/uefi_boot.tar"
OUTPUT_ZIP="$BUILD_DIR/tinos-mobile-twrp.zip"
COSMOS_FAT_IMAGE="$BUILD_DIR/cosmos-payload.fat"
COSMOS_FAT_SIZE_BYTES=16777216

COSMOS_KERNEL="$COSMOS_OUT/Tinos_mobile.kernel.elf"
COSMOS_PAYLOAD="$BUILD_DIR/cosmos-payload"

# Set these to verified values before installing the ZIP.
TWRP_DEVICE_IDS="${TWRP_DEVICE_IDS:-UNCONFIGURED}"
TWRP_BOOT_PARTITION="${TWRP_BOOT_PARTITION:-UNCONFIGURED}"

# Build switches
BUILD_COSMOS="${BUILD_COSMOS:-1}"
BUILD_EDK2="${BUILD_EDK2:-1}"

# ---------------- UTILITIES ---------------------------------

log() {
    echo
    echo "============================================================"
    echo "$1"
    echo "============================================================"
}

fail() {
    echo "ERROR: $*" >&2
    exit 1
}

require_command() {
    command -v "$1" >/dev/null 2>&1 ||
        fail "Missing dependency: $1"
}

require_file() {
    [[ -f "$1" ]] || fail "Missing file: $1"
}

# ---------------- DEPENDENCIES ------------------------------

for cmd in \
    cosmos tar zip unzip sha256sum file cp cmp git \
    mkfs.vfat mmd mcopy truncate stat make aarch64-linux-gnu-gcc
do
    require_command "$cmd"
done

require_file "$COSMOS_PROJ"
require_file "$STOCK_BOOT"

require_file "$LIMINE_EFI"
require_file "$LIMINE_CFG"

if [[ -f "$LIMINE_BUILD_EFI" ]] && ! cmp -s "$LIMINE_EFI" "$LIMINE_BUILD_EFI"; then
    fail "Staged Limine EFI is stale; run ./prep-env.sh before packaging"
fi

[[ -x "$AIK_DIR/unpackimg.sh" ]] ||
    fail "Android Image Kitchen unpackimg.sh not found"

[[ -x "$AIK_DIR/repackimg.sh" ]] ||
    fail "Android Image Kitchen repackimg.sh not found"

[[ -f "$EDK2_DIR/build.sh" ]] ||
    fail "EDK2 build.sh not found"

mkdir -p "$BUILD_DIR"

# ---------------- 1. BUILD COSMOS ---------------------------

if [[ "$BUILD_COSMOS" == "1" ]]; then
    log "[1/6] Building Cosmos Gen3 ARM64"

    cosmos build \
        --project "$COSMOS_PROJ" \
        -c Release \
        -a arm64

    require_file "$COSMOS_KERNEL"
else
    log "[1/6] Skipping Cosmos build"
fi

require_file "$COSMOS_KERNEL"

rm -rf "$COSMOS_PAYLOAD"
mkdir -p "$COSMOS_PAYLOAD/EFI/BOOT" "$COSMOS_PAYLOAD/boot"

cp "$COSMOS_KERNEL" \
    "$COSMOS_PAYLOAD/boot/Tinos_mobile.kernel.elf"

cp "$LIMINE_EFI" \
    "$COSMOS_PAYLOAD/EFI/BOOT/BOOTAA64.EFI"

cp "$LIMINE_CFG" \
    "$COSMOS_PAYLOAD/limine.conf"

log "Creating embedded Limine FAT volume"

rm -f "$COSMOS_FAT_IMAGE"
truncate -s "$COSMOS_FAT_SIZE_BYTES" "$COSMOS_FAT_IMAGE"
mkfs.vfat -F 16 "$COSMOS_FAT_IMAGE"

mmd -i "$COSMOS_FAT_IMAGE" ::/EFI
mmd -i "$COSMOS_FAT_IMAGE" ::/EFI/BOOT
mmd -i "$COSMOS_FAT_IMAGE" ::/boot
mcopy -i "$COSMOS_FAT_IMAGE" \
    "$COSMOS_PAYLOAD/EFI/BOOT/BOOTAA64.EFI" \
    ::/EFI/BOOT/BOOTAA64.EFI
mcopy -i "$COSMOS_FAT_IMAGE" \
    "$COSMOS_PAYLOAD/boot/Tinos_mobile.kernel.elf" \
    ::/boot/Tinos_mobile.kernel.elf
mcopy -i "$COSMOS_FAT_IMAGE" \
    "$COSMOS_PAYLOAD/limine.conf" \
    ::/limine.conf

# ---------------- 2. BUILD EDK2 -----------------------------

if [[ "$BUILD_EDK2" == "1" ]]; then
    log "[2/6] Building Exynos7885 EDK2"

    EDK2_PATCHES_APPLIED=()
    EDK2_COMMON_PATCHES_APPLIED=()
    restore_edk2_patches() {
        local index
        for ((index=${#EDK2_PATCHES_APPLIED[@]} - 1; index >= 0; index--)); do
            git -C "$EDK2_DIR" apply --reverse "${EDK2_PATCHES_APPLIED[$index]}" || {
                echo "ERROR: Failed to restore EDK2 patch state" >&2
                return 1
            }
        done
        for ((index=${#EDK2_COMMON_PATCHES_APPLIED[@]} - 1; index >= 0; index--)); do
            git -C "$ROOT_DIR/edk2" apply --reverse "${EDK2_COMMON_PATCHES_APPLIED[$index]}" || {
                echo "ERROR: Failed to restore common EDK2 patch state" >&2
                return 1
            }
        done
    }

    trap 'restore_edk2_patches' EXIT

    for patch in "${EDK2_COMMON_PATCHES[@]}"; do
        if git -C "$ROOT_DIR/edk2" apply --reverse --check "$patch" >/dev/null 2>&1; then
            continue
        fi

        git -C "$ROOT_DIR/edk2" apply --check "$patch" ||
            fail "Common EDK2 patch does not apply cleanly: $patch"
        git -C "$ROOT_DIR/edk2" apply "$patch" ||
            fail "Failed to apply common EDK2 patch: $patch"
        EDK2_COMMON_PATCHES_APPLIED+=("$patch")
    done

    for patch in "${EDK2_PATCHES[@]}"; do
        if git -C "$EDK2_DIR" apply --reverse --check "$patch" >/dev/null 2>&1; then
            continue
        fi

        git -C "$EDK2_DIR" apply --check "$patch" ||
            fail "EDK2 patch does not apply cleanly: $patch"
        git -C "$EDK2_DIR" apply "$patch" ||
            fail "Failed to apply EDK2 patch: $patch"
        EDK2_PATCHES_APPLIED+=("$patch")
    done

    (
        cd "$EDK2_DIR"
        ./build.sh
    )

    restore_edk2_patches
    EDK2_PATCHES_APPLIED=()
    trap - EXIT
else
    log "[2/6] Using existing EDK2 build"
fi

require_file "$EDK2_UEFI"
require_file "$EDK2_FD"

EDK2_FD_SIZE="$(stat -c '%s' "$EDK2_FD")"
[[ "$EDK2_FD_SIZE" -eq 2097152 ]] ||
    fail "Unexpected EDK2 firmware size: $EDK2_FD_SIZE bytes (expected 2097152)"

COSMOS_FAT_SIZE="$(stat -c '%s' "$COSMOS_FAT_IMAGE")"
BOOTSHIM_SIZE="$((EDK2_FD_SIZE + COSMOS_FAT_SIZE))"
BOOTSHIM_SIZE_HEX="$(printf '0x%x' "$BOOTSHIM_SIZE")"

# The BootShim copies the appended firmware and FAT volume to the fixed
# firmware address, so its Linux image header must describe both payloads.
rm -f "$EDK2_DIR/BootShim/BootShim.elf"
make -C "$EDK2_DIR/BootShim" \
    UEFI_BASE=0x90000000 \
    "UEFI_SIZE=$BOOTSHIM_SIZE_HEX"

cat \
    "$EDK2_DIR/BootShim/BootShim.bin" \
    "$EDK2_FD" \
    "$COSMOS_FAT_IMAGE" \
    > "$EDK2_UEFI"

[[ -s "$EDK2_UEFI" ]] ||
    fail "EDK2 UEFI output is empty"

log "EDK2 payload information"

file "$EDK2_UEFI"

sha256sum "$EDK2_UEFI"

# ---------------- 3. PREPARE ANDROID IMAGE KITCHEN ----------

log "[3/6] Preparing stock Samsung boot image"

rm -rf "$AIK_WORK"

mkdir -p "$AIK_WORK"

# Copy AIK into an isolated working directory.
cp -a "$AIK_DIR/." "$AIK_WORK/"

cp "$STOCK_BOOT" "$AIK_WORK/boot.img"

(
    cd "$AIK_WORK"
    ./unpackimg.sh boot.img
)

SPLIT_DIR="$AIK_WORK/split_img"
STOCK_KERNEL="$SPLIT_DIR/boot.img-kernel"

require_file "$STOCK_KERNEL"

# Preserve the original boot image's other components.
# Replace ONLY its kernel payload with the complete EDK2 image.

cp "$EDK2_UEFI" "$STOCK_KERNEL"

# ---------------- 4. REPACK BOOT IMAGE ---------------------

log "[4/6] Repacking Samsung boot image"

(
    cd "$AIK_WORK"
    ./repackimg.sh
)

REPACKED_IMG="$AIK_WORK/unsigned-new.img"

require_file "$REPACKED_IMG"

[[ -s "$REPACKED_IMG" ]] ||
    fail "Repacked image is empty"

cp "$REPACKED_IMG" "$OUTPUT_IMG"

log "Validating generated image"

file "$OUTPUT_IMG"

sha256sum "$OUTPUT_IMG"

# ---------------- 5. CREATE ODIN TAR -----------------------

log "[5/6] Creating Odin package"

ODIN_DIR="$BUILD_DIR/odin"

rm -rf "$ODIN_DIR"
mkdir -p "$ODIN_DIR"

# Odin expects the partition image named boot.img.
cp "$OUTPUT_IMG" "$ODIN_DIR/boot.img"
cp -a "$COSMOS_PAYLOAD" "$ODIN_DIR/cosmos-payload"

tar -H ustar \
    -cf "$OUTPUT_TAR" \
    -C "$ODIN_DIR" \
    boot.img cosmos-payload

# ---------------- 6. CREATE TWRP ZIP -----------------------

log "[6/6] Creating TWRP package"

TWRP_DIR="$BUILD_DIR/twrp"

rm -rf "$TWRP_DIR"

mkdir -p "$TWRP_DIR/META-INF/com/google/android"

cp "$OUTPUT_IMG" "$TWRP_DIR/boot.img"
cp -a "$COSMOS_PAYLOAD" "$TWRP_DIR/cosmos-payload"

# Validate configuration strings before inserting them.
if [[ "$TWRP_DEVICE_IDS" != "UNCONFIGURED" ]]; then
    [[ "$TWRP_DEVICE_IDS" =~ ^[A-Za-z0-9_,.-]+$ ]] ||
        fail "Invalid TWRP_DEVICE_IDS"
fi

if [[ "$TWRP_BOOT_PARTITION" != "UNCONFIGURED" ]]; then
    [[ "$TWRP_BOOT_PARTITION" == /dev/block/* ]] ||
        fail "Invalid TWRP_BOOT_PARTITION"
    [[ "$TWRP_BOOT_PARTITION" =~ ^[A-Za-z0-9_./-]+$ ]] ||
        fail "Invalid partition path characters"
fi

cat > "$TWRP_DIR/META-INF/com/google/android/update-binary" <<INSTALLER
#!/sbin/sh

OUTFD="\$2"
ZIPFILE="\$3"

DEVICE_IDS='$TWRP_DEVICE_IDS'
BOOT_PARTITION='$TWRP_BOOT_PARTITION'

ui_print() {
    if [ -e "/proc/self/fd/\$OUTFD" ]; then
        echo "ui_print \$1" > "/proc/self/fd/\$OUTFD"
        echo "ui_print" > "/proc/self/fd/\$OUTFD"
    else
        echo "\$1"
    fi
}

abort() {
    ui_print "ERROR: \$1"
    exit 1
}

ui_print "Tinos-mobile boot image installer"

[ "\$DEVICE_IDS" != "UNCONFIGURED" ] ||
    abort "Device IDs have not been configured"

[ "\$BOOT_PARTITION" != "UNCONFIGURED" ] ||
    abort "Boot partition has not been configured"

DEVICE="\$(getprop ro.product.device)"
BUILD_DEVICE="\$(getprop ro.build.product)"

MATCH=0

OLD_IFS="\$IFS"
IFS=','
for EXPECTED in \$DEVICE_IDS; do
    [ "\$DEVICE" = "\$EXPECTED" ] && MATCH=1
    [ "\$BUILD_DEVICE" = "\$EXPECTED" ] && MATCH=1
done
IFS="\$OLD_IFS"

[ "\$MATCH" = "1" ] ||
    abort "Unsupported device: \$DEVICE / \$BUILD_DEVICE"

[ -b "\$BOOT_PARTITION" ] ||
    abort "Configured boot partition does not exist"

TMP="/tmp/tinos-mobile-install"

mkdir -p "\$TMP" ||
    abort "Cannot create temporary directory"

unzip -p "\$ZIPFILE" boot.img > "\$TMP/boot.img" ||
    abort "Cannot extract boot image"

[ -s "\$TMP/boot.img" ] ||
    abort "Extracted boot image is empty"

IMAGE_SIZE=\$(wc -c < "\$TMP/boot.img")

if command -v blockdev >/dev/null 2>&1; then
    PARTITION_SIZE=\$(blockdev --getsize64 "\$BOOT_PARTITION" 2>/dev/null)

    if [ -n "\$PARTITION_SIZE" ]; then
        [ "\$IMAGE_SIZE" -le "\$PARTITION_SIZE" ] ||
            abort "Image is larger than target partition"
    fi
fi

ui_print "Device verified."
ui_print "Partition verified."
ui_print "Writing boot image..."

dd if="\$TMP/boot.img" \
   of="\$BOOT_PARTITION" \
   bs=4096 ||
    abort "Partition write failed"

sync

ui_print "Installation completed."

exit 0
INSTALLER

chmod 0755 \
    "$TWRP_DIR/META-INF/com/google/android/update-binary"

(
    cd "$TWRP_DIR"
    zip -X -r "$OUTPUT_ZIP" META-INF boot.img cosmos-payload
)

# ---------------- FINISHED ---------------------------------

log "BUILD COMPLETED"

echo
echo "Generated files:"
echo
echo "IMG:  $OUTPUT_IMG"
echo "TAR:  $OUTPUT_TAR"
echo "ZIP:  $OUTPUT_ZIP"
echo "FAT:  $COSMOS_FAT_IMAGE"

echo
echo "EDK2 payload:"
echo "$EDK2_UEFI"

echo
echo "Cosmos payload:"
echo "$BUILD_DIR/cosmos-payload/"

echo
echo "TWRP device IDs: $TWRP_DEVICE_IDS"
echo "TWRP partition:  $TWRP_BOOT_PARTITION"

echo
echo "IMPORTANT:"
echo "The generated boot image currently boots the EDK2 payload."
echo "Limine/Cosmos still require a working UEFI handoff."
echo "Do not install an unverified image."
