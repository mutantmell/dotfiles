# nix eval .#nixosConfigurations.calvard.config --apply "$(cat tests/lib/calvard-vlan100.nix)"
config: let
  inherit (config.systemd.network) networks netdevs;
  guest = config.microvm.vms.langport.config.config;
  nic = builtins.head guest.microvm.interfaces;
  carrier = networks."20-vm100-macvtap";
  setup = config.systemd.services."microvm-macvtap-interfaces@langport";
  device = "sys-subsystem-net-devices-enp88s0.100.device";
in
  assert builtins.length guest.microvm.interfaces == 1;
  assert nic.type == "macvtap" && nic.macvtap.mode == "private";
  assert nic.mac == "5E:64:00:29:00:01" && nic.id == "vm-100-langport";
  assert nic.macvtap.link == "enp88s0.100";
  assert builtins.elem nic.macvtap.link networks."20-enp88s0".vlan;
  assert netdevs."20-enp88s0.100".vlanConfig.Id == 100;
  assert !(netdevs ? "20-br100") && !(networks ? "20-vm100-bridge");
  assert carrier.matchConfig.Name == [nic.macvtap.link nic.id];
  assert !(carrier.networkConfig ? Bridge) && !(carrier.networkConfig ? Address);
  assert carrier.networkConfig.DHCP == "no" && carrier.networkConfig.LinkLocalAddressing == "no";
  assert !carrier.networkConfig.IPv6AcceptRA;
  assert setup.overrideStrategy == "asDropin";
  assert builtins.elem device setup.requires && builtins.elem device setup.after;
  assert !(builtins.elem device config.systemd.services."microvm-macvtap-interfaces@".requires); true
