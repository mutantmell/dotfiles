{
  config,
  pkgs,
  ...
}: let
  inherit (import ../carriers.nix) migrated management;
  inherit (pkgs.lib) mkIf;
  net = pkgs.mmell.lib.data.network;
  inherit (net.forHost "calvard") host zone;
in {
  common.microvm = {
    enable = true;
    guestDir = ./guests;
  };

  # Boot ordering: start ACME-dependent guests after basel (step-ca),
  # and OIDC-dependent guests after messeldam (Authelia).
  # Uses Wants (not Requires) so guests still start if a dependency is
  # down — they'll retry or run degraded rather than refusing to start.
  systemd.services = let
    inherit (pkgs.lib) mkMerge;
    afterBasel = {
      after = ["microvm@basel.service"];
      wants = ["microvm@basel.service"];
    };
    afterMesseldam = {
      after = ["microvm@messeldam.service"];
      wants = ["microvm@messeldam.service"];
    };
    setup = vlan: let
      device = "sys-subsystem-net-devices-enp88s0.${toString vlan}.device";
    in {
      overrideStrategy = "asDropin";
      wants = ["systemd-networkd.service"];
      requires = [device];
      after = ["systemd-networkd.service" device];
    };
  in {
    "microvm@messeldam" = afterBasel;
    "microvm@creil" = afterBasel;
    "microvm@oracion" = afterBasel;
    "microvm-macvtap-interfaces@langport" = setup 100;
    "microvm-macvtap-interfaces@creil" = mkIf (migrated 50) (setup 50);
    "microvm-macvtap-interfaces@oracion" = mkIf (migrated 50) (setup 50);
    "microvm-macvtap-interfaces@basel" = mkIf (migrated 11) (setup 11);
    "microvm-macvtap-interfaces@messeldam" = mkIf (migrated 11) (setup 11);
    "microvm-macvtap-interfaces@tharbad" = mkIf (migrated 11) (setup 11);
    "microvm@langport" = mkMerge [afterBasel afterMesseldam];
    "microvm@tharbad" = mkMerge [afterBasel afterMesseldam];
  };

  environment.systemPackages = [
    (pkgs.writeShellApplication {
      name = "mk-volume-with-ssh-key";
      runtimeInputs = [pkgs.mmell.mk-volume];
      text = ''
        set -euxo pipefail
        if [ "$#" -lt 2 ]; then
          echo "invalid number of args"
          exit 1
        fi;

        NAME="$1"
        SIZE="$2"

        OUTDIR=./"$NAME".volume
        echo "$OUTDIR"
        if [ -d "$OUTDIR" ]; then
          echo "directory already exists"
          exit 2
        fi
        mkdir "$OUTDIR"
        cd "$OUTDIR"

        ssh-keygen -t ed25519 -f ssh_host_ed25519_key -q -N ""
        mkdir -p ./volume/static/ssh
        cp ssh_host_ed25519_key* ./volume/static/ssh/

        ${pkgs.mmell.mk-volume}/bin/mk-volume "$NAME" "$SIZE" "ext4" ./volume
      '';
    })
  ];

  systemd.network = let
    carrier = names: {
      matchConfig.Name = names;
      networkConfig = {
        DHCP = "no";
        LinkLocalAddressing = "no";
        IPv6AcceptRA = false;
      };
    };
  in {
    enable = true;
    # vINFRA (VLAN 11) — messeldam, basel, tharbad
    netdevs."20-br11" = mkIf (! migrated 11) {
      netdevConfig.Kind = "bridge";
      netdevConfig.Name = "br11";
    };
    # vLAB (VLAN 21) — edith
    netdevs."20-br21" = mkIf (! migrated 21) {
      netdevConfig.Kind = "bridge";
      netdevConfig.Name = "br21";
    };
    # vAPP (VLAN 50) — oracion
    netdevs."20-br50" = mkIf (! migrated 50) {
      netdevConfig.Kind = "bridge";
      netdevConfig.Name = "br50";
    };
    netdevs."20-enp88s0.11" = {
      netdevConfig.Kind = "vlan";
      netdevConfig.Name = "enp88s0.11";
      vlanConfig.Id = 11;
    };
    netdevs."20-enp88s0.21" = {
      netdevConfig.Kind = "vlan";
      netdevConfig.Name = "enp88s0.21";
      vlanConfig.Id = 21;
    };
    netdevs."20-enp88s0.50" = {
      netdevConfig.Kind = "vlan";
      netdevConfig.Name = "enp88s0.50";
      vlanConfig.Id = 50;
    };
    netdevs."20-enp88s0.100" = {
      netdevConfig.Kind = "vlan";
      netdevConfig.Name = "enp88s0.100";
      vlanConfig.Id = 100;
    };
    networks."20-enp88s0" = {
      matchConfig.Name = "enp88s0";
      networkConfig.DHCP = "no";
      networkConfig.LinkLocalAddressing = "no";
      vlan = [
        "enp88s0.11"
        "enp88s0.21"
        "enp88s0.50"
        "enp88s0.100"
      ];
    };
    netdevs."20-mgmt11" = mkIf (migrated 11) {
      netdevConfig = {
        Name = "mgmt11";
        Kind = "macvlan";
        MACAddress = "5E:0B:11:1E:00:01";
      };
      macvlanConfig.Mode = "bridge";
    };
    networks."20-parent11" = mkIf (migrated 11) ((carrier ["enp88s0.11"]) // {macvlan = ["mgmt11"];});
    networks."20-vm11-macvtap" = mkIf (migrated 11) (carrier ["vm-11-*"]);
    networks."20-parent21" = mkIf (migrated 21) (carrier ["enp88s0.21"]);
    networks."20-vm50-macvtap" = mkIf (migrated 50) (carrier ["enp88s0.50" "vm-50-*"]);
    networks."20-vm11-bridge" = mkIf (! migrated 11) {
      matchConfig.Name = ["enp88s0.11" "vm-11-*"];
      networkConfig.Bridge = "br11";
      networkConfig.DHCP = "no";
      networkConfig.LinkLocalAddressing = "no";
      networkConfig.IPv6PrivacyExtensions = "kernel";
    };
    networks."20-${management}" = {
      matchConfig.Name = management;
      networkConfig.DHCP = "no";
      networkConfig.IPv6AcceptRA = true;
      networkConfig.IPv6PrivacyExtensions = "yes";
      networkConfig.Address = [host.cidr4 host.cidr6];
      networkConfig.DNS = [zone.gateway4 zone.gateway6];
      networkConfig.Domains = ["internal"];
      networkConfig.MulticastDNS = true;
      routes = [
        {Gateway = zone.gateway4;}
        {
          Destination = "fdc6:55f2:0a5e::/48";
          Gateway = zone.gateway6;
        }
      ];
    };
    networks."20-vm21-bridge" = mkIf (! migrated 21) {
      matchConfig.Name = ["enp88s0.21"];
      networkConfig.Bridge = "br21";
      networkConfig.DHCP = "no";
      networkConfig.LinkLocalAddressing = "no";
      networkConfig.IPv6PrivacyExtensions = "kernel";
    };
    networks."20-vm50-bridge" = mkIf (! migrated 50) {
      matchConfig.Name = ["enp88s0.50" "vm-50-*"];
      networkConfig.Bridge = "br50";
      networkConfig.DHCP = "no";
      networkConfig.LinkLocalAddressing = "no";
      networkConfig.IPv6PrivacyExtensions = "kernel";
    };
    networks."20-vm100-macvtap" = {
      matchConfig.Name = ["enp88s0.100" "vm-100-langport"];
      networkConfig.IPv6AcceptRA = false;
      networkConfig.DHCP = "no";
      networkConfig.LinkLocalAddressing = "no";
      networkConfig.IPv6PrivacyExtensions = "kernel";
    };
    networks."20-br21" = mkIf (! migrated 21) {
      matchConfig.Name = "br21";
      networkConfig.DHCP = "no";
      networkConfig.LinkLocalAddressing = "no";
      networkConfig.IPv6PrivacyExtensions = "kernel";
    };
    networks."20-br50" = mkIf (! migrated 50) {
      matchConfig.Name = "br50";
      networkConfig.DHCP = "no";
      networkConfig.LinkLocalAddressing = "no";
      networkConfig.IPv6PrivacyExtensions = "kernel";
    };
  };
  services.resolved.enable = true;

  # Host-based input firewall: restrict SSH to router + vHOME
  networking.firewall = {
    enable = true;
    allowedTCPPorts = [9100];
    extraInputRules = ''
      ip saddr { ${zone.gateway4}, ${net.networks.trusted.subnet4} } tcp dport 22 accept
      ip6 saddr { ${zone.gateway6}, ${net.networks.trusted.subnet6} } tcp dport 22 accept
      tcp dport 22 drop
    '';
  };
}
