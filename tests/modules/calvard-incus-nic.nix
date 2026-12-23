# Exercise persisted NIC changes on a stopped disposable VM. No guest image
# or nested KVM is needed for Incus device validation.
{pkgs}:
pkgs.testers.runNixOSTest {
  name = "calvard-incus-nic";
  nodes.machine = {
    imports = [../lib/test-minimal-base.nix];
    virtualisation.incus.enable = true;
    networking.nftables.enable = true;
    virtualisation.memorySize = 2048;
    virtualisation.diskSize = 4096;
  };
  testScript = ''
    machine.start()
    machine.wait_for_unit("multi-user.target")
    machine.succeed("incus admin waitready", "incus storage create pool dir",
                    "incus profile device add default root disk path=/ pool=pool",
                    "incus init --empty --vm probe -d root,size=128MiB",
                    "ip link add br21 type bridge", "ip link add enp88s0 type dummy",
                    "ip link add link enp88s0 name enp88s0.21 type vlan id 21",
                    "incus config device add probe eth0 nic name=eth0 nictype=bridged parent=br21 hwaddr=00:16:3e:01:02:03")
    for kind, parent in (("macvlan", "enp88s0.21"), ("bridged", "br21")):
        machine.succeed(f"incus config device set probe eth0 nictype={kind} parent={parent}")
        for key, expected in (("parent", parent), ("nictype", kind), ("hwaddr", "00:16:3e:01:02:03")):
            assert machine.succeed(f"incus config device get probe eth0 {key}").strip() == expected
  '';
}
