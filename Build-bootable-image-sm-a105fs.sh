#!/usr/bin/env bash
set -Eeuo pipefail

# ============================================================
# Tinos-mobile build and packaging
#
# Outputs:
#   build_artifacts/uefi_boot.img
#   build_artifacts/uefi_boot.tar
#   build_artifacts/tinos-mobile-twrp.zip
#
# Uses the original Samsung boot image as its base.
# ============================================================

# ---------------- CONFIGURATION -----------------------------

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

COSMOS_PROJ="$ROOT_DIR/Tinos_mobile.kernel/Tinos_mobile.kernel.csproj"
COSMOS_OUT="$ROOT_DIR/Tinos_mobile.kernel/output-arm64"

EDK2_DIR="$ROOT_DIR/edk2-exynos7885"
EDK2_UEFI="$EDK2_DIR/workspace/UEFI"

STOCK_BOOT="$ROOT_DIR/stock_boot/boot.img"

LIMINE_EFI="$ROOT_DIR/staging/BOOTAA64.EFI"
LIMINE_CFG="$ROOT_DIR/Tinos_mobile.kernel/Bootloader/limine.conf"

AIK_DIR="${AIK_DIR:-$ROOT_DIR/Android-Image-Kitchen}"

BUILD_DIR="$ROOT_DIR/build_artifacts"
AIK_WORK="$BUILD_DIR/aik-work"

OUTPUT_IMG="$BUILD_DIR/uefi_boot.img"
OUTPUT_TAR="$BUILD_DIR/uefi_boot.tar"
OUTPUT_ZIP="$BUILD_DIR/tinos-mobile-twrp.zip"

COSMOS_KERNEL="$COSMOS_OUT/Tinos_mobile.kernel.elf"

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

for cmd in cosmos tar zip unzip sha256sum file cp; do
    require_command "$cmd"
done

require_file "$COSMOS_PROJ"
require_file "$STOCK_BOOT"

require_file "$LIMINE_EFI"
require_file "$LIMINE_CFG"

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

    mkdir -p "$BUILD_DIR/cosmos-payload"

    cp "$COSMOS_KERNEL" \
        "$BUILD_DIR/cosmos-payload/cosmos.bin"

    cp "$LIMINE_EFI" \
        "$BUILD_DIR/cosmos-payload/BOOTAA64.EFI"

    cp "$LIMINE_CFG" \
        "$BUILD_DIR/cosmos-payload/limine.conf"
else
    log "[1/6] Skipping Cosmos build"
fi

# ---------------- 2. BUILD EDK2 -----------------------------

if [[ "$BUILD_EDK2" == "1" ]]; then
    log "[2/6] Building Exynos7885 EDK2"

    (
        cd "$EDK2_DIR"
        ./build.sh
    )
else
    log "[2/6] Using existing EDK2 build"
fi

require_file "$EDK2_UEFI"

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

tar -H ustar \
    -cf "$OUTPUT_TAR" \
    -C "$ODIN_DIR" \
    boot.img

# ---------------- 6. CREATE TWRP ZIP -----------------------

log "[6/6] Creating TWRP package"

TWRP_DIR="$BUILD_DIR/twrp"

rm -rf "$TWRP_DIR"

mkdir -p "$TWRP_DIR/META-INF/com/google/android"

cp "$OUTPUT_IMG" "$TWRP_DIR/boot.img"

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
    zip -X -r "$OUTPUT_ZIP" META-INF boot.img
)

# ---------------- FINISHED ---------------------------------

log "BUILD COMPLETED"

echo
echo "Generated files:"
echo
echo "IMG:  $OUTPUT_IMG"
echo "TAR:  $OUTPUT_TAR"
echo "ZIP:  $OUTPUT_ZIP"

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
