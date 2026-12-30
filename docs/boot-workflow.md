# Boot workflow

## Intended chain

The intended design transfers control through several distinct layers:

```text
Device boot ROM / existing Android boot mechanism
        ↓
Android boot image containing the EDK2 firmware payload
        ↓
EDK2 UEFI for the Exynos platform
        ↓
Limine ARM64 EFI application on a FAT filesystem
        ↓
Cosmos ARM64 kernel
```

This is the design implied by `prep-env.sh`, `Build-bootable-image-sm-a105fs.sh`, and the Limine configuration. The checked-in files do not yet form a consistent, verified chain.

## What each layer does

1. **Android boot image:** the packaging script replaces the unpacked image's kernel payload with BootShim, the EDK2 firmware, and the appended FAT volume. It preserves the stock ramdisk and other boot-image components.
2. **EDK2 firmware:** `prep-env.sh` and the Exynos build wrapper build the AArch64 firmware. The image packer rebuilds BootShim's image-size field so it covers the firmware plus the appended FAT volume.
3. **EFI filesystem and Limine:** a FAT filesystem contains `EFI/BOOT/BOOTAA64.EFI`, a Limine configuration at the filesystem root, and the kernel payload. EDK2 exposes the appended volume as a RAM disk and directly attempts to launch the AArch64 fallback application from it during the same boot. If the attempt returns, firmware logs its status. The ARM64 kernel carries an explicit Limine base revision 6 request; the AArch64 bootloader rejects the implicit revision 0. A tracked Limine patch temporarily adds identity mappings for usable AArch64 RAM because the Cosmos page allocator still dereferences physical addresses as pointers. Another Limine patch enables EL1 access to the GICv3 system-register interface before an EL2-to-EL1 handoff.
4. **Kernel load and handoff:** Limine reads `limine.conf` and loads `/boot/Tinos_mobile.kernel.elf` using `boot():/` as the filesystem root. The diagnostic Limine build prints `BOOTDBG` checkpoints after opening the ELF, after loading it, and immediately before the EL1 or EL2 transfer. If the last visible line is the handoff checkpoint, Limine reached the transfer call; that does not prove the kernel entry instruction executed.

## Current packaging behavior

The packaging script stages the Limine EFI application, Cosmos kernel, and Limine config under `build_artifacts/cosmos-payload/`, then copies them into a 16 MiB FAT image at `EFI/BOOT/BOOTAA64.EFI`, `boot/Tinos_mobile.kernel.elf`, and `limine.conf`. The Limine config uses `timeout: 0` to boot the default entry immediately without a keyboard or menu selection. Run `prep-env.sh` after changing the Limine patches so `staging/BOOTAA64.EFI` is rebuilt. The script appends the FAT image after the 2 MiB EDK2 firmware image and rebuilds the BootShim header with the combined payload size. The EDK2 platform registers the appended bytes as a RAM disk before boot option discovery, then calls the UEFI boot manager to start Limine. Its source changes are stored in `patches/edk2-exynos7885/001-embedded-cosmos-boot.patch`, `002-gicv2-acpi-madt.patch`, `003-s2mpu08-rtc.patch`, and `004-direct-cosmos-handoff.patch`; the packaging script temporarily applies the relevant patches while building EDK2 and restores the external submodule afterward. Patch 002 corrects the ACPI MADT to describe the Exynos platform's memory-mapped GICv2 instead of an unavailable GICv3 redistributor. The staged directory is also included in the generated Odin TAR and TWRP ZIP for inspection.

The generated Android `boot.img` still contains the EDK2 payload as its kernel and preserves the stock ramdisk. The FAT volume is part of the EDK2 payload loaded from that image, not a separate Android partition. This boot chain has not yet been verified on the target device.

## Handoff diagnostics

Limine emits three `BOOTDBG` checkpoints on the framebuffer: kernel file opened, kernel image loaded with its entry address, and immediately before transfer to EL1 or EL2. They distinguish file access and ELF loading from the final handoff attempt. There is no post-transfer marker in Limine because control has left the bootloader; confirming that Cosmos executes its first instruction requires a kernel-side marker or a temporary entry trampoline.

The kernel itself remains an early bring-up milestone, not a complete mobile operating system.
