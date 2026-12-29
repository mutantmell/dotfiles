# Check the worker half of the virtio contract enforced in flux-ci.py.
{pkgs}: let
  guest =
    (import (pkgs.path + "/nixos/lib/eval-config.nix") {
      system = "x86_64-linux";
      modules = [../../packages/dev-machine-image/configuration.nix];
      specialArgs = {
        role = "ci-worker";
        claude-code = null;
        codex = null;
        opencode = null;
      };
    }).config;
  disk = guest.fileSystems."/run/woodpecker";
  agent = guest.systemd.services.woodpecker-agent;
in
  assert !guest.services.cloud-init.enable;
  assert disk.device == "/dev/disk/by-id/virtio-woodpecker-agent" && disk.fsType == "iso9660";
  assert builtins.all (opt: builtins.elem opt disk.options) [
    "ro"
    "noexec"
    "nosuid"
    "nodev"
    "uid=0"
    "gid=0"
    "overriderockperm"
    "mode=0400"
    "dmode=0700"
  ];
  assert agent.unitConfig.RequiresMountsFor == "/run/woodpecker";
  assert agent.serviceConfig.EnvironmentFile == "/run/woodpecker/agent.env";
  assert agent.serviceConfig.User == "woodpecker";
    pkgs.writeText "woodpecker-worker" "ok"
