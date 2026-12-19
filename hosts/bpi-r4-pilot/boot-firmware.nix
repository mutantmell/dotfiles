{pkgs}: let
  # The MT7988 SD BootROM needs MediaTek's DDR initialization in BL2.
  trustedFirmware =
    (pkgs.buildArmTrustedFirmware {
      platform = "mt7988";
      extraMakeFlags = [
        "USE_MKIMAGE=1"
        "DRAM_USE_COMB=1"
        "DDR4_4BG_MODE=1"
        "BOOT_DEVICE=sdmmc"
        "bl2"
        "bl31"
      ];
      filesToInstall = ["build/mt7988/release/bl2.img" "build/mt7988/release/bl31.bin"];
    }).overrideAttrs (old: {
      version = "2.10.0-mtk";
      src = pkgs.fetchFromGitHub {
        owner = "mtk-openwrt";
        repo = "arm-trusted-firmware";
        rev = "bacca82a8cac369470df052a9d801a0ceb9b74ca";
        hash = "sha256-n5D3styntdoKpVH+vpAfDkCciRJjCZf9ivrI9eEdyqw=";
      };
      nativeBuildInputs = old.nativeBuildInputs ++ [pkgs.buildPackages.dtc pkgs.buildPackages.ubootTools];
      # This older MediaTek TF-A invokes the linker directly.
      makeFlags =
        pkgs.lib.filter (flag: !(pkgs.lib.hasPrefix "LD=" flag)) old.makeFlags
        ++ ["LD=${pkgs.stdenv.cc.bintools}/bin/${pkgs.stdenv.cc.targetPrefix}ld"];
    });
  uboot =
    (pkgs.buildUBoot {
      defconfig = "mt7988_sd_rfb_defconfig";
      extraMeta.platforms = ["aarch64-linux"];
      extraConfig = ''
        CONFIG_BOOTSTD_DEFAULTS=y
        CONFIG_BOOTSTD_FULL=y
        CONFIG_CMD_BOOTFLOW_FULL=y
        CONFIG_BOOTMETH_EXTLINUX=y
        CONFIG_USE_BOOTCOMMAND=y
        CONFIG_BOOTCOMMAND="bootflow scan -lb"
        CONFIG_CMD_EXT4=y
        CONFIG_ENV_IS_NOWHERE=y
        CONFIG_ENV_SOURCE_FILE="bpi-r4-pilot"
        CONFIG_SYS_BOOTM_LEN=0x6000000
      '';
      filesToInstall = ["u-boot.bin"];
    }).overrideAttrs (old: {
      postPatch =
        old.postPatch
        + ''
          cp ${pkgs.writeText "bpi-r4-pilot.env" ''
            fdt_addr_r=0x87800000
            kernel_addr_r=0x46000000
            ramdisk_addr_r=0x50000000
          ''} board/mediatek/mt7988/bpi-r4-pilot.env
        '';
    });
in
  pkgs.runCommand "bpi-r4-sd-boot-firmware" {
    nativeBuildInputs = [pkgs.buildPackages.armTrustedFirmwareTools];
  } ''
    mkdir "$out"
    cp "${trustedFirmware}/bl2.img" "$out/bl2.img"
    fiptool create --soc-fw "${trustedFirmware}/bl31.bin" --nt-fw "${uboot}/u-boot.bin" "$out/fip.bin"
  ''
