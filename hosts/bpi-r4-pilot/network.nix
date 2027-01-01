{
  lib,
  pkgs,
  ...
}: let
  inherit (pkgs.mmell.lib.data.network) networks;
  # Use the SD device tree's native port names. Leave lan2 unconfigured.
  batmanPort = "wan";
  trunkPort = "lan1";
  recoveryPort = "lan3";
  transitVlans = map (name: networks.${name}.vlanId) [
    "management"
    "netmgmt"
    "trusted"
    "lab"
    "app"
    "cluster"
    "transit"
  ];
  bridgeVlans = lib.unique (transitVlans ++ [networks.untrusted.vlanId]);
  bridgeName = id: "br-${toString id}";
  vlanName = parent: id: "${parent}.${toString id}";
  mkVlanNetdev = parent: id:
    lib.nameValuePair ("30-" + vlanName parent id) {
      netdevConfig = {
        Name = vlanName parent id;
        Kind = "vlan";
      };
      vlanConfig.Id = id;
    };
  mkL2Network = name: settings:
    lib.recursiveUpdate {
      matchConfig.Name = name;
      networkConfig = {
        DHCP = "no";
        IPv6AcceptRA = false;
        LinkLocalAddressing = "no";
      };
      linkConfig.RequiredForOnline = "no";
    }
    settings;
  mkBatmanLink = name:
    mkL2Network name {
      networkConfig.BatmanAdvanced = "bat0";
      linkConfig.MTUBytes = 1536;
    };
  mkPort = name: id:
    lib.nameValuePair "40-${name}" (mkL2Network name {
      networkConfig.Bridge = bridgeName id;
    });
in {
  networking = {
    useDHCP = false;
    useNetworkd = true;
    firewall = {
      enable = true;
      interfaces.${recoveryPort}.allowedTCPPorts = [22];
    };
  };
  services.openssh.openFirewall = false;

  systemd.network = {
    wait-online.enable = false;
    netdevs =
      {
        "20-bat0" = {
          netdevConfig = {
            Name = "bat0";
            Kind = "batadv";
          };
          batmanAdvancedConfig = {
            RoutingAlgorithm = "batman-v";
            GatewayMode = "off";
            HopPenalty = 30;
            Fragmentation = true;
          };
        };
      }
      // lib.listToAttrs (map (id:
          lib.nameValuePair ("20-" + bridgeName id) {
            netdevConfig = {
              Name = bridgeName id;
              Kind = "bridge";
            };
          })
        bridgeVlans)
      // lib.listToAttrs (map (mkVlanNetdev trunkPort) transitVlans)
      // lib.listToAttrs (map (mkVlanNetdev "bat0") bridgeVlans);
    networks =
      {
        "10-recovery" = mkL2Network recoveryPort {
          address = ["192.168.77.1/24"];
        };
        "20-trunk" = mkL2Network trunkPort {
          vlan = map (vlanName trunkPort) transitVlans;
        };
        "20-bat0" = mkL2Network "bat0" {
          vlan = map (vlanName "bat0") bridgeVlans;
        };
        "20-wired-mesh" = mkBatmanLink batmanPort;
        "20-mesh" = mkBatmanLink "r4-mesh";
      }
      // lib.listToAttrs (map (id:
          lib.nameValuePair ("30-" + bridgeName id) (mkL2Network (bridgeName id) {}))
        bridgeVlans)
      // lib.listToAttrs (map (id: mkPort (vlanName trunkPort id) id) transitVlans)
      // lib.listToAttrs (map (id: mkPort (vlanName "bat0" id) id) bridgeVlans);
  };
}
