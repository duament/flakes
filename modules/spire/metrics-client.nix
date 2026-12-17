{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib)
    escapeShellArgs
    getExe
    mkEnableOption
    mkIf
    mkMerge
    ;
  cfg = config.presets.spire.metricsClient;
  certDir = "/run/spiffe-victoriametrics";
  helperConfig = pkgs.writeText "spiffe-helper-victoriametrics.hcl" ''
    agent_address = "/run/spire/agent/public/api.sock"
    cert_dir = "${certDir}"
    daemon_mode = true
    svid_file_name = "svid.pem"
    svid_key_file_name = "svid_key.pem"
    svid_bundle_file_name = "svid_bundle.pem"
    cert_file_mode = 0640
    key_file_mode = 0640
  '';
in
{
  options.presets.spire.metricsClient.enable =
    mkEnableOption "SPIFFE mTLS client for VictoriaMetrics metrics scraper";

  config = mkMerge [
    (mkIf cfg.enable {
      assertions = [
        {
          assertion = config.presets.spire.agent.enable;
          message = "presets.spire.metricsClient.enable requires presets.spire.agent.enable on the same host";
        }
      ];

      users.groups.spiffe-victoriametrics = { };

      systemd.services.spiffe-helper-victoriametrics = {
        description = "SPIFFE helper for VictoriaMetrics";
        wantedBy = [ "multi-user.target" ];
        requires = [ "spire-agent.service" ];
        after = [ "spire-agent.service" ];
        serviceConfig = {
          User = "root";
          Group = "spiffe-victoriametrics";
          RuntimeDirectory = "spiffe-victoriametrics";
          RuntimeDirectoryMode = "0750";
          RuntimeDirectoryPreserve = "yes";
          ExecStart = escapeShellArgs [
            (getExe pkgs.spiffe-helper)
            "-config"
            helperConfig
          ];
          Restart = "always";
          RestartSec = 5;
          ProtectSystem = "strict";
          ProtectHome = true;
          PrivateTmp = true;
          NoNewPrivileges = true;
          RestrictAddressFamilies = [ "AF_UNIX" ];
        };
      };
    })

    (mkIf (cfg.enable && config.services.victoriametrics.enable) {
      systemd.services.victoriametrics.serviceConfig.SupplementaryGroups = [
        "spiffe-victoriametrics"
      ];
    })
  ];
}
