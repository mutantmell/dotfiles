{
  pkgs,
  config,
  lib,
  ...
}: {
  nix.settings.experimental-features = ["nix-command" "flakes"];
  imports = [
    ./hardware-configuration.nix
    (import ../../profiles/disko/btrfs.nix {
      disk = "/dev/sda";
      inherit lib;
    })
    ./sops.nix
    ./microvm
    ./k3s
  ];

  # The previous chart writer must not reappear through automatic fallback.
  # Revisit the limit once compatible Flux-owned generations accumulate.
  boot.loader.systemd-boot = {
    enable = true;
    configurationLimit = 1;
    bootCounting.enable = false;
  };
  boot.loader.efi.canTouchEfiVariables = true;

  common.impermanence.enable = true;
  common.btrfs.enable = true;
  common.btrfs.keyfileUnlock.enable = true;
  common.btrfs.impermanence.enable = true;

  # Nested virtualization: surfaces /dev/kvm inside guest VMs. Load-bearing for
  # the KubeVirt dev-machine substrate (k3s/kubevirt.nix) — the dev VM runs the
  # flake's nixosTest suite nested, on real KVM. Do not drop without retiring
  # that path.
  boot.extraModprobeConfig = "options kvm_intel nested=1";

  nix.settings.auto-optimise-store = true;
  programs.nh = {
    enable = true;
    clean = {
      enable = true;
      dates = "weekly";
      # Keep the newest two generations per profile and leave other GC roots alone.
      extraArgs = "--keep 2 --no-gcroots";
    };
  };

  services.journald.settings.Journal = {
    SystemMaxUse = "100M";
    MaxFileSec = "7day";
  };

  environment.systemPackages = [
    pkgs.git
  ];
  security.polkit.enable = true;

  networking = {
    hostName = "erebonia";
    useNetworkd = true;
    dhcpcd.enable = false;
  };

  common.internal-pki.enable = true;

  fluent-bit-agent.enable = true;
  node-exporter-client.enable = true;

  i18n.defaultLocale = "en_US.UTF-8";

  # NFS media share from liberl (NAS) — read-write
  fileSystems."/mnt/media" = {
    device = "liberl.internal:/export/rw/media";
    fsType = "nfs";
    options = [
      "nfsvers=4.2"
      "hard"
      "noatime"
      "rsize=1048576"
      "wsize=1048576"
      "timeo=600"
      "retrans=2"
      "nofail"
      "_netdev"
      "x-systemd.automount"
      "noauto"
      "x-systemd.idle-timeout=0"
    ];
  };

  users.mutableUsers = false;

  common.openssh = {
    enable = true;
    users = ["root"];
    keys = ["deploy" "home" "edith"];
  };

  home-manager.users.root = {
    home.stateVersion = "25.11";
    programs.git = {
      enable = true;
      settings = {
        user.name = "mutantmell";
        user.email = "malaguy@gmail.com";
        core.sshCommand = "ssh -i /etc/ssh/ssh_host_ed25519_key";
      };
    };
  };

  # Weekly auto-upgrade: update flake.lock, commit+push, then nixos-rebuild switch.
  system.autoUpgrade = {
    enable = false;
    flake = "/etc/nixos";
    dates = "Sun *-*-* 04:00:00";
    allowReboot = true;
  };

  # Update flake.lock before nixos-upgrade runs, and push the result.
  systemd.services.nixos-upgrade-flake-update = {
    description = "Update flake.lock for auto-upgrade";
    serviceConfig = {
      Type = "oneshot";
      WorkingDirectory = "/etc/nixos";
    };
    path = [pkgs.git pkgs.nix pkgs.openssh];
    script = ''
      nix flake update --commit-lock-file
      git push
    '';
  };
  systemd.services.nixos-upgrade = {
    wants = ["nixos-upgrade-flake-update.service"];
    after = ["nixos-upgrade-flake-update.service"];
  };

  system.stateVersion = "25.11";
}
