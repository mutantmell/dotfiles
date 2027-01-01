{
  countryCode,
  secretsFile,
  enableAP ? true,
  meshId ? null,
  meshRadio ? "be14",
  meshChannel ? 36,
  apChannel ? meshChannel,
  wiphyIndex ? null,
}: {
  config,
  lib,
  pkgs,
  utils,
  ...
}: let
  apPassword = config.sops.secrets.bpi-r4-client-password.path;
  meshPassword = config.sops.secrets.bpi-r4-mesh-password.path;
  meshEnabled = meshId != null;
  dedicated = meshRadio == "asiarf";
  be14 =
    if wiphyIndex == null
    then "r4-be14"
    else wiphyIndex;
  lowChannels = [36 40 44 48];
  highChannels = [149 153 157 161];
  apCenter =
    if builtins.elem apChannel highChannels
    then 155
    else 42;
  ht40Plus = channel: builtins.elem channel [36 44 149 157];
  netDeviceUnit = name: "sys-subsystem-net-devices-${utils.escapeSystemdPath name}.device";
  clientBridge = "br-${toString pkgs.mmell.lib.data.network.networks.untrusted.vlanId}";
  bridgeDevice = netDeviceUnit clientBridge;
  meshDevice = netDeviceUnit "r4-mesh";
  wlanNetdev = name: type: phy: {
    netdevConfig = {
      Name = name;
      Kind = "wlan";
    };
    wlanConfig = {
      PhysicalDevice = phy;
      Type = type;
    };
  };
  secretUnits = ["sops-install-secrets.service"];
  radio = band: number: label: {
    inherit band;
    channel = number;
    inherit countryCode;
    wifi6.enable = true;
    networks."r4-ap${label}" = {
      ssid = "r4-pilot-${label}g";
      authentication = {
        mode = "wpa3-sae";
        saePasswords = [{passwordFile = apPassword;}];
      };
      settings = {
        bridge = clientBridge;
        sae_pwe = lib.mkIf (band == "6g") (lib.mkForce 1);
      };
    };
  };
  apRadios = lib.optionalAttrs enableAP {
    r4-ap2 = radio "2g" 1 "2";
    r4-ap5 =
      radio "5g" apChannel "5"
      // {
        wifi4 = {
          capabilities = [
            (
              if ht40Plus apChannel
              then "HT40+"
              else "HT40-"
            )
          ];
        };
        wifi5.operatingChannelWidth = "80";
        wifi6 = {
          enable = true;
          operatingChannelWidth = "80";
        };
        settings = {
          vht_oper_centr_freq_seg0_idx = apCenter;
          he_oper_centr_freq_seg0_idx = apCenter;
        };
      };
    r4-ap6 =
      radio "6g" 5 "6"
      // {
        wifi4.enable = false;
        wifi5.enable = false;
        wifi6 = {
          enable = true;
          operatingChannelWidth = "80";
        };
        settings = {
          op_class = 133;
          he_oper_centr_freq_seg0_idx = 7;
        };
      };
  };
