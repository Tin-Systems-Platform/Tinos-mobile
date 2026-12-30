#!/usr/bin/env bash
set -euo pipefail

# ============================================================
# Tinos-mobile - Environment Preparation
# EDK2 Exynos 7884/7885 + Limine ARM64 UEFI
# ============================================================


ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
STAGING_DIR="$ROOT_DIR/staging"

EDK2_EXYNOS_REPO="$ROOT_DIR/edk2-exynos7885"
S2MPU08_RTC_REPO="$ROOT_DIR/S2MPU08-RTC-a105-fn"
EDK2_REPO="$ROOT_DIR/edk2"
EDK2_PLATFORMS_REPO="$ROOT_DIR/edk2-platforms"
LIMINE_REPO="$ROOT_DIR/Limine"
LIMINE_PATCHES=(
    "$ROOT_DIR/patches/Limine/001-cosmos-aarch64-identity-map.patch"
    "$ROOT_DIR/patches/Limine/002-arm64-el1-gic-sre.patch"
    "$ROOT_DIR/patches/Limine/003-cosmos-handoff-debug.patch"
)
EDK2_EXYNOS_PATCHES=(
    "$ROOT_DIR/patches/edk2-exynos7885/003-s2mpu08-rtc.patch"
    "$ROOT_DIR/patches/edk2-exynos7885/005-arm-generic-timer-ppis.patch"
)

mkdir -p "$STAGING_DIR"


export GCC5_AARCH64_PREFIX="aarch64-linux-gnu-"

echo "Environment preparation started."
echo "Root: $ROOT_DIR"
echo "Staging: $STAGING_DIR"


command -v aarch64-linux-gnu-gcc >/dev/null || {
    echo "ERROR: AArch64 cross-compiler unavailable."
    exit 1
}

# --- 4. REPOSITORY MANAGEMENT ---

echo "=== Initializing pinned source dependencies ==="

for repo in \
    "$EDK2_EXYNOS_REPO" \
    "$S2MPU08_RTC_REPO" \
    "$EDK2_REPO" \
    "$EDK2_PLATFORMS_REPO" \
    "$LIMINE_REPO"
do
    if [[ ! -f "$repo/.git" && ! -d "$repo/.git" ]]; then
        echo "ERROR: Expected Git submodule is missing: $repo"
        echo "Run: git submodule update --init --recursive"
        exit 1
    fi
done

# Initialize exactly the commits recorded by the parent repository.
git -C "$ROOT_DIR" submodule sync --recursive
git -C "$ROOT_DIR" submodule update --init --recursive --depth 1

echo "Pinned dependency revisions:"

for repo in \
    "$EDK2_EXYNOS_REPO" \
    "$S2MPU08_RTC_REPO" \
    "$EDK2_REPO" \
    "$EDK2_PLATFORMS_REPO" \
    "$LIMINE_REPO"
do
    printf '%s: ' "$(basename "$repo")"
    git -C "$repo" rev-parse --short HEAD
done

# --- 6. BUILD EDK2 ---

echo "=== [1/2] Compiling EDK2 for Exynos 7884/7885 ==="

