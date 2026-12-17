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
    if [[ -e "${spiffeDir}/.initialized" ]]; then
      if ${pkgs.systemd}/bin/systemctl is-active --quiet telegraf.service; then
        ${pkgs.systemd}/bin/systemctl reload telegraf.service
      fi
    fi
    : > "${spiffeDir}/.initialized"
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

  telegrafBase = {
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
      };
    };
  };
in
{
  options = {
    presets.metrics = {
      enable = mkEnableOption "export server metrics";

      transport = mkOption {
        type = types.enum [
          "plain"
          "mtls"
        ];
        default = "mtls";
        description = ''
          How the telegraf prometheus_client endpoint is exposed:
          - "plain": listen on [::1]:9273 and proxy via nginx <host>.rvf6.com/metrics (ACME TLS, no client auth)
          - "mtls": listen on [::]:9317 with SPIFFE X.509-SVID mTLS (SPIRE)
        '';
      };

      allowedClientDNSNames = mkOption {
        type = types.listOf types.str;
        default = [ (self.data.dns.${self.data.spire.scraperHost}.fqdn) ];
        description = "Client certificate DNS SAN allowlist for mtls transport (checked by telegraf tls_allowed_dns_names).";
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

    (mkIf cfg.enable telegrafBase)

    (mkIf (cfg.enable && cfg.transport == "plain") {
      services.telegraf.extraConfig.outputs.prometheus_client = {
        listen = "[::1]:9273";
        metric_version = 2;
        path = "/metrics";
      };

      services.nginx.virtualHosts."${config.networking.hostName}.rvf6.com".locations."/metrics" = {
        proxyPass = "http://${config.services.telegraf.extraConfig.outputs.prometheus_client.listen}";
      };
    })

    (mkIf (cfg.enable && cfg.transport == "mtls") {
      services.telegraf.extraConfig.outputs.prometheus_client = {
        listen = "[::]:9317";
        metric_version = 2;
        path = "/metrics";
        tls_cert = "${spiffeDir}/svid.pem";
        tls_key = "${spiffeDir}/svid_key.pem";
        tls_allowed_cacerts = [ "${spiffeDir}/svid_bundle.pem" ];
        tls_allowed_dns_names = cfg.allowedClientDNSNames;
        tls_min_version = "TLS13";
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
          ExecStopPost = "-${pkgs.coreutils}/bin/rm -f ${spiffeDir}/.initialized";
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
