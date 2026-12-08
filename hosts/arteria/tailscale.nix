{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.arteria.tailscale;
  nft = import ../../lib/nftables.nix {inherit lib;};
  net = pkgs.mmell.lib.data.network;
  tunnel = "tailscale0";
  zones = map (name: net.networks.${name}) cfg.subnetZones;
  hosts =
    lib.mapAttrsToList (name: ports: let
      host = net.hosts.${name} or (throw "Arteria Tailscale: unknown host '${name}'");
    in {
      inherit host name ports;
      interface = "uplink.${toString host.vlanId}";
    })
    cfg.subnetHosts;
  portList = lib.mkOption {
    type = lib.types.listOf (lib.types.ints.between 1 65535);
    default = [];
  };
  portRules = match: ports:
    lib.concatLists (lib.mapAttrsToList (protocol: allowed:
      lib.optional (allowed != []) (match
        // {
          ${protocol}.dport = allowed;
          verdict = "accept";
        }))
    ports);
  inputRules =
    portRules {iifname = tunnel;} {
      tcp = cfg.inputTCPPorts;
      udp = cfg.inputUDPPorts;
    }
    ++ lib.optionals cfg.inputEcho [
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
  zoneRules = lib.concatMap (zone:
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
  hostRules = lib.concatMap ({
    host,
    interface,
    ports,
    ...
  }:
    lib.concatMap (match:
      portRules match {
        tcp = ports.tcpPorts;
        udp = ports.udpPorts;
      }) (net.mkDualStackRules {
      iifname = tunnel;
      oifname = interface;
      daddr = host;
    }))
  hosts;
  forwardRules = zoneRules ++ hostRules;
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
      advertiseRoutes =
        lib.concatMap (zone: [zone.subnet4 zone.subnet6]) zones
        ++ lib.concatMap ({host, ...}: ["${host.ipv4}/32" "${host.ipv6}/128"]) hosts;
      disableSNAT = true;
      netfilterMode = "off";
      remoteConfig = false;
      runSSHServer = false;
      runWebClient = false;
    }
    // lib.optionalAttrs (cfg.authKeyFile != null) {
      authKey = "file:${cfg.authKeyFile}";
    }));
in {
  options.arteria.tailscale = {
    subnetZones = lib.mkOption {
      type = lib.types.listOf (lib.types.enum (lib.attrNames net.networks));
      default = [];
      description = "Directly routed Arteria zones whose IPv4 and IPv6 subnets are available to authorized tailnet operators.";
    };
    subnetHosts = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule {
        options = {
          tcpPorts = portList;
          udpPorts = portList;
        };
      });
      default = {};
      description = "Registry hosts directly routed by Arteria and their allowed Tailscale TCP and UDP ports. Each host gets an IPv4 and IPv6 host route.";
    };
    inputTCPPorts = portList // {description = "TCP ports on Arteria itself available from Tailscale.";};
    inputUDPPorts = portList // {description = "UDP ports on Arteria itself available from Tailscale.";};
    inputEcho = lib.mkEnableOption "ICMP echo requests to Arteria from Tailscale";
    authKeyFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Absolute path to a root-only Tailscale enrollment key file outside the Nix store.";
    };
  };

  config = {
    assertions =
      map ({
        name,
        host,
        interface,
        ports,
      }: {
        assertion =
          name
          != "arteria"
          && host.zoneName != "transit"
          && (config.router6.topology.uplink.vlans.${interface}.network.zone or null) == host.zoneName
          && (ports.tcpPorts != [] || ports.udpPorts != []);
        message = "Arteria Tailscale: '${name}' must be a directly routed lab-side host with an explicit TCP or UDP port.";
      })
      hosts
      ++ map (name: {
        assertion =
          name
          != "transit"
          && (config.router6.topology.uplink.vlans."uplink.${toString net.networks.${name}.vlanId}".network.zone or null) == name;
        message = "Arteria Tailscale: '${name}' must be a directly routed lab-side zone.";
      })
      cfg.subnetZones
      ++ [
        {
          assertion =
            cfg.authKeyFile
            == null
            || (lib.hasPrefix "/" cfg.authKeyFile && !lib.hasPrefix "/nix/store/" cfg.authKeyFile);
          message = "Arteria Tailscale: authKeyFile must be an absolute path outside the Nix store.";
        }
      ];

    services.tailscale = {
      enable = lib.mkDefault true;
      interfaceName = tunnel;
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
    router6.firewall = {
      extraInputRules = inputRules;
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
  };
}
