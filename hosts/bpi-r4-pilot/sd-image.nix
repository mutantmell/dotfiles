{
  config,
  pkgs,
  lib,
  ...
}: let
  firmware = import ./boot-firmware.nix {inherit pkgs;};
  persistImage = pkgs.callPackage (pkgs.path + "/nixos/lib/make-ext4-fs.nix") {
    storePaths = [config.system.build.toplevel];
    volumeLabel = "BPI-R4-PERSIST";
    uuid = "c559fb44-69b0-4d07-ad86-8ae33add719d";
    populateImageCommands = ''
      mkdir -p ./files/boot
      ${config.boot.loader.generic-extlinux-compatible.populateCmd} -c ${config.system.build.toplevel} -d ./files/boot
    '';
  };
in {
  fileSystems = {
    "/" = {
      device = "none";
      fsType = "tmpfs";
      options = ["mode=0755" "size=1G"];
    };
    "/persist" = {
      device = "/dev/disk/by-label/BPI-R4-PERSIST";
      fsType = "ext4";
      neededForBoot = true;
      options = ["noatime" "x-systemd.growfs"];
    };
    "/nix" = {
      device = "/persist/nix";
      fsType = "none";
      options = ["bind"];
      neededForBoot = true;
    };
    "/boot" = {
      device = "/persist/boot";
      fsType = "none";
      options = ["bind"];
    };
  };

  common.impermanence.enable = true;
  environment.persistence."/persist".directories = lib.mkForce ["/var/lib/nixos"];
  services.journald.settings.Journal = {
    Storage = "volatile";
    RuntimeMaxUse = "64M";
  };
  systemd.coredump.enable = false;

  # Register the preloaded Nix store on first boot.
  boot.postBootCommands = ''
    if [ -f /persist/nix-path-registration ]; then
      set -e
      export NIX_REMOTE=local
      ${config.nix.package}/bin/nix-store --load-db < /persist/nix-path-registration
      ${config.nix.package}/bin/nix-env -p /nix/var/nix/profiles/system --set /run/current-system
      rm /persist/nix-path-registration
    fi
  '';

  system.build.bpiR4BootFirmware = firmware;

  system.build.sdImage =
    pkgs.runCommand "bpi-r4-pilot-sd-image" {
      nativeBuildInputs = with pkgs.buildPackages; [e2fsprogs gptfdisk zstd];
    } ''
      mkdir -p "$out/sd-image" "$out/nix-support"
      img=bpi-r4-pilot.img

      # The ext4 store needs room for subsequent closures. A sparse 8 GiB
      # partition keeps the compressed download small. Grow it offline if needed.
      cp --sparse=always "${persistImage}" persist.img
      chmod +w persist.img
      truncate -s 8G persist.img
      resize2fs persist.img

      # BL2 and FIP have fixed sector locations on MT7988 SD media.
      bl2Start=34
      envStart=8192
      factoryStart=9216
      fipStart=13312
      fipEnd=21503
      persistStart=22528
      persistSectors=$(( $(stat -c %s persist.img) / 512 ))
      persistEnd=$((persistStart + persistSectors - 1))
      truncate -s "$(((persistEnd + 34) * 512))" "$img"
      sgdisk --clear --set-alignment=1 \
        --new=1:"$bl2Start":"$((envStart - 1))" --change-name=1:bl2 \
        --new=2:"$envStart":"$((factoryStart - 1))" --change-name=2:ubootenv \
        --new=3:"$factoryStart":"$((fipStart - 1))" --change-name=3:factory \
        --new=4:"$fipStart":"$fipEnd" --change-name=4:fip \
        --new=5:"$persistStart":"$persistEnd" --change-name=5:persist \
        "$img"
      sgdisk --verify "$img"

      test "$(stat -c %s "${firmware}/bl2.img")" -le "$(((envStart - bl2Start) * 512))"
      test "$(stat -c %s "${firmware}/fip.bin")" -le "$(((fipEnd - fipStart + 1) * 512))"
      dd if="${firmware}/bl2.img" of="$img" bs=512 seek="$bl2Start" conv=notrunc
      dd if="${firmware}/fip.bin" of="$img" bs=512 seek="$fipStart" conv=notrunc
      dd if=persist.img of="$img" bs=512 seek="$persistStart" conv=notrunc,sparse

      zstd -T"$NIX_BUILD_CORES" "$img" -o "$out/sd-image/$img.zst"
      printf 'file sd-image %s\n' "$out/sd-image/$img.zst" > "$out/nix-support/hydra-build-products"
    '';
}
