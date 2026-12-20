# Exercise both gateway policies without a hosted tailnet. Like tailscaled,
# the UDP responder sends replies from a wildcard socket, leaving source
# selection to Linux. A connected client only accepts the expected source.
{
  pkgs,
  lib,
}: let
  base = {
    imports = [../lib/test-minimal-base.nix];
    virtualisation.vlans = [1];
    networking.useDHCP = false;
    networking.firewall.enable = false;
  };
  edge =
    (import ../../hosts/thebeyond/router.nix {
      inherit pkgs lib;
      config = {};
    }).router6;
  echo = pkgs.writeText "udp-echo.py" ''
    import socket
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.bind(("", 41641))
    while True:
        data, peer = s.recvfrom(256)
        s.sendto(data, peer)
  '';
  probe = pkgs.writeText "udp-probe.py" ''
    import socket, sys
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.settimeout(1)
    s.connect((sys.argv[1], int(sys.argv[2])))
    s.send(b"probe")
    assert s.recv(256) == b"probe"
  '';
in
  pkgs.testers.nixosTest {
    name = "arteria-guest-vpn";
    nodes = {
      router = {
        imports = [base ../../modules/router6 ../../hosts/arteria/router.nix ../../hosts/arteria/tailscale.nix];
        systemd.network.links."10-trunk" = {
          matchConfig.OriginalName = "eth1";
          linkConfig.Name = "uplink";
        };
        systemd.services.tailscaled.enable = false;
        systemd.services.udp-echo = {
          wantedBy = ["multi-user.target"];
          serviceConfig.ExecStart = "${pkgs.python3}/bin/python ${echo}";
        };
      };
      upstream = {
        imports = [base ../../modules/router6];
        router6 = {
          inherit (edge) enable ulaPrefix zones routes firewall;
          dns.upstream = ["192.0.2.1"];
          # Replace the mesh with the VM trunk, keeping the production bridges.
          topology =
            removeAttrs edge.topology ["enp2s0" "enp4s0" "bat0"]
            // {
              eth1 = {
                kind = "physical";
                network.type = "disabled";
                inherit (edge.topology.bat0) vlans;
              };
            };
        };
      };
      client = {
        imports = [base];
        environment.systemPackages = [pkgs.nftables];
      };
    };
    testScript = ''
      start_all()
      upstream.wait_for_unit("nftables.service")
      upstream.wait_until_succeeds("ip route get 10.97.60.1 | grep 'via 10.255.255.2 dev brTRANSIT'", timeout=60)
      client.succeed("ip link set eth1 up")
      for vid in [30, 40]:
          client.succeed(f"ip link add link eth1 name lan{vid} type vlan id {vid}")
          client.succeed(f"ip addr add 10.91.{vid}.5/24 dev lan{vid}; ip link set lan{vid} up")
          client.wait_until_succeeds(f"ping -c1 -W1 10.91.{vid}.1", timeout=45)
      client.succeed("ip route replace default via 10.91.30.1")
      client.succeed("ip -6 addr add fdc6:55f2:a5e:1e::5/64 dev lan30 nodad")
      client.succeed("ip -6 route replace default via fdc6:55f2:a5e:1e::1")
      client.wait_until_succeeds("ping -6 -c1 -W1 fdc6:55f2:a5e:1e::1", timeout=20)
      probe = "${pkgs.python3}/bin/python ${probe}"
      direct = f"{probe} 10.97.60.1 41641"

      def check_endpoint():
          # The IoT probe changes both ingress and source. Require each
          # restriction on the same live rule, even if the other blocks it.
          forward = upstream.succeed("nft -n list chain inet filter forward")
          rules = [line for line in forward.splitlines()
                   if "ip daddr 10.97.60.1 " in line and "udp dport 41641 accept" in line]
          assert len(rules) == 1, forward
          assert 'iifname "brGUEST"' in rules[0], rules[0]
          assert "ip saddr 10.91.30.0/24 " in rules[0], rules[0]
          router.wait_for_unit("udp-echo.service")
          router.wait_until_succeeds("ip -4 route get 10.91.30.5 | grep 'via 10.255.255.1 dev uplink.255 src 10.97.60.1'", timeout=45)
          router.succeed("ip -d link show dev vpn0 | grep -w dummy")
          router.succeed("ip -4 addr show dev vpn0 | grep -F 'inet 10.97.60.1/32 '")
          router.fail("ip -6 addr show dev vpn0 | grep inet6")
          router.succeed("ip -4 route get 10.91.40.5 | grep 'src 10.255.255.2'")
          client.wait_until_succeeds(direct, timeout=15)

      check_endpoint()
      # Verify both filters independently. Requests from the upstream gateway
      # itself bypass its forward chain.
      upstream.succeed("nft insert rule inet filter output udp dport 41641 accept")
      upstream.fail(f"{probe} 10.255.255.2 41641")
      # No forbidden datagram should even reach Arteria, regardless of the
      # source address Linux would choose for replies to a sibling VLAN.
      router.succeed("nft insert rule inet filter input ip saddr 10.91.0.0/16 udp dport 41641-41642 counter")
      client.fail(f"{probe} 10.255.255.2 41641")
      client.fail(f"{probe} 10.97.60.1 41642")
      client.fail("ping -c1 -W1 10.97.60.1")
      client.fail("ping -c1 -W1 10.97.11.1")
      client.fail("ping -6 -c1 -W1 fdc6:55f2:a5e:ffff::2")
      client.succeed("ip route add 10.97.60.1/32 via 10.91.40.1")
      client.fail(direct)
      client.succeed("ip route del 10.97.60.1/32")
      router.succeed("nft list chain inet filter input | grep 'udp dport 41641-41642 counter packets 0 '")

      upstream.succeed("systemctl reload nftables")
      router.succeed("systemctl reload nftables")
      # Observe delivery before the connected UDP socket filters unexpected
      # senders. The working service reply is a positive control for this hook.
      client.succeed("nft add table ip observe")
      client.succeed("nft 'add chain ip observe input { type filter hook input priority 0; policy accept; }'")
      client.succeed("nft add rule ip observe input ip saddr 10.97.60.1 udp sport 41641 counter")
      client.succeed("nft add rule ip observe input ip saddr 10.255.255.2 udp sport 41641 counter")
      check_endpoint()
      client.succeed("nft -n list chain ip observe input | grep -E '10[.]97[.]60[.]1 udp sport 41641 counter packets [1-9]'")

      # Without the preferred source the transit reply misses conntrack.
      router.succeed("ip route del 10.91.30.0/24")
      router.succeed("ip route get 10.91.30.5 | grep 'src 10.255.255.2'")
      upstream.succeed("nft insert rule inet filter forward ip saddr 10.255.255.2 udp sport 41641 counter")
      client.fail(direct)
      upstream.succeed("nft list chain inet filter forward | grep 'udp sport 41641 counter packets 1 '")
      client.succeed("nft -n list chain ip observe input | grep -F '10.255.255.2 udp sport 41641 counter packets 0 '")
      router.shutdown()
      router.start()
      check_endpoint()
    '';
  }
