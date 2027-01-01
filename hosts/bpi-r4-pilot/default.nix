{
  lib,
  pkgs,
  ...
}: let
  kernelSource = pkgs.fetchgit {
    url = "https://github.com/K900/linux";
    rev = "06ba162384dac5ff7ff08f2cd62457eb32178304";
    hash = "sha256-VpgRghv8gA4jRxaetpRPz5ZcdYNdeGD8wR/gW6HN7RI=";
  };
  kernel = pkgs.buildLinux {
    pname = "linux-bpi-r4";
    version = "7.4.0";
    modDirVersion = "7.4.0";
    src = kernelSource;
    structuredExtraConfig = with lib.kernel; {
      BATMAN_ADV = module;
      # Keep BTF while limiting the space needed for cross-build intermediates.
      DEBUG_INFO_COMPRESSED_ZLIB = yes;
      MAC80211_MESH = yes;
      MMC_MTK = module;
      MT7996E = module;
      # Experimental workaround for reported MT7996 lockups.
      NL80211_TESTMODE = yes;
    };
  };
  mt76Source = pkgs.fetchFromGitHub {
    owner = "mediatek";
    repo = "softmac_mt76";
    rev = "00bdb343c495d65b57e287e8fc1bc565aaaa55a7";
    hash = "sha256-MEijJNlpWrO6mFFg5YHmuivWoAdjN5kxylDzMzYDHZc=";
  };
  mt7996Firmware = pkgs.runCommand "mt7996-firmware" {} ''
    mkdir -p "$out/lib/firmware/mediatek"
    cp -r "${mt76Source}/firmware/mt7996" "$out/lib/firmware/mediatek/"
  '';
  dtbName = "mt7988a-bananapi-bpi-r4-sd";
in {
  imports = [./network.nix ./sd-image.nix];

  environment.systemPackages = with pkgs; [batctl iw pciutils wpa_supplicant];

  networking.hostName = "bpi-r4-pilot";
  common.openssh.enable = true;
  # Keep networkd's PhysicalDevice names stable across PCI probe orders.
  # Apply these on wired boots too, before activating a wireless generation.
  services.udev.extraRules = ''
    ACTION=="add", SUBSYSTEM=="ieee80211", DRIVERS=="mt7996e", RUN+="${pkgs.iw}/bin/iw phy %k set name r4-be14"
    ACTION=="add", SUBSYSTEM=="ieee80211", DRIVERS=="mt7915e", RUN+="${pkgs.iw}/bin/iw phy %k set name r4-asiarf"
  '';
  # Omit the installer hardware probe from the preconfigured image.
  system.tools.nixos-generate-config.enable = false;
  boot = {
    kernelPackages = pkgs.linuxPackagesFor kernel;
    consoleLogLevel = 7;
    kernelParams = [
      "console=ttyS0,115200n8"
      "clk_ignore_unused"
      "cma=256M"
      "mt7996e.wed_enable=1"
      # The current WED driver cannot attach to CN18 (PCI domain 2).
      "mt7915e.wed_enable=0"
    ];
    kernelModules = ["batman-adv" "mt7996e" "mt7915e"];
    initrd = {
      availableKernelModules = ["mtk-sd"];
      kernelModules = ["mmc_block" "pcie-mediatek-gen3" "nvme"];
    };
    # Bring up the Ethernet driver before SFP probing and WED attachment.
    extraModprobeConfig = ''
      softdep sfp pre: pcs_mtk_usxgmii pcs_mtk_lynxi mtk_eth
      softdep mt7996e pre: mtk_eth
    '';

    loader.grub.enable = false;
    loader.timeout = 5;
    loader.generic-extlinux-compatible = {
      enable = true;
      configurationLimit = 4;
    };
  };

  # Load the board's reserved RAM crash log before systemd checks pstore.
  systemd.services.systemd-pstore = {
    after = ["modprobe@ramoops.service"];
    wants = ["modprobe@ramoops.service"];
  };

  hardware.enableRedistributableFirmware = true;
  hardware.firmware = [(lib.hiPrio mt7996Firmware)];
  hardware.wirelessRegulatoryDatabase = true;
  hardware.deviceTree = {
    enable = true;
    name = "mediatek/${dtbName}.dtb";
    filter = "${dtbName}.dtb";
  };

  users.mutableUsers = false;
  # Provision the optional console password hash offline.
  users.users.root.hashedPasswordFile = "/persist/secrets/root-password";
  system.stateVersion = "26.05";
}
