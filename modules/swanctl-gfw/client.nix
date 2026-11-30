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
    map
    mkEnableOption
    mkIf
    mkMerge
    # keep-sorted end
    ;

  inherit (import ./common.nix { inherit config lib self; })
    # keep-sorted start
    ifId
    ifKey
    ifName
    ifsNft
    netdev
    network
    peers
    proposals
    table
    # keep-sorted end
    ;

  cfg = config.presets.swanctl-gfw;

in
{
  options.presets.swanctl-gfw.enableClient = mkEnableOption "";

  config = mkIf cfg.enableClient (
    mkMerge (
      [
        {
          networking.firewall.extraForwardRules = ''
            iifname @wan_enabled_ifs oifname { ${ifsNft peers} } accept
          '';

          environment.systemPackages = [ pkgs.strongswan ];
        }
      ]
      ++ (map (
        peer:
        let
          id = toString (ifId peer);

          ts = [
            "::/0"
            "0.0.0.0/0"
          ];
        in
        {

          networking.hosts = {
            "${peer.serverIPv4}" = [ "${peer.host}.xfrm.internal" ];
            "${peer.serverIPv6}" = [ "${peer.host}.xfrm.internal" ];
          };

          systemd.network = {
            config.routeTables.${ifName peer} = table peer;
            netdevs.${ifKey peer} = netdev peer;
            networks.${ifKey peer} = network peer [
              "${peer.clientIPv4}/30"
              "${peer.clientIPv6}/126"
            ];
          };

          services.strongswan-swanctl = {
            enable = true;
            swanctl.connections.${peer.host} = {
              inherit proposals;
              remote_addrs = [ peer.remote ];
              local = config.presets.swanctl.local;
              remote.${peer.host} = {
                auth = "pubkey";
                id = "${peer.host}.rvf6.com";
                cacerts = config.presets.swanctl.cacerts;
              };
              children.${peer.host} = {
                start_action = "trap|start";
                esp_proposals = proposals;
                set_mark_out = "65536";
                local_ts = ts;
                remote_ts = ts;
              };
              encap = peer.encap;
              mobike = false;
              version = 2;
              if_id_in = id;
              if_id_out = id;
            };
          };

        }
      ) peers)
    )
  );

}
