{
  # keep-sorted start
  config,
  lib,
  self,
  # keep-sorted end
  ...
}:
let
  inherit (lib)
    # keep-sorted start
    elem
    length
    unique
    # keep-sorted end
    ;

  hosts = map (peer: peer.host) self.data.swanctl-gfw;

  uniqueHosts = length hosts == length (unique hosts);

  selfHosted = elem config.networking.hostName hosts;

in
{
  imports = [
    # keep-sorted start
    ./client.nix
    ./server.nix
    # keep-sorted end
  ];

  config.assertions = [
    {
      assertion = uniqueHosts;
      message = "presets.swanctl-gfw: peer hosts in data/swanctl-gfw.nix must be unique";
    }
    {
      assertion = !config.presets.swanctl-gfw.enableServer || selfHosted;
      message = "presets.swanctl-gfw: ${config.networking.hostName} must be listed in data/swanctl-gfw.nix to run the server";
    }
  ];
}
