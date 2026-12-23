{lib, ...}: {
  microvm.hypervisor = "cloud-hypervisor";
  microvm.vsock.cid = 5;

  microvm.shares = [
    {
      source = "/nix/store";
      mountPoint = "/nix/.ro-store";
      tag = "ro-store";
      proto = "virtiofs";
    }
    {
      source = "/persist/guests/langport/static";
      mountPoint = "/static";
      tag = "static";
      proto = "virtiofs";
    }
  ];
  fileSystems."/static".neededForBoot = lib.mkForce true;

  microvm.volumes = [
    {
      autoCreate = true;
      mountPoint = "/persist";
      image = "/persist/guests/langport/images/persist.img";
      size = 25 * 1024;
    }
  ];
  fileSystems."/persist".neededForBoot = lib.mkForce true;

  microvm.mem = 1536;

  microvm.vcpu = 2;
  microvm.interfaces = [
    {
      type = "macvtap";
      macvtap.link = "enp88s0.100";
      # The DMZ has no trusted local siblings.
      macvtap.mode = "private";
      id = "vm-100-langport";
      mac = "5E:64:00:29:00:01";
    }
  ];
}
