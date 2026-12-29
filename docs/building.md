# Detailed build guide

## Scope and host

The checked-in build helpers target Linux. `prep-env.sh` prepares the EDK2 firmware and Limine ARM64 EFI loader. `Build-bootable-image-sm-a105fs.sh` builds a self-contained boot image for the Samsung SM-A105FN, but the complete chain still requires validation on the target device.

The Exynos submodule README says its firmware build was tested on Ubuntu 24.04. The repository does not pin a Linux container or a complete host package manifest. Expect to install the usual EDK2 build dependencies (compiler, `make`, `uuid-dev`, `iasl`, `nasm`, and Python) as well as the tools listed in the scripts. The environment script explicitly checks for `aarch64-linux-gnu-gcc`; the image packer invokes `cosmos`, `mkfs.vfat`, `truncate`, `mmd`, `mcopy`, `mkbootimg`, and `tar`.

## 1. Get the sources

```sh
git clone --recurse-submodules <repository-url>
cd Tinos-mobile
```

For an existing checkout:

```sh
git submodule update --init --recursive
```

The firmware and bootloader sources are submodules. `prep-env.sh` also synchronizes and updates them to the revisions recorded by this repository.

## 2. Prepare EDK2 and Limine

From the repository root:

```sh
./prep-env.sh
```

The script builds EDK2 for AArch64 using the Exynos project wrapper when present; otherwise it uses the upstream EDK2 build command and the `Exynos7885Pkg` description. It searches the Exynos source tree for a `*UEFI.fd` image and copies the first match to `staging/UEFI.fd`.

It then temporarily applies `patches/Limine/001-cosmos-aarch64-identity-map.patch` and `patches/Limine/002-arm64-el1-gic-sre.patch` while building Limine, and restores the Limine submodule afterward. The identity-map compatibility patch keeps identity mappings for usable AArch64 memory because the current Cosmos page allocator writes to physical addresses directly, despite Limine base revision 6 no longer guaranteeing identity mappings. The GIC patch enables and verifies EL1 access to the GICv3 system registers before Limine hands off from EL2 to EL1. It copies `bin/BOOTAA64.EFI` to `staging/BOOTAA64.EFI`.

Generated files under `staging/` are ignored by Git. The script verifies that a firmware image and EFI binary are found, but it does not run either artifact on hardware or validate the complete boot chain.

## 3. Build the Cosmos kernel

The kernel project is `Tinos_mobile.kernel/Tinos_mobile.kernel.csproj`; the solution is `Tinos-mobile.slnx`. The kernel project uses `Cosmos.Sdk/3.0.100`, targets `net10.0`, and references the supporting project folders. Its ARM64 build includes Limine base revision 6, which is required by the AArch64 Limine bootloader. The image script expects the `cosmos` command to be installed and calls:

```sh
cosmos build --project ./Tinos_mobile.kernel/Tinos_mobile.kernel.csproj -c Release
```

The image script expects the result at `Tinos_mobile.kernel/output-arm64/Tinos_mobile.kernel.elf`. Confirm the actual output for your Cosmos SDK version. The Limine config loads `/boot/Tinos_mobile.kernel.elf`.

The kernel entry point currently writes `TEST` in `BeforeRun()` and has an empty `Run()` method. This is a bring-up skeleton, not a complete mobile operating system.

## 4. Package a device boot image (work in progress)

The packaging helper is `Build-bootable-image-sm-a105fs.sh`. It builds the Cosmos kernel and Exynos EDK2 firmware, creates a 16 MiB FAT volume with Limine at `EFI/BOOT/BOOTAA64.EFI`, the kernel at `boot/Tinos_mobile.kernel.elf`, and `limine.conf` at the volume root. It appends the volume after the 2 MiB firmware and rebuilds the BootShim header to cover both. The EDK2 platform reserves that memory, registers the appended volume as a RAM disk, and sets Limine as the next boot option. EDK2 source changes are kept in `patches/edk2/` and `patches/edk2-exynos7885/`; the Exynos patches configure boot behavior and describe the platform's memory-mapped interrupt controller as GICv2. Both `Build-bootable-image-sm-a105fs.sh` and `prep-env.sh` apply the relevant patches temporarily for the EDK2 build, then restore the submodule worktrees. When `Limine/bin/BOOTAA64.EFI` exists, the helper rejects a stale staged loader that differs from it; rerun `./prep-env.sh` to refresh staging. The stock Android ramdisk remains in place. The Odin `.tar` and TWRP `.zip` also include the staged `cosmos-payload/` directory for inspection.

