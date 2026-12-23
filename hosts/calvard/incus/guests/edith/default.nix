{
  pkgs,
  config,
  lib,
  modulesPath,
  ...
}: let
  net = pkgs.mmell.lib.data.network;
  inherit (net.forHost "edith") host zone;
in {
  imports = [
    ./sops.nix
    (import ../../../../../profiles/disko/incus-vm.nix {})
  ];

  incus-guest = {
    profile = "dev";
    inherit ((import ../../../carriers.nix).edith) parent nictype;
    limits.memory = "16GB";
    limits.disk = "100GB";
  };

  nix.settings = {
    experimental-features = ["nix-command" "flakes" "auto-allocate-uids" "cgroups"];
    auto-allocate-uids = true;
    extra-system-features = ["nixos-test" "kvm" "uid-range"];
  };

  zramSwap = {
    enable = true;
    algorithm = "zstd";
    memoryPercent = 50;
  };

  networking.hostName = "edith";
  networking.useNetworkd = true;
  networking.useDHCP = false;

  # Static network configuration (VLAN 21 / lab, hostId 42)
  systemd.network.enable = true;
  services.resolved.enable = true;
  systemd.network.networks."50-enp5s0" = {
    matchConfig.Name = "enp5s0";
    networkConfig = {
      DHCP = "no";
      IPv6AcceptRA = true;
      IPv6PrivacyExtensions = "yes";
    };
    address = [host.cidr4 host.cidr6];
    routes = [
      {Gateway = zone.gateway4;}
      {
        Destination = "fdc6:55f2:0a5e::/48";
        Gateway = zone.gateway6;
      }
    ];
    dns = [zone.gateway4 zone.gateway6];
  };

  environment.systemPackages = with pkgs; [
    home-manager
    git
    vim
    curl
    wget
    tsshd
  ];

  nix.settings = {
    allowed-users = ["@wheel"];
    trusted-users = ["root" "@wheel"];
  };

  time.timeZone = "UTC";

  users.users.mutantmell = {
    isNormalUser = true;
    extraGroups = ["wheel" "systemd-journal"];
    uid = 1000;
  };
  common.openssh = {
    enable = true;
    users = ["mutantmell" "root"];
    keys = ["home" "deploy" "calvard" "ios" "tablet"];
    allowPassword = true;
    principals = {
      root = ["admin"];
      mutantmell = ["admin"];
    };
  };

  # Session-resilient SSH alternative (survives sleep, WiFi drops)
  services.eternal-terminal = {
    enable = true;
    port = 2022;
  };
  networking.firewall.allowedTCPPorts = [2022];
  # tssh/tsshd UDP mode: after the initial SSH login, tssh starts a per-session
  # tsshd that randomly chooses an available UDP port in this default range.
  # Router-side policy still has to allow the same range to edith.
  networking.firewall.allowedUDPPortRanges = [
    {
      from = 61001;
      to = 61999;
    }
  ];

  common.internal-pki.enable = true;

  node-exporter-client.enable = true;

  system.stateVersion = "25.11";
}
