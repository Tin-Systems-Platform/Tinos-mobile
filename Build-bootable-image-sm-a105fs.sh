
#!/usr/bin/env bash
set -Eeuo pipefail

# ============================================================
# Tinos-mobile ARM64 build and packaging
#
# Outputs:
#   build_artifacts/uefi_boot.img
#   build_artifacts/uefi_boot.tar
#   build_artifacts/tinos-mobile-twrp.zip
#
# IMPORTANT:
# This creates a candidate Android boot image.
# Device-specific boot compatibility must be verified.
# ============================================================

# -------------------- CONFIGURATION -------------------------

COSMOS_PROJ="./Tinos_mobile.kernel/Tinos_mobile.kernel.csproj"
COSMOS_OUT="./Tinos_mobile.kernel/output-arm64"

LIMINE_EFI="./staging/BOOTAA64.EFI"
LIMINE_CFG="./Tinos_mobile.kernel/Bootloader/limine.conf"

EDK2_PAYLOAD="./staging/UEFI.fd"

BUILD_DIR="./build_artifacts"

RAMDISK_IMG="$BUILD_DIR/ramdisk.fat"
OUTPUT_BOOT="$BUILD_DIR/uefi_boot.img"

# These MUST be obtained from the original device firmware.
# Do not guess these values.

: "${BOOT_HEADER_VERSION:?Set BOOT_HEADER_VERSION from stock boot image metadata}"
: "${BOOT_PAGE_SIZE:=2048}"

# Required for legacy boot header versions 0-2.
if [[ "$BOOT_HEADER_VERSION" =~ ^[012]$ ]]; then
    : "${BOOT_BASE:?Set BOOT_BASE from stock boot image metadata}"
    : "${BOOT_KERNEL_OFFSET:?Set BOOT_KERNEL_OFFSET from stock boot image metadata}"
    : "${BOOT_RAMDISK_OFFSET:?Set BOOT_RAMDISK_OFFSET from stock boot image metadata}"
    : "${BOOT_TAGS_OFFSET:?Set BOOT_TAGS_OFFSET from stock boot image metadata}"
fi

# Explicitly acknowledge the custom UEFI/FAT arrangement.
: "${EDK2_PAYLOAD_IS_BOOTABLE:?Set to YES only after verifying the Samsung boot protocol}"
: "${UEFI_CONSUMES_FAT_RAMDISK:?Set to YES only if your UEFI implementation supports it}"

[[ "$EDK2_PAYLOAD_IS_BOOTABLE" == "YES" ]] || {
    echo "ERROR: EDK2 payload has not been verified as bootable."
    exit 1
}

[[ "$UEFI_CONSUMES_FAT_RAMDISK" == "YES" ]] || {
    echo "ERROR: FAT32 ramdisk consumption has not been verified."
    exit 1
}

# TWRP installer configuration.
# Obtain these from the actual device and recovery environment.

: "${TWRP_DEVICE_IDS:?Set the verified TWRP device ID(s)}"
: "${TWRP_BOOT_PARTITION:?Set the verified boot partition block-device path}"

# Optional metadata.
BOOT_OS_VERSION="${BOOT_OS_VERSION:-}"
BOOT_OS_PATCH_LEVEL="${BOOT_OS_PATCH_LEVEL:-}"

# -------------------- UTILITIES -----------------------------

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

require_file() {
    [[ -f "$1" ]] || fail "Missing file: $1"
}

require_command() {
    command -v "$1" >/dev/null 2>&1 ||
        fail "Missing required command: $1"
}

# -------------------- DEPENDENCIES --------------------------

for cmd in cosmos mkbootimg mkfs.vfat mmd mcopy tar zip \
           unpack_bootimg file; do
    require_command "$cmd"
done

require_file "$COSMOS_PROJ"
require_file "$LIMINE_EFI"
require_file "$LIMINE_CFG"
require_file "$EDK2_PAYLOAD"

mkdir -p "$BUILD_DIR"

# -------------------- 1. BUILD COSMOS -----------------------

log "[1/6] Building Cosmos Gen3 ARM64"

cosmos build \
    --project "$COSMOS_PROJ" \
    -c Release \
    -a arm64

COSMOS_KERNEL="$COSMOS_OUT/Tinos_mobile.kernel.elf"

require_file "$COSMOS_KERNEL"

# -------------------- 2. CREATE FAT32 IMAGE ------------------

log "[2/6] Creating Limine/Cosmos FAT32 image"

rm -f "$RAMDISK_IMG"

truncate -s 32M "$RAMDISK_IMG"

mkfs.vfat -F 32 "$RAMDISK_IMG" >/dev/null

mmd -i "$RAMDISK_IMG" ::/EFI
mmd -i "$RAMDISK_IMG" ::/EFI/BOOT

mcopy -i "$RAMDISK_IMG" \
    "$LIMINE_EFI" \
    ::/EFI/BOOT/BOOTAA64.EFI

mcopy -i "$RAMDISK_IMG" \
    "$LIMINE_CFG" \
    ::/limine.conf

mcopy -i "$RAMDISK_IMG" \
    "$COSMOS_KERNEL" \
    ::/cosmos.bin

# -------------------- 3. PREPARE BOOT PAYLOAD ---------------

log "[3/6] Preparing EDK2 payload"

# Do NOT blindly append a DTB to an EDK2 firmware image.
# DTB integration must follow the actual EDK2 implementation.

cp "$EDK2_PAYLOAD" "$BUILD_DIR/payload.bin"

# -------------------- 4. CREATE BOOT IMAGE ------------------

log "[4/6] Creating Android boot image"

