{
  config,
  lib,
  self,
}:
let
  inherit (lib)
    concatStringsSep
    filter
    head
    optionalAttrs
    ;

  peers = self.data.swanctl-gfw;

  # this host's peer entry, it must be listed exactly once (see default.nix)
  serverPeer = head (filter (peer: peer.host == config.networking.hostName) peers);

  ifId = peer: peer.id + 16;

  ifName = peer: "xfrm-${peer.host}";

  ifKey = peer: "25-${ifName peer}";

  # route table, also used as firewall mark
  table = peer: 1024 + ifId peer;

  # convert interfaces in peers to nft set format (without { })
  ifsNft = peers: concatStringsSep ", " (map (peer: ''"${ifName peer}"'') peers);

  netdev = peer: {
    netdevConfig = {
      Name = ifName peer;
      Kind = "xfrm";
    }
    // optionalAttrs (peer ? mtu) { MTUBytes = peer.mtu; };
    xfrmConfig = {
      InterfaceId = ifId peer;
      Independent = true;
    };
  };

  network = peer: address: {
    name = ifName peer;
    inherit address;
    routes = [
      {
        Source = "0.0.0.0/0";
        Table = ifName peer;
      }
      {
        Source = "::/0";
        Table = ifName peer;
      }
    ];
  };

  proposals = [
    "aes256gcm16-prfsha384-curve25519-ke1_mlkem768"
  ];

  pkcs8 = host: config.sops.secrets."pki/${host}-pkcs8-key".path;

  proxyPort = 8000;

in
{
  inherit
    # keep-sorted start
    ifId
    ifKey
    ifName
    ifsNft
    netdev
    network
    peers
    pkcs8
    proposals
    proxyPort
    serverPeer
    table
    # keep-sorted end
    ;
}
