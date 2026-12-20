{
  config,
  lib,
  pkgs,
  ...
}: let
  nft = import ../../lib/nftables.nix {inherit lib;};
  net = pkgs.mmell.lib.data.network;
  tunnel = "tailscale0";
  operatorVpnZones = ["management" "trusted" "lab" "netmgmt" "app" "cluster"];
  zones = map (name: net.networks.${name}) operatorVpnZones;
  # Temporarily set this to the root-only enrollment key file.
  authKeyFile = null;
  inputRules = [
    {
      iifname = tunnel;
      tcp.dport = 22;
      verdict = "accept";
    }
    {
      iifname = tunnel;
      ip.daddr = net.networks.management.gateway4;
      udp.dport = 53;
      verdict = "accept";
    }
    {
      iifname = tunnel;
      ip.daddr = net.networks.management.gateway4;
      tcp.dport = 53;
      verdict = "accept";
    }
    {
      iifname = tunnel;
      icmp.type = "echo-request";
      verdict = "accept";
    }
    {
      iifname = tunnel;
      icmpv6.type = "echo-request";
      verdict = "accept";
    }
  ];
  forwardRules =
    lib.concatMap (zone:
      net.mkDualStackRules {
        iifname = tunnel;
        oifname = "uplink.${toString zone.vlanId}";
        daddr = {
          ipv4 = zone.subnet4;
          ipv6 = zone.subnet6;
        };
        verdict = "accept";
      })
    zones;
  natRules = map (rule: (removeAttrs rule ["verdict"]) // {masquerade = true;}) forwardRules;
  tunnelGuard = allowed:
    nft.rulesToStringIndented "  " ([
        ''iifname "${tunnel}" ct state { established, related } ct direction reply accept''
      ]
      ++ allowed
      ++ [
        {
          iifname = tunnel;
          verdict = "drop";
        }
      ]);
  daemonConfig = pkgs.writeText "arteria-tailscale.json" (builtins.toJSON ({
      version = "alpha0";
      locked = true;
      acceptDNS = false;
      acceptRoutes = false;
      advertiseExitNode = false;
      advertiseRoutes = lib.concatMap (zone: [zone.subnet4 zone.subnet6]) zones;
      disableSNAT = true;
      netfilterMode = "off";
      remoteConfig = false;
      runSSHServer = false;
      runWebClient = false;
    }
    // lib.optionalAttrs (authKeyFile != null) {
      authKey = "file:${authKeyFile}";
    }));
in {
  assertions =
    map (name: {
      assertion = (config.router6.topology.uplink.vlans."uplink.${toString net.networks.${name}.vlanId}".network.zone or null) == name;
      message = "Arteria Tailscale: '${name}' must be a directly routed zone.";
    })
    operatorVpnZones;

  services.tailscale = {
    enable = lib.mkDefault true;
    interfaceName = tunnel;
    port = net.arteriaVpn.port;
    openFirewall = false;
    disableTaildrop = true;
    extraDaemonFlags = ["--config=${daemonConfig}"];
    # Drop this host-only update once the main nixpkgs pin provides 1.106.4.
    # Source and vendor hashes are from nixpkgs 753fca24ffec8bec92c572541bc886ac1b32f94b.
    package =
      if lib.versionAtLeast pkgs.tailscale.version "1.106.4"
      then pkgs.tailscale
      else
        pkgs.tailscale.overrideAttrs (finalAttrs: {
          version = "1.106.4";
          src = pkgs.fetchFromGitHub {
            owner = "tailscale";
            repo = "tailscale";
            tag = "v${finalAttrs.version}";
            hash = "sha256-Mgi9NeM+U/Abkz1HCHg0vTrEOS4FJpASmJBGIvIVnPE=";
          };
          patches = [];
          vendorHash = "sha256-NCb6McDN52eo4QAeLyMTg7U7pNPeX91yy85LGv9sNJA=";
        });
  };

  systemd.services.tailscaled = lib.mkIf config.services.tailscale.enable {
    after = ["nftables.service"];
    bindsTo = ["nftables.service"];
    partOf = ["nftables.service"];
  };
  # Keep the VPN endpoint independent of the transit link and advertised subnets.
  systemd.network = lib.mkIf config.services.tailscale.enable {
    netdevs."30-vpn0".netdevConfig = {
      Kind = "dummy";
      Name = "vpn0";
    };
    networks."30-vpn0" = {
      matchConfig.Name = "vpn0";
      address = ["${net.arteriaVpn.ipv4}/32"];
      networkConfig = {
        ConfigureWithoutCarrier = true;
        LinkLocalAddressing = "no";
        IPv6AcceptRA = false;
      };
    };
  };

  # tailscaled uses a wildcard UDP socket. Replies from the transit IP would
  # miss thebeyond's conntrack entry for the guest's original datagram.
  router6.routes = lib.mkIf config.services.tailscale.enable [
    {
      destination = net.networks.untrusted.subnet4;
      gateway = net.networks.transit.gateway4;
      interface = "uplink.255";
      preferredSource = net.arteriaVpn.ipv4;
    }
  ];

  router6.firewall = {
    extraInputRules =
      inputRules
      ++ lib.optional config.services.tailscale.enable {
        iifname = "uplink.255";
        ip.daddr = net.arteriaVpn.ipv4;
        udp.dport = config.services.tailscale.port;
        verdict = "accept";
        comment = "Tailscale direct peer connectivity";
      };
    extraForwardRules = forwardRules;
    extraNatPostroutingRules = builtins.filter (rule: rule ? ip) natRules;
    extraNat6PostroutingRules = builtins.filter (rule: rule ? ip6) natRules;
  };
  # This chain runs before the main router6 filter. Even an overly broad
  # accept rule there cannot grant additional access from the tunnel.
  networking.nftables.tables.arteria-tailscale = {
    family = "inet";
    content = ''
      chain input {
        type filter hook input priority filter - 5; policy accept;
        ${tunnelGuard inputRules}
      }
      chain forward {
        type filter hook forward priority filter - 5; policy accept;
        ${tunnelGuard forwardRules}
      }
    '';
  };
}
