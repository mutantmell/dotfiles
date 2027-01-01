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
    };
  };
  dtbName = "mt7988a-bananapi-bpi-r4-sd";
in {
  imports = [./network.nix ./sd-image.nix];

  environment.systemPackages = with pkgs; [batctl iw pciutils wpa_supplicant];

  networking.hostName = "bpi-r4-pilot";
  common.openssh.enable = true;
  # Omit the installer hardware probe from the preconfigured image.
  system.tools.nixos-generate-config.enable = false;
  boot = {
    kernelPackages = pkgs.linuxPackagesFor kernel;
    kernelParams = ["console=ttyS0,115200n8" "clk_ignore_unused"];
    kernelModules = ["batman-adv" "mt7996e"];
    initrd.availableKernelModules = ["mtk-sd"];
    loader.grub.enable = false;
    loader.timeout = 5;
    loader.generic-extlinux-compatible = {
      enable = true;
      configurationLimit = 4;
    };
  };

  hardware.enableRedistributableFirmware = true;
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
