# ./scripts/run-checks.sh erebonia-mgmt11
{
  pkgs,
  config,
}: let
  inherit (config.systemd.network) links networks netdevs;
  inherit (pkgs.mmell.lib.data.network.forHost "erebonia") host zone;
  parent = networks."20-uplink.11";
  child = netdevs."20-mgmt11";
  management = networks."20-mgmt11";
  settings = management.networkConfig;
in
  assert links."01-uplink".matchConfig.Kind == "!*";
  assert builtins.elem "uplink.11" networks."20-uplink".vlan;
  assert netdevs."20-uplink.11".vlanConfig.Id == 11;
  assert parent.matchConfig.Name == "uplink.11";
  assert parent.macvlan == ["mgmt11"];
  assert !(parent.networkConfig ? Address) && !(parent.networkConfig ? Bridge);
  assert parent.addresses == [];
  assert parent.networkConfig.DHCP == "no" && parent.networkConfig.LinkLocalAddressing == "no";
  assert !parent.networkConfig.IPv6AcceptRA && parent.routes == [];
  assert child.netdevConfig.Name == "mgmt11" && child.netdevConfig.Kind == "macvlan";
  assert child.netdevConfig.MACAddress == "5E:0B:11:1F:00:01";
  assert child.macvlanConfig.Mode == "bridge";
  assert management.matchConfig.Name == child.netdevConfig.Name;
  assert settings.Address == [host.cidr4 host.cidr6];
  assert settings.DHCP == "no" && settings.IPv6AcceptRA && settings.IPv6PrivacyExtensions == "yes";
  assert settings.DNS == [zone.gateway4 zone.gateway6] && settings.Domains == ["internal"];
  assert settings.MulticastDNS;
  assert builtins.elem {Gateway = zone.gateway4;} management.routes;
  assert builtins.elem {
    Destination = "fdc6:55f2:0a5e::/48";
    Gateway = zone.gateway6;
  }
  management.routes;
    pkgs.writeText "erebonia-mgmt11" "ok\n"
