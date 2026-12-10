#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
COSMOS_COMMIT="2339e09e4f076e8bc49c696097a95e7075dfe887"
COSMOS_SOURCE_DIR="${COSMOS_SOURCE_DIR:-$ROOT_DIR/build_artifacts/cosmos-source-3.0.100}"
COSMOS_PATCH="$ROOT_DIR/patches/Cosmos/001-arm64-exception-registers.patch"
COSMOS_PROJECT="$COSMOS_SOURCE_DIR/src/Cosmos.Kernel.Core.ARM64/Cosmos.Kernel.Core.ARM64.csproj"
COSMOS_CORE_DLL="$COSMOS_SOURCE_DIR/artifacts/bin/Cosmos.Kernel.Core.ARM64/release/Cosmos.Kernel.Core.ARM64.dll"
NUGET_PACKAGES_DIR="${NUGET_PACKAGES:-$HOME/.nuget/packages}"
NUGET_CORE_DLL="$NUGET_PACKAGES_DIR/cosmos.kernel.core.arm64/3.0.100/lib/net10.0/Cosmos.Kernel.Core.ARM64.dll"
DIAGNOSTIC_DIR="${DIAGNOSTIC_DIR:-$ROOT_DIR/build_artifacts/cosmos-diagnostic}"
KERNEL_DIR="$DIAGNOSTIC_DIR/kernel"
KERNEL_ELF="$ROOT_DIR/Tinos_mobile.kernel/output-arm64/Tinos_mobile.kernel.elf"
KERNEL_BACKUP=""
KERNEL_BUILD_STARTED=0
KERNEL_HAD_OUTPUT=0

fail() {
    echo "ERROR: $*" >&2
    exit 1
}

for cmd in cosmos dotnet git cp cmp strings grep sha256sum unzip; do
    command -v "$cmd" >/dev/null 2>&1 || fail "Missing dependency: $cmd"
done

contains_string() {
    strings "$1" | grep -F "$2" >/dev/null
}

[[ -f "$COSMOS_PATCH" ]] || fail "Missing Cosmos patch: $COSMOS_PATCH"
mkdir -p "$(dirname "$COSMOS_SOURCE_DIR")" "$KERNEL_DIR"

if [[ ! -f "$COSMOS_SOURCE_DIR/.git" && ! -d "$COSMOS_SOURCE_DIR/.git" ]]; then
    [[ ! -e "$COSMOS_SOURCE_DIR" ]] ||
        fail "Cosmos source path exists but is not a Git checkout: $COSMOS_SOURCE_DIR"
    git clone --filter=blob:none --no-checkout \
        https://github.com/CosmosOS/Cosmos.git "$COSMOS_SOURCE_DIR"
    git -C "$COSMOS_SOURCE_DIR" fetch --depth 1 origin "$COSMOS_COMMIT"
    git -C "$COSMOS_SOURCE_DIR" checkout --detach FETCH_HEAD
fi

[[ "$(git -C "$COSMOS_SOURCE_DIR" rev-parse HEAD)" == "$COSMOS_COMMIT" ]] ||
    fail "Cosmos source must be pinned at $COSMOS_COMMIT"

[[ -f "$COSMOS_SOURCE_DIR/dotnet/runtime/src/coreclr/nativeaot/Common/src/Internal/Runtime/MethodTable.cs" ]] ||
    git -C "$COSMOS_SOURCE_DIR" submodule update --init --depth 1 dotnet/runtime

if [[ -n "$(git -C "$COSMOS_SOURCE_DIR" status --porcelain --untracked-files=normal)" ]]; then
    fail "Cosmos source checkout has local changes; use a clean checkout"
fi

PATCH_APPLIED=0
CACHE_PATCHED=0
CACHE_BACKUP=""

restore_cache() {
    if [[ "$CACHE_PATCHED" == "1" ]]; then
        cp "$CACHE_BACKUP" "$NUGET_CORE_DLL"
        rm -f "$CACHE_BACKUP"
        CACHE_PATCHED=0
    fi
}