MKBOOT_ARGS=(
    --kernel "$BUILD_DIR/payload.bin"
    --ramdisk "$RAMDISK_IMG"
    --header_version "$BOOT_HEADER_VERSION"
)

if [[ "$BOOT_HEADER_VERSION" =~ ^[012]$ ]]; then
    MKBOOT_ARGS+=(
        --base "$BOOT_BASE"
        --kernel_offset "$BOOT_KERNEL_OFFSET"
        --ramdisk_offset "$BOOT_RAMDISK_OFFSET"
        --tags_offset "$BOOT_TAGS_OFFSET"
        --pagesize "$BOOT_PAGE_SIZE"
    )
fi

if [[ -n "$BOOT_OS_VERSION" ]]; then
    MKBOOT_ARGS+=(--os_version "$BOOT_OS_VERSION")
fi

if [[ -n "$BOOT_OS_PATCH_LEVEL" ]]; then
    MKBOOT_ARGS+=(--os_patch_level "$BOOT_OS_PATCH_LEVEL")
fi

mkbootimg \
    "${MKBOOT_ARGS[@]}" \
    -o "$OUTPUT_BOOT"

require_file "$OUTPUT_BOOT"

[[ -s "$OUTPUT_BOOT" ]] || fail "Boot image is empty"

# -------------------- 5. VALIDATE BOOT IMAGE ----------------

log "[5/6] Validating boot image"

echo "Image information:"
file "$OUTPUT_BOOT"

mkdir -p "$BUILD_DIR/validation"

unpack_bootimg \
    --boot_img "$OUTPUT_BOOT" \
    --out "$BUILD_DIR/validation"

echo
echo "Extracted components:"
find "$BUILD_DIR/validation" -maxdepth 2 -type f -print

# -------------------- 6. CREATE ODIN TAR -------------------

log "[6/6] Creating Odin TAR"

(
    cd "$BUILD_DIR"
    tar -H ustar -cf uefi_boot.tar --transform='s/uefi_boot.img/boot.img/' uefi_boot.img
)

# -------------------- 7. CREATE TWRP ZIP --------------------

log "Creating TWRP installation package"

TWRP_DIR="$BUILD_DIR/twrp_package"

rm -rf "$TWRP_DIR"

mkdir -p "$TWRP_DIR/META-INF/com/google/android"
mkdir -p "$TWRP_DIR/META-INF/com/tinosmobile"

cp "$OUTPUT_BOOT" "$TWRP_DIR/uefi_boot.img"

# Device configuration consumed by the installer.
cat > "$TWRP_DIR/META-INF/com/tinosmobile/device.conf" <<EOF
DEVICE_IDS="$TWRP_DEVICE_IDS"
BOOT_PARTITION="$TWRP_BOOT_PARTITION"
EOF

# TWRP-compatible shell installer.
cat > "$TWRP_DIR/META-INF/com/google/android/update-binary" <<'INSTALLER'
#!/sbin/sh

OUTFD="$2"
ZIPFILE="$3"

ui_print() {
    echo "ui_print $1" > "/proc/self/fd/$OUTFD"
    echo "ui_print" > "/proc/self/fd/$OUTFD"
}

abort() {
    ui_print "ERROR: $1"
    exit 1
}

TMP="/tmp/tinos_mobile_install"

mkdir -p "$TMP" || abort "Cannot create temporary directory"

command -v unzip >/dev/null 2>&1 ||
    abort "unzip unavailable in recovery"

unzip -p "$ZIPFILE" \
    META-INF/com/tinosmobile/device.conf \
    > "$TMP/device.conf" ||
    abort "Cannot extract device configuration"

. "$TMP/device.conf"

[ -n "$DEVICE_IDS" ] ||
    abort "Device IDs not configured"

[ -n "$BOOT_PARTITION" ] ||
    abort "Boot partition not configured"

DEVICE="$(getprop ro.product.device)"
BUILD_DEVICE="$(getprop ro.build.product)"

case ",$DEVICE_IDS," in
    *",$DEVICE,"*) ;;
    *)
        case ",$DEVICE_IDS," in
            *",$BUILD_DEVICE,"*) ;;
            *) abort "Unsupported device: $DEVICE / $BUILD_DEVICE" ;;
        esac
        ;;
esac

[ -b "$BOOT_PARTITION" ] ||
    abort "Configured boot partition is not a block device"

unzip -p "$ZIPFILE" uefi_boot.img > "$TMP/boot.img" ||
    abort "Cannot extract boot image"

[ -s "$TMP/boot.img" ] ||
    abort "Boot image is empty"

ui_print "Device check passed."
ui_print "Boot partition check passed."
ui_print "Writing Tinos-mobile boot image..."

dd if="$TMP/boot.img" of="$BOOT_PARTITION" bs=4096 ||
    abort "Boot image write failed"

sync

ui_print "Installation completed."
exit 0
INSTALLER

chmod 0755 \
    "$TWRP_DIR/META-INF/com/google/android/update-binary"

# Package ZIP.
rm -f "$BUILD_DIR/tinos-mobile-twrp.zip"

(
    cd "$TWRP_DIR"
    zip -X -r "$OLDPWD/$BUILD_DIR/tinos-mobile-twrp.zip" .
)

# -------------------- FINISHED ------------------------------

log "BUILD COMPLETED"

echo "Generated artifacts:"
echo
echo "Boot image:  $OUTPUT_BOOT"
echo "Odin TAR:    $BUILD_DIR/uefi_boot.tar"
echo "TWRP ZIP:    $BUILD_DIR/tinos-mobile-twrp.zip"
echo
echo "NOTE: Artifact generation does not establish"
echo "Samsung bootloader or EDK2 compatibility."
