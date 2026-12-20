{
  config,
  lib,
  self,
  ...
}:
let
  musicDir = "/var/lib/music";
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