restore_kernel_output() {
    if [[ "$KERNEL_BUILD_STARTED" == "1" ]]; then
        if [[ "$KERNEL_HAD_OUTPUT" == "1" ]]; then
            cp "$KERNEL_BACKUP" "$KERNEL_ELF"
        else
            rm -f "$KERNEL_ELF"
        fi
        KERNEL_BUILD_STARTED=0
    fi
    if [[ -n "$KERNEL_BACKUP" ]]; then
        rm -f "$KERNEL_BACKUP"
        KERNEL_BACKUP=""
    fi
}

cleanup() {
    restore_cache
    restore_kernel_output
    if [[ "$PATCH_APPLIED" == "1" ]]; then
        git -C "$COSMOS_SOURCE_DIR" apply --reverse "$COSMOS_PATCH"
    fi
}

trap cleanup EXIT

git -C "$COSMOS_SOURCE_DIR" apply --check "$COSMOS_PATCH" ||
    fail "Cosmos patch does not apply cleanly"
git -C "$COSMOS_SOURCE_DIR" apply "$COSMOS_PATCH"
PATCH_APPLIED=1

dotnet build "$COSMOS_PROJECT" -c Release \
    -p:VersionPrefix=3.0.100 \
    -p:CosmosArch=arm64

[[ -f "$COSMOS_CORE_DLL" ]] || fail "Patched Cosmos ARM64 assembly was not built"
[[ -f "$NUGET_CORE_DLL" ]] || fail "Cached Cosmos ARM64 assembly not found: $NUGET_CORE_DLL"

CACHE_BACKUP="$(mktemp /tmp/tinos-cosmos-core.XXXXXX)"
cp "$NUGET_CORE_DLL" "$CACHE_BACKUP"
cp "$COSMOS_CORE_DLL" "$NUGET_CORE_DLL"
CACHE_PATCHED=1

if [[ -f "$KERNEL_ELF" ]]; then
    KERNEL_BACKUP="$(mktemp /tmp/tinos-kernel.XXXXXX)"
    cp "$KERNEL_ELF" "$KERNEL_BACKUP"
    KERNEL_HAD_OUTPUT=1
fi
KERNEL_BUILD_STARTED=1

cosmos build \
    --project "$ROOT_DIR/Tinos_mobile.kernel/Tinos_mobile.kernel.csproj" \
    -c Release \
    -a arm64

[[ -f "$KERNEL_ELF" ]] || fail "Diagnostic Cosmos kernel was not built"
contains_string "$KERNEL_ELF" "__Str__INT__ELR_EL1" ||
    fail "Kernel is missing ELR exception diagnostics"

cp "$KERNEL_ELF" "$KERNEL_DIR/Tinos_mobile.kernel.elf"
restore_cache
restore_kernel_output

git -C "$COSMOS_SOURCE_DIR" apply --reverse "$COSMOS_PATCH"
PATCH_APPLIED=0

COSMOS_OUT="$KERNEL_DIR" \
BUILD_DIR="$DIAGNOSTIC_DIR" \
BUILD_COSMOS=0 \
BUILD_EDK2=0 \
    "$ROOT_DIR/Build-bootable-image-sm-a105fs.sh"

contains_string "$DIAGNOSTIC_DIR/uefi_boot.img" "__Str__INT__ELR_EL1" ||
    fail "Packaged boot image is missing ELR exception diagnostics"
unzip -p "$DIAGNOSTIC_DIR/tinos-mobile-twrp.zip" \
    cosmos-payload/boot/Tinos_mobile.kernel.elf |
    strings |
grep -F "__Str__INT__ELR_EL1" >/dev/null ||
    fail "TWRP ZIP payload is missing ELR exception diagnostics"

echo
echo "Diagnostic boot image:"
sha256sum "$DIAGNOSTIC_DIR/uefi_boot.img"
echo "Diagnostic TWRP ZIP:"
sha256sum "$DIAGNOSTIC_DIR/tinos-mobile-twrp.zip"
