{
  config,
  pkgs,
}: let
  inherit (config.systemd.network) networks netdevs;
  inherit (import ../../hosts/calvard/carriers.nix) migrated management;
  inherit (pkgs.mmell.lib.data.network.forHost "calvard") host zone;
  edith = config.incus-manager.guests.edith;
  mgmt = networks."20-${management}";
  unnumbered = n: n.addresses == [] && n.routes == [] && !(n.networkConfig ? Address) && !(n.networkConfig ? Bridge) && n.networkConfig.DHCP == "no" && n.networkConfig.LinkLocalAddressing == "no" && !n.networkConfig.IPv6AcceptRA;
  guest = name: vlan: mac: let
    n = toString vlan;
    nic = builtins.head config.microvm.vms.${name}.config.config.microvm.interfaces;
    setup = config.systemd.services."microvm-macvtap-interfaces@${name}";
    device = "sys-subsystem-net-devices-enp88s0.${n}.device";
  in
    nic.id
    == "vm-${n}-${name}"
    && nic.mac == mac
    && (
      if migrated vlan
      then nic.type == "macvtap" && nic.macvtap.link == "enp88s0.${n}" && nic.macvtap.mode == "bridge" && builtins.elem device setup.after && builtins.elem device setup.requires && setup.overrideStrategy == "asDropin" && unnumbered networks."20-vm${n}-macvtap"
      else nic.type == "tap"
    );
in
  assert builtins.all (v: let n = toString v; in (netdevs ? "20-br${n}") != migrated v && (networks ? "20-vm${n}-bridge") != migrated v) [11 21 50];
  assert guest "creil" 50 "5E:64:00:35:00:01" && guest "oracion" 50 "5E:64:00:34:00:01";
  assert guest "basel" 11 "5E:0B:11:07:00:01" && guest "messeldam" 11 "5E:0B:11:06:00:01" && guest "tharbad" 11 "5E:A2:E4:CB:05:DA";
  assert if migrated 21
  then edith.parent == "enp88s0.21" && edith.nictype == "macvlan" && unnumbered networks."20-parent21"
  else edith.parent == "br21" && edith.nictype == "bridged";
  assert builtins.elem "sys-subsystem-net-devices-${edith.parent}.device" config.systemd.services.incus.after;
  assert mgmt.networkConfig.Address == [host.cidr4 host.cidr6] && mgmt.networkConfig.DNS == [zone.gateway4 zone.gateway6] && mgmt.networkConfig.IPv6AcceptRA && builtins.elem {Gateway = zone.gateway4;} mgmt.routes;
  assert migrated 11 -> (unnumbered networks."20-parent11" && networks."20-parent11".macvlan == ["mgmt11"] && netdevs."20-mgmt11".macvlanConfig.Mode == "bridge" && netdevs."20-mgmt11".netdevConfig.MACAddress == "5E:0B:11:1E:00:01");
    pkgs.writeText "calvard-carriers" "ok\n"