EDK2_EXYNOS_PATCHES_APPLIED=()
restore_edk2_exynos_patches() {
    local index
    for ((index=${#EDK2_EXYNOS_PATCHES_APPLIED[@]} - 1; index >= 0; index--)); do
        git -C "$EDK2_EXYNOS_REPO" apply --reverse "${EDK2_EXYNOS_PATCHES_APPLIED[$index]}" || {
            echo "ERROR: Failed to restore Exynos EDK2 source after build." >&2
            return 1
        }
    done
}

trap 'restore_edk2_exynos_patches' EXIT

for patch in "${EDK2_EXYNOS_PATCHES[@]}"; do
    if git -C "$EDK2_EXYNOS_REPO" apply --reverse --check "$patch" >/dev/null 2>&1; then
        continue
    fi

    git -C "$EDK2_EXYNOS_REPO" apply --check "$patch" || {
        echo "ERROR: Exynos EDK2 patch does not apply cleanly: $patch"
        exit 1
    }
    git -C "$EDK2_EXYNOS_REPO" apply "$patch" || {
        echo "ERROR: Failed to apply Exynos EDK2 patch: $patch"
        exit 1
    }
    EDK2_EXYNOS_PATCHES_APPLIED+=("$patch")
done

pushd "$EDK2_EXYNOS_REPO" >/dev/null

if [[ -f "./build.sh" ]]; then

    echo "Using Exynos build wrapper."

    if [[ -f "./firstrun.sh" ]]; then
        ./firstrun.sh
    fi

    ./build.sh

else

    echo "Using upstream EDK2 build system."

    # Build EDK2 BaseTools.
    make -C "$EDK2_REPO/BaseTools" -j"$(nproc)"

    # Configure EDK2 environment.
    export WORKSPACE="$EDK2_EXYNOS_REPO"
    export PACKAGES_PATH="$EDK2_REPO:$EDK2_PLATFORMS_REPO:$EDK2_EXYNOS_REPO:$ROOT_DIR"
    export EDK_TOOLS_PATH="$EDK2_REPO/BaseTools"

    source "$EDK2_REPO/edksetup.sh"

    # Compile firmware.
    build \
        -a AARCH64 \
        -t GCC5 \
        -p Exynos7885Pkg/Exynos7885Pkg.dsc \
        -b RELEASE

fi

popd >/dev/null

restore_edk2_exynos_patches
EDK2_EXYNOS_PATCHES_APPLIED=()
trap - EXIT

FD_PATH="$(find "$EDK2_EXYNOS_REPO" -type f -name '*UEFI.fd' -print -quit)"

if [[ -z "$FD_PATH" ]]; then
    echo "ERROR: No UEFI.fd artifact found!"
    exit 1
fi

cp "$FD_PATH" "$STAGING_DIR/UEFI.fd"

echo "EDK2 firmware staged successfully."


echo "=== [2/2] Compiling Limine ARM64 UEFI Bootloader ==="

LIMINE_PATCHES_APPLIED=()
restore_limine_patches() {
    local index
    for ((index=${#LIMINE_PATCHES_APPLIED[@]} - 1; index >= 0; index--)); do
        git -C "$LIMINE_REPO" apply --reverse "${LIMINE_PATCHES_APPLIED[$index]}" || {
            echo "ERROR: Failed to restore Limine source after build." >&2
            return 1
        }
    done
}

trap 'restore_limine_patches' EXIT

for patch in "${LIMINE_PATCHES[@]}"; do
    if git -C "$LIMINE_REPO" apply --reverse --check "$patch" >/dev/null 2>&1; then
        continue
    fi

    git -C "$LIMINE_REPO" apply --check "$patch" || {
        echo "ERROR: Limine patch does not apply cleanly: $patch"
        exit 1
    }
    git -C "$LIMINE_REPO" apply "$patch" || {
        echo "ERROR: Failed to apply Limine patch: $patch"
        exit 1
    }
    LIMINE_PATCHES_APPLIED+=("$patch")
done

pushd "$LIMINE_REPO" >/dev/null

./bootstrap

./configure --enable-uefi-aarch64

make -j"$(nproc)"

if [[ ! -f "bin/BOOTAA64.EFI" ]]; then
    echo "ERROR: Limine ARM64 EFI binary not found!"
    exit 1
fi

cp bin/BOOTAA64.EFI "$STAGING_DIR/BOOTAA64.EFI"

popd >/dev/null

if ((${#LIMINE_PATCHES_APPLIED[@]} > 0)); then
    restore_limine_patches
    LIMINE_PATCHES_APPLIED=()
    trap - EXIT
fi


echo
echo "=========================================="
echo "Environment preparation complete!"
echo "=========================================="

echo "Staged artifacts:"
ls -lh "$STAGING_DIR"