in {
  assertions = [
    {
      assertion = builtins.match "[A-Z]{2}" countryCode != null;
      message = "Set the BPI-R4 installation country as a two-letter code.";
    }
    {
      assertion = enableAP || meshEnabled;
      message = "Set meshId for mesh-only operation or omit the radio module for a wired boot.";
    }
    {
      assertion = builtins.elem meshRadio ["be14" "asiarf"];
      message = "Set meshRadio to be14 or asiarf.";
    }
    {
      assertion = !dedicated || wiphyIndex == null;
      message = "Omit wiphyIndex when using the dedicated AsiaRF radio.";
    }
    {
      assertion = !enableAP || !meshEnabled || dedicated || apChannel == meshChannel;
      message = "The AP and mesh must share a 5 GHz channel on the BE14.";
    }
    {
      assertion = builtins.elem apChannel (lowChannels ++ highChannels);
      message = "Select a 5 GHz AP primary channel in the HE80 block centered on 42 or 155.";
    }
    {
      assertion = builtins.elem meshChannel lowChannels;
      message = "Select a BPI-R4 primary channel within the HE80 block centered on channel 42.";
    }
    {
      assertion = meshId == null || (builtins.stringLength meshId >= 1 && builtins.stringLength meshId <= 32);
      message = "The BPI-R4 mesh ID must be between 1 and 32 bytes.";
    }
  ];

  sops = {
    defaultSopsFile = secretsFile;
    age.keyFile = "/persist/var/lib/sops-nix/key.txt";
    secrets =
      lib.optionalAttrs enableAP {
        bpi-r4-client-password.restartUnits = ["hostapd.service"];
      }
      // lib.optionalAttrs meshEnabled {
        bpi-r4-mesh-password.restartUnits = ["bpi-r4-mesh.service"];
      };
  };

  services.hostapd = lib.mkIf enableAP {
    enable = true;
    radios = apRadios;
  };

  systemd.network.netdevs =
    lib.mapAttrs' (name: _: lib.nameValuePair "20-${name}" (wlanNetdev name "ap" be14)) apRadios
    // lib.optionalAttrs meshEnabled {
      "20-r4-mesh" = wlanNetdev "r4-mesh" "mesh-point" (
        if dedicated
        then "r4-asiarf"
        else be14
      );
    };

  systemd.services = {
    hostapd = lib.mkIf enableAP {
      after = [bridgeDevice] ++ secretUnits;
      requires = [bridgeDevice];
      unitConfig.ConditionFileNotEmpty = apPassword;
    };

    bpi-r4-mesh = lib.mkIf meshEnabled {
      description = "SAE 802.11s transport for bat0";
      # Do not hold up boot waiting for an absent mesh card.
      wantedBy = [meshDevice];
      after = [meshDevice] ++ lib.optional (enableAP && !dedicated) "hostapd.service" ++ secretUnits;
      bindsTo = [meshDevice];
      path = [pkgs.wpa_supplicant pkgs.xxd];
      unitConfig.ConditionFileNotEmpty = meshPassword;
      serviceConfig = {
        RuntimeDirectory = "bpi-r4-mesh";
        RuntimeDirectoryMode = "0700";
        LoadCredential = "sae-password:${meshPassword}";
        UMask = "0077";
        Restart = "on-failure";
        RestartSec = 5;
      };
      script = ''
        # Hex strings avoid quoting issues. Secret material stays in /run.
        password=$(cat "$CREDENTIALS_DIRECTORY/sae-password")
        if [ -z "$password" ] || [[ "$password" == *$'\n'* || "$password" == *$'\r'* ]]; then
          echo "The mesh credential must be a single nonempty line" >&2
          exit 1
        fi
        password_hex=$(printf '%s' "$password" | xxd -p -c 256 | tr -d '\n')
        mesh_hex=$(printf '%s' ${lib.escapeShellArg meshId} | xxd -p -c 256 | tr -d '\n')
        cat > "$RUNTIME_DIRECTORY/wpa_supplicant.conf" <<MESH_CONFIG
        ctrl_interface=$RUNTIME_DIRECTORY
        country=${countryCode}
        mesh_fwding=0
        network={
          ssid=$mesh_hex
          mode=5
          mesh_fwding=0
          key_mgmt=SAE
          ieee80211w=2
          sae_password=$password_hex
          frequency=${toString (5000 + meshChannel * 5)}
          ht40=${
          if ht40Plus meshChannel
          then "1"
          else "-1"
        }
          max_oper_chwidth=1
          vht_center_freq1=5210
        }
        MESH_CONFIG
        exec wpa_supplicant -D nl80211 -i r4-mesh -c "$RUNTIME_DIRECTORY/wpa_supplicant.conf"
      '';
    };
  };
}