The identity-map patch is a compatibility workaround; the cleaner long-term fix is for Cosmos's allocator to use Limine's HHDM. The EDK2 firmware path, Android boot image parameters, DTB handoff, appended RAM-disk address, and device-specific boot offsets still require validation before use on hardware. The TWRP installer flashes only `boot.img`; the payload directory in the ZIP is for inspection and is not separately installed.

## Optional ARM64 exception diagnostics

`patches/Cosmos/001-arm64-exception-registers.patch` targets Cosmos 3.0.100 source commit `2339e09e4f076e8bc49c696097a95e7075dfe887`. It adds `ELR_EL1` and `SPSR_EL1` to fatal exception output and prints `FAR_EL1` only for instruction/data aborts. The kernel normally consumes the prebuilt NuGet package, so a regular kernel build does not apply this patch. Build the patched `Cosmos.Kernel.Core.ARM64` project with `-p:CosmosArch=arm64 -p:VersionPrefix=3.0.100`, use its assembly in the kernel build, then package the resulting ELF. This diagnostic patch helps identify a faulting instruction; it does not itself fix the exception.

For a reproducible diagnostic image, run `./Build-cosmos-exception-diagnostic.sh` instead of the standard image builder. It checks out the pinned Cosmos source when needed, applies the patch temporarily, builds the ARM64 core package, temporarily substitutes its DLL in the NuGet cache while building the kernel, restores the cache/source, and writes isolated outputs under `build_artifacts/cosmos-diagnostic/` (override with `DIAGNOSTIC_DIR` to preserve earlier builds). It also verifies the ELR diagnostic strings are present in both the boot image and TWRP ZIP.

Generated artifacts are ignored under `build_artifacts/`.

## Build outputs

| Stage | Expected output | Purpose |
| --- | --- | --- |
| EDK2 | `staging/UEFI.fd` | Exynos UEFI firmware payload |
| Limine | `staging/BOOTAA64.EFI` | ARM64 UEFI bootloader |
| Cosmos | `Tinos_mobile.kernel/output-arm64/Tinos_mobile.kernel.elf` | Kernel payload (verify SDK output name) |
| Embedded FAT | `build_artifacts/cosmos-payload.fat` | Limine EFI loader, config, and Cosmos kernel |
| Image packaging | `build_artifacts/uefi_boot.img`, `build_artifacts/uefi_boot.tar`, `build_artifacts/tinos-mobile-twrp.zip` | Android boot image with embedded FAT payload and archives |

## Troubleshooting

- **Cross compiler not found:** install/configure `aarch64-linux-gnu-gcc` so it is available in `PATH`.
- **Submodule missing:** initialize submodules from the repository root with `git submodule update --init --recursive`.
- **EDK2 build fails:** check host dependencies and review the Exynos submodule's build notes; the helper supports both its wrapper and a fallback upstream build route.
- **Firmware reaches the EFI shell:** confirm the build produced the 16 MiB `cosmos-payload.fat` and rebuilt BootShim with the combined firmware-plus-FAT size. The device still needs testing to confirm its bootloader loads the full payload at the expected address.
- **Boot image is rejected or fails to boot:** verify the target's boot image header format and exact load addresses/offsets. No device-specific validation is encoded in the script.

## Firmware clock

The Exynos platform selects EDK2's `VirtualRealTimeClockLib`; this is a software clock, not the Galaxy A10's PMIC RTC. If `RtcEpochSeconds` is absent, `LibGetTime` starts from the firmware build timestamp and tries to save it as an EFI variable. The platform enables `PcdEmuVariableNvModeEnable`, so EDK2 emulates nonvolatile variables in memory. That does not preserve the epoch across a full power cycle, and the warning can recur on each boot. It is expected on this configuration and does not by itself indicate that firmware startup failed. `patches/edk2/002-virtual-rtc-epoch-diagnostic.patch` clarifies this warning and reports when the EFI variable write fails.

The current fallback can only provide an approximate time since firmware compilation. A durable, correct clock needs either a real Exynos 7884/7885 RTC driver wired into the platform, or a supported handoff that supplies wall-clock time from Android. A persistent EFI variable store also needs a verified flash region and safe write support; enabling nonvolatile variable flags alone cannot make the emulated store persistent. The Galaxy A10 firmware path has not yet been validated against its RTC hardware.

To stage parent-repository changes without attempting to stage dirty files inside submodules, run `./git-add-safe.sh`. It stages all other tracked and untracked changes and leaves submodule gitlinks untouched.
