{
  config,
  lib,
  pkgs,
  self,
  ...
}:
let
  inherit (lib)
    escapeShellArgs
    getExe
    mkDefault
    mkEnableOption
    mkIf
    mkMerge
    mkOption
    optionalString
    types
    ;
  cfg = config.presets.metrics;
  spiffeDir = "/run/spiffe-telegraf";

  scraper = self.data.dns.${self.data.spire.scraperHost};
  firewallRules =
    optionalString (scraper ? ipv4) ''
      ip saddr { ${scraper.ipv4} } tcp dport 9317 accept
    ''
    + optionalString (scraper ? ipv6) ''
      ip6 saddr { ${scraper.ipv6} } tcp dport 9317 accept
    '';

  # Runs via spiffe-helper's `cmd` after all X.509 files have been written.
  # Always send READY (idempotent when already running) so manual/automatic
  # helper restarts complete, then reload telegraf if it is already active.
  spiffeHelperCmd = pkgs.writeShellScript "spiffe-helper-telegraf-cmd" ''
    set -eu
    ${pkgs.systemd}/bin/systemd-notify --ready || true
    if ${pkgs.systemd}/bin/systemctl is-active --quiet telegraf.service; then
      ${pkgs.systemd}/bin/systemctl reload telegraf.service
    fi
  '';

  spiffeHelperConfig = pkgs.writeText "spiffe-helper-telegraf.hcl" ''
    agent_address = "/run/spire/agent/public/api.sock"
    cert_dir = "${spiffeDir}"
    daemon_mode = true
    cmd = "${spiffeHelperCmd}"
    svid_file_name = "svid.pem"
    svid_key_file_name = "svid_key.pem"
    svid_bundle_file_name = "svid_bundle.pem"
    cert_file_mode = 0644
    key_file_mode = 0640
  '';
in
{
  options = {
    presets.metrics = {
      enable = mkEnableOption "export server metrics";

      allowedClientSPIFFEIDs = mkOption {
        type = types.listOf types.str;
        default = [ (self.data.spire.workloadId self.data.spire.scraperHost "victoriametrics") ];
        description = "Client certificate SPIFFE ID allowlist (checked by telegraf tls_allowed_clients using the URI SAN).";
      };
    };
  };

  config = mkMerge [
    {
      # Controlled by metricsHosts in data/spire.nix
      presets.metrics.enable = mkDefault (
        builtins.elem config.networking.hostName self.data.spire.metricsHosts
      );
    }

    (mkIf cfg.enable {
      services.telegraf = {
        enable = true;
        extraConfig = {
          inputs = {
            cpu = { };
            disk = {
              ignore_fs = [
                "tmpfs"
                "devtmpfs"
                "devfs"
                "overlay"
                "aufs"
                "squashfs"
              ];
              ignore_mount_opts = [ "bind" ];
            };
            diskio = { };
            mem = { };
            net = { };
            processes = { };
            system = { };
            systemd_units = { };
          };
          outputs.prometheus_client = {
            listen = "[::]:9317";
            metric_version = 2;
            path = "/metrics";
            tls_cert = "${spiffeDir}/svid.pem";
            tls_key = "${spiffeDir}/svid_key.pem";
            tls_allowed_cacerts = [ "${spiffeDir}/svid_bundle.pem" ];
            tls_allowed_clients = map (id: "uri:${id}") cfg.allowedClientSPIFFEIDs;
            tls_min_version = "TLS13";
          };
        };
      };

      systemd.services.spiffe-helper-telegraf = {
        description = "SPIFFE helper for telegraf";
        wantedBy = [ "multi-user.target" ];
        requires = [ "spire-agent.service" ];
        after = [ "spire-agent.service" ];
        serviceConfig = {
          User = "root";
          Group = "telegraf";
          RuntimeDirectory = "spiffe-telegraf";
          RuntimeDirectoryMode = "0750";
          RuntimeDirectoryPreserve = "yes";
          Type = "notify";
          NotifyAccess = "all";
          TimeoutStartSec = "60s";
          ExecStart = escapeShellArgs [
            (getExe pkgs.spiffe-helper)
            "-config"
            spiffeHelperConfig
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

      systemd.services.telegraf = {
        wants = [ "spiffe-helper-telegraf.service" ];
        after = [ "spiffe-helper-telegraf.service" ];
        serviceConfig.RestartSec = "10s";
        # Keep retrying if SPIRE is unavailable when the helper start job fails.
        startLimitIntervalSec = 0;
      };

      networking.firewall.extraInputRules = firewallRules;
    })
  ];
}
