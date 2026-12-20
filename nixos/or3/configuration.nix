{
  config,
  lib,
  self,
  ...
}:
let
  musicDir = "/var/lib/music";

  # Start of the current month (Asia/Taipei, UTC+8 without DST) as a Unix timestamp.
  # MetricsQL allows arbitrary expressions after the `@` / comparison operator.
  monthStartExpr = lib.strings.trim ''
    (
      (
        floor((now() + timezone_offset("Asia/Taipei")) / 86400)
        - (day_of_month(now() + timezone_offset("Asia/Taipei")) - 1)
      ) * 86400
      - timezone_offset("Asia/Taipei")
    )
  '';
in
{
  presets.nogui.enable = true;
  presets.spire.metricsClient.enable = true;

  sops.defaultSopsFile = ./secrets.yaml;
  sops.secrets = {
    "syncthing/cert".owner = config.services.syncthing.user;
    "syncthing/key".owner = config.services.syncthing.user;
    "cache" = { };
    "wireguard_key".owner = "systemd-network";
    "keycloak/database" = { };
    "vouch-prom/jwt" = { };
    "vouch-prom/client" = { };
    "grafana/oidc" = { };
    "grafana/secret_key" = { };
    mastodon.owner = "mastodon";
    "vouch-music/jwt" = { };
    "vouch-music/client" = { };
    "telegram-alerts-bot/token" = { };
    "telegram-alerts-bot/chat-id" = { };
  };

  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;

  networking.hostName = "or3";
  networking.hosts = {
    "fd64::1" = [ "t430.rvf6.com" ];
  };

  presets.wireguard.wg0 = {
    enable = true;
    mtu = 1320;
  };

  home-manager.users.rvfg = import ./home.nix;

  users.groups."music" = { };
  systemd.tmpfiles.rules = [
    "d ${musicDir} 2770 root music -"
    "a ${musicDir} - - - - d:g::rwx"
  ];
  systemd.services.syncthing.serviceConfig.SupplementaryGroups = [ "music" ];
  systemd.services.navidrome.serviceConfig.SupplementaryGroups = [ "music" ];

  services.syncthing = {
    enable = true;
    openDefaultPorts = true;
    cert = config.sops.secrets."syncthing/cert".path;
    key = config.sops.secrets."syncthing/key".path;
    settings = {
      devices = self.data.syncthing.devices;
      folders = lib.recursiveUpdate (lib.getAttrs [ "music" ] self.data.syncthing.folders) {
        music.path = musicDir;
      };
    };
  };

  services.navidrome = {
    enable = true;
    settings = {
      MusicFolder = musicDir;
      Address = "[::1]";
      Port = 4533;
      ReverseProxyWhitelist = "::1/128";
    };
  };

  services.harmonia.cache = {
    enable = true;
    signKeyPaths = [ config.sops.secrets.cache.path ];
    settings.bind = "[::1]:5000";
  };

  services.keycloak = {
    enable = true;
    database.passwordFile = config.sops.secrets."keycloak/database".path;
    settings = {
      hostname = "https://id.rvf6.com";
      http-host = "[::1]";
      http-port = 6000;
      proxy-headers = "xforwarded";
      http-enabled = true;
    };
  };
  systemd.services.keycloak.environment.JAVA_OPTS_APPEND =
    "-Djava.net.preferIPv4Stack=false -Djava.net.preferIPv6Addresses=true";

  services.victoriametrics = {
    enable = true;
    listenAddress = "[::1]:8428";
    extraOptions = [
      "-enableTCP6"
      "-retentionPeriod=6M"
    ];
    prometheusConfig.scrape_configs = map (host: {
      job_name = "telegraf-${host}";
      scheme = "https";
      tls_config = {
        ca_file = "/run/spiffe-victoriametrics/svid_bundle.pem";
        cert_file = "/run/spiffe-victoriametrics/svid.pem";
        key_file = "/run/spiffe-victoriametrics/svid_key.pem";
        server_name = self.data.dns.${host}.fqdn;
      };
      static_configs = [
        {
          targets = [ "${if host == "or3" then "[::1]" else self.data.dns.${host}.fqdn}:9317" ];
          labels.instance = host;
        }
      ];
    }) self.data.spire.metricsHosts;
  };

  services.prometheus.alertmanager = {
    enable = true;
    listenAddress = "[::1]";
    configuration = {
      route.receiver = "telegram";
      receivers = [
        {
          name = "telegram";
          telegram_configs = [
            {
              bot_token_file = "$CREDENTIALS_DIRECTORY/telegram-bot-token";
              chat_id_file = "$CREDENTIALS_DIRECTORY/telegram-chat-id";
            }
          ];
        }
      ];
    };
  };
  systemd.services.alertmanager.serviceConfig.LoadCredential = [
    "telegram-bot-token:${config.sops.secrets."telegram-alerts-bot/token".path}"
    "telegram-chat-id:${config.sops.secrets."telegram-alerts-bot/chat-id".path}"
  ];

  services.vmalert.instances."" = {
    enable = true;
    settings = {
      "datasource.url" = "http://${config.services.victoriametrics.listenAddress}";
      "notifier.url" = [
        "http://[::1]:${toString config.services.prometheus.alertmanager.port}"
      ];
      "evaluationInterval" = "1m";
      "httpListenAddr" = "[::1]:8880";
      "enableTCP6" = true;
    };
    rules = {
      groups = [
        {
          name = "hosts";
          interval = "1m";
          rules = [
            {
              alert = "HostDiskUsageHigh";
              expr = ''max by (instance, device, fstype) (disk_used_percent{instance!="nl", fstype!~"erofs|efivarfs|tmpfs|devtmpfs|overlay|squashfs|ramfs"}) > 90'';
              for = "5m";
              labels.severity = "critical";
              annotations = {
                summary = "{{ $labels.instance }} disk {{ $labels.device }} usage exceeds 90%";
                description = ''{{ $labels.instance }} device {{ $labels.device }} ({{ $labels.fstype }}) usage is {{ printf "%.2f" $value }}%.'';
              };
            }
            {
              alert = "NlDiskFreeLow";
              expr = ''min by (instance, device, fstype) (disk_free{instance="nl", fstype!~"erofs|efivarfs|tmpfs|devtmpfs|overlay|squashfs|ramfs"}) < 20 * 1024 * 1024 * 1024'';
              for = "5m";
              labels.severity = "critical";
              annotations = {
                summary = "nl disk {{ $labels.device }} free space is below 20G";
                description = "nl device {{ $labels.device }} ({{ $labels.fstype }}) has {{ $value | humanize1024 }}B free, below 20GiB.";
              };
            }
            {
              alert = "HostCpuUsageHigh";
              expr = ''100 - cpu_usage_idle{cpu="cpu-total"} > 90'';
              for = "5m";
              labels.severity = "critical";
              annotations = {
                summary = "{{ $labels.instance }} CPU usage exceeds 90% for 5m";
                description = ''{{ $labels.instance }} CPU usage has been above 90% for 5 minutes, current value is {{ printf "%.2f" $value }}%.'';
              };
            }
            {
              alert = "HostMonthlyTrafficHigh";
              expr = ''
                sum by (instance) (
                  sum_over_time(
                    (
                      (
                        increase(net_bytes_recv{interface=~"en.*"}[5m])
                        + increase(net_bytes_sent{interface=~"en.*"}[5m])
                      )
                      if (
                        timestamp(net_bytes_recv{interface=~"en.*"})
                        >= ${monthStartExpr}
                      )
                    ) [31d:5m]
                  )
                ) > 400 * 1024 * 1024 * 1024
              '';
              labels.severity = "warning";
              annotations = {
                summary = "{{ $labels.instance }} primary NIC monthly traffic exceeds 400G";
                description = "{{ $labels.instance }} primary NIC (en*) monthly upload + download traffic is {{ $value | humanize1024 }}B, exceeding 400GiB.";
              };
            }
            {
              alert = "HostSystemdServiceFailed";
              expr = ''systemd_units_active_code{active="failed"} > 0'';
              "for" = "5m";
              labels.severity = "critical";
              annotations = {
                summary = "{{ $labels.instance }} systemd service {{ $labels.name }} has been failed for 5m";
                description = "{{ $labels.instance }} systemd unit {{ $labels.name }} has been in failed state (load={{ $labels.load }}, sub={{ $labels.sub }}) for 5 minutes.";
              };
            }
          ];
        }
      ];
    };
  };
  systemd.services.vmalert = {
    wants = [
      "victoriametrics.service"
      "alertmanager.service"
    ];
    after = [
      "victoriametrics.service"
      "alertmanager.service"
    ];
  };

  services.grafana = {
    enable = true;
    provision = {
      enable = true;
      dashboards.settings.providers = [
      ];
      datasources.settings.datasources = [
        {
          name = "Prometheus";
          type = "prometheus";
          url = "http://${config.services.victoriametrics.listenAddress}";
        }
      ];
    };
    settings = {
      security = {
        admin_email = "i@rvf6.com";
        secret_key = "$__file{/run/credentials/grafana.service/secret_key}";
      };
      server = {
        protocol = "socket";
        socket = "/run/grafana/grafana.sock";
        root_url = "https://graf.rvf6.com";
      };
      auth = {
        login_maximum_inactive_lifetime_duration = "1h";
        disable_login_form = true;
      };
      "auth.generic_oauth" = {
        name = "Keycloak";
        enabled = true;
        allow_sign_up = false;
        auto_login = true;
        client_id = "graf";
        client_secret = "$__file{/run/credentials/grafana.service/oidc}";
        scopes = "openid profile email";
        auth_url = "https://id.rvf6.com/realms/rvfg/protocol/openid-connect/auth";
        token_url = "https://id.rvf6.com/realms/rvfg/protocol/openid-connect/token";
        api_url = "https://id.rvf6.com/realms/rvfg/protocol/openid-connect/userinfo";
        signout_redirect_url = "https://id.rvf6.com/realms/rvfg/protocol/openid-connect/logout";
        tls_skip_verify_insecure = false;
        tls_client_ca = "/etc/ssl/certs/ca-bundle.crt";
        use_pkce = true;
        skip_org_role_sync = true;
      };
      users.default_theme = "system";
    };
  };
  systemd.services.grafana.serviceConfig.LoadCredential = [
    "oidc:${config.sops.secrets."grafana/oidc".path}"
    "secret_key:${config.sops.secrets."grafana/secret_key".path}"
  ];

  services.mastodon = {
    enable = true;
    configureNginx = true;
    localDomain = "m.rvf6.com";
    smtp = {
      createLocally = false;
      fromAddress = "mastodon@rvf6.com";
    };
    extraConfig = {
      OIDC_ENABLED = "true";
      OIDC_DISPLAY_NAME = "Keycloak";
      OIDC_DISCOVERY = "true";
      OIDC_ISSUER = "https://id.rvf6.com/realms/rvfg";
      OIDC_AUTH_ENDPOINT = "https://id.rvf6.com/realms/rvfg/.well-known/openid-configuration";
      OIDC_SCOPE = "openid,profile,email";
      OIDC_UID_FIELD = "preferred_username";
      OIDC_CLIENT_ID = "mastodon";
      OIDC_REDIRECT_URI = "https://m.rvf6.com/auth/auth/openid_connect/callback";
      OIDC_SECURITY_ASSUME_EMAIL_IS_VERIFIED = "true";
    };
    extraEnvFiles = [ config.sops.secrets.mastodon.path ];
    streamingProcesses = 3;
  };
  services.nginx.virtualHosts.${config.services.mastodon.localDomain} = {
    quic = true;
    http3 = true;
    extraConfig = ''
      add_header Alt-Svc 'h3=":$server_port"; ma=86400';
    '';
  };

  presets.restic = {
    enable = true;
    enablePg = true;
    exclude = [
      "/persist/var/lib/grafana/plugins"
      "/persist/var/lib/mastodon/public-system/cache"
      "/persist/var/lib/music"
      "/persist/var/lib/prometheus2"
      "/persist/var/lib/private/victoriametrics"
    ];
  };

  presets.vouch = {
    prom = {
      settings.vouch.port = 2001;
      jwtSecretFile = config.sops.secrets."vouch-prom/jwt".path;
      clientSecretFile = config.sops.secrets."vouch-prom/client".path;
    };
    music = {
      settings.vouch.port = 2002;
      jwtSecretFile = config.sops.secrets."vouch-music/jwt".path;
      clientSecretFile = config.sops.secrets."vouch-music/client".path;
    };
  };

  presets.nginx = {
    enable = true;
    virtualHosts = {
      "music.rvf6.com".locations =
        let
          proxy_address = with config.services.navidrome.settings; "http://${Address}:${toString Port}";
        in
        {
          "/" = {
            proxyPass = proxy_address;
            extraConfig = "proxy_set_header Remote-User $auth_resp_x_vouch_user;";
          };
          "~ ^/(rest|share)".proxyPass = proxy_address;
        };
      "cache.rvf6.com".locations."/".proxyPass =
        "http://${config.services.harmonia.cache.settings.bind}/";
      "id.rvf6.com".locations."/" = {
        proxyPass = with config.services.keycloak.settings; "http://${http-host}:${toString http-port}/";
        extraConfig = ''
          proxy_buffers 4 256k;
          proxy_buffer_size 128k;
          proxy_busy_buffers_size 256k;
        '';
      };
      "prom.rvf6.com".locations."/".proxyPass =
        "http://${config.services.victoriametrics.listenAddress}/";
      "graf.rvf6.com".locations."/".proxyPass =
        "http://unix:${config.services.grafana.settings.server.socket}:/";
    };
  };
  systemd.services.nginx.serviceConfig.SupplementaryGroups = [ "grafana" ];
}
