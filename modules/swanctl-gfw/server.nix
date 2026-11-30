{
  # keep-sorted start
  config,
  lib,
  pkgs,
  self,
  # keep-sorted end
  ...
}:
let
  inherit (lib)
    # keep-sorted start
    mkEnableOption
    mkIf
    optional
    # keep-sorted end
    ;

  inherit (import ./common.nix { inherit config lib self; })
    # keep-sorted start
    ifId
    ifKey
    ifName
    netdev
    network
    pkcs8
    proposals
    proxyPort
    serverPeer
    table
    # keep-sorted end
    ;

  cfg = config.presets.swanctl-gfw;

  peer = serverPeer;

  id = toString (ifId peer);

  mark = toString (table peer);

  ts = [
    "::/0"
    "0.0.0.0/0"
  ];

in
{
  options.presets.swanctl-gfw.enableServer = mkEnableOption "";

  config = mkIf cfg.enableServer {
    boot.kernel.sysctl = {
      "net.ipv4.ip_forward" = true;
      "net.ipv6.conf.all.forwarding" = true;
    };

    environment.systemPackages = [ pkgs.strongswan ];

    networking.firewall = {
      checkReversePath = "loose";
      allowedUDPPorts = [
        500 # IPsec
        4500 # IPsec
      ];
      interfaces.${ifName peer}.allowedTCPPorts = [ proxyPort ];
      extraInputRules = ''
        ip protocol { ah, esp } accept
        ip6 nexthdr { ah, esp } accept
      '';
      extraForwardRules = ''
        iifname ${ifName peer} accept
      '';
    };
    networking.nftables = {
      checkRuleset = false;
      masquerade = optional peer.masquerade "iifname ${ifName peer}";
      mssClamping = true;
      tables.interface-mark = {
        family = "inet";
        content = ''
          chain ${ifName peer}-mark {
            type filter hook prerouting priority mangle;
            iifname ${ifName peer} ct state new ct mark set ${mark}
            ct direction reply ct mark ${mark} meta mark set ct mark
          }
          chain ${ifName peer}-mark-output {
            type route hook output priority mangle;
            ct direction reply ct mark ${mark} meta mark set ct mark
          }
        '';
      };
    };

    systemd.network = {
      config.routeTables.${ifName peer} = table peer;
      netdevs.${ifKey peer} = netdev peer;
      networks.${ifKey peer} =
        network peer [
          "${peer.serverIPv4}/30"
          "${peer.serverIPv6}/126"
        ]
        // {
          routingPolicyRules = [
            {
              FirewallMark = table peer;
              Priority = 64;
              Family = "both";
              Table = ifName peer;
            }
          ];
        };
    };

    services.strongswan-swanctl = {
      enable = true;
      swanctl.connections.${peer.host} = {
        inherit proposals;
        local.${peer.host} = {
          auth = "pubkey";
          id = "${peer.host}.rvf6.com";
          certs = [ config.sops.secrets."pki/${peer.host}-bundle".path ];
        };
        remote.router = {
          auth = "pubkey";
          id = "router.rvf6.com";
          cacerts = [
            config.sops.secrets."pki/ca".path
            config.sops.secrets."pki/ybk".path
          ];
        };
        children.${peer.host} = {
          local_ts = ts;
          remote_ts = ts;
          esp_proposals = proposals;
        };
        encap = peer.encap;
        mobike = false;
        version = 2;
        if_id_in = id;
        if_id_out = id;
      };
      strongswan.extraConfig = ''
        charon {
          install_routes = no
        }
      '';
    };

    systemd.services.strongswan-swanctl.serviceConfig.ExecStartPre = [
      "+${pkgs.coreutils}/bin/ln -nsf ${pkcs8 config.networking.hostName} /etc/swanctl/private/private.key"
    ];

    presets.sing-box = {
      enable = true;
      settings = {
        dns.servers = [
          {
            type = "local";
            tag = "local";
          }
        ];
        inbounds = [
          {
            type = "http";
            listen = peer.serverIPv4;
            listen_port = proxyPort;
          }
          {
            type = "http";
            listen = peer.serverIPv6;
            listen_port = proxyPort;
          }
        ];
        outbounds = [
          {
            type = "direct";
            tag = "direct";
          }
        ];
        route.default_domain_resolver = "local";
        route.rules = [
          { action = "resolve"; }
          {
            ip_cidr = [
              "127.0.0.1/8"
              "::1/128"
            ];
            action = "reject";
          }
          { outbound = "direct"; }
        ];
      };
    };
  };

}
