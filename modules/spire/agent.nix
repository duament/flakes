{
  config,
  lib,
  pkgs,
  self,
  ...
}:
let
  inherit (lib)
    mkDefault
    mkEnableOption
    mkIf
    mkMerge
    ;
  cfg = config.presets.spire.agent;
in
{
  options.presets.spire.agent.enable = mkEnableOption "SPIRE agent";

  config = mkMerge [
    {
      # Controlled by agentHosts in data/spire.nix
      presets.spire.agent.enable = mkDefault (
        builtins.elem config.networking.hostName self.data.spire.agentHosts
      );
    }

    (mkIf cfg.enable {
      sops.secrets."spire/join-token" = {
        owner = "spire-agent";
        mode = "0400";
      };

      services.spire.agent = {
        enable = true;
        settings = {
          agent = {
            trust_domain = self.data.spire.trustDomain;
            server_address = self.data.spire.serverAddress;
            server_port = self.data.spire.serverPort;
            socket_path = "/run/spire/agent/public/api.sock";
            join_token_file = config.sops.secrets."spire/join-token".path;
            trust_bundle_path = pkgs.writeText "spire-bundle.pem" (
              builtins.readFile ../../data/spire-bundle.pem
            );
            workload_x509_svid_key_type = "ec-p384";
          };
          plugins = {
            KeyManager.disk.plugin_data.directory = "/var/lib/spire/agent/key";
            NodeAttestor.join_token.plugin_data = { };
            WorkloadAttestor.systemd = { };
            WorkloadAttestor.unix = { };
          };
        };
      };
    })
  ];
}
