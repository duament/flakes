{
  config,
  lib,
  self,
  ...
}:
let
  inherit (lib)
    concatMapStringsSep
    mkEnableOption
    mkForce
    mkIf
    optionalString
    ;
  cfg = config.presets.spire.server;
  spire = self.data.spire;
  dns = self.data.dns;
  hosts = builtins.attrNames dns;
  v4Hosts = builtins.filter (h: dns.${h} ? ipv4) hosts;
  v6Hosts = builtins.filter (h: dns.${h} ? ipv6) hosts;
in
{
  options.presets.spire.server.enable = mkEnableOption "SPIRE server";

  config = mkIf cfg.enable {
    users.users.spire = {
      isSystemUser = true;
      group = "spire";
    };
    users.groups.spire = { };

    services.postgresql = {
      ensureDatabases = [ "spire" ];
      ensureUsers = [
        {
          name = "spire";
          ensureDBOwnership = true;
        }
      ];
    };

    services.spire.server = {
      enable = true;
      settings = {
        server = {
          trust_domain = spire.trustDomain;
          bind_address = "[::]";
          bind_port = spire.serverPort;
          ca_key_type = "ec-p384";
          jwt_key_type = "ec-p384";
          tls_config.min_tls_version = "VersionTLS13";
          audit_log_enabled = true;
          audit_log_exclude_agent_sync = true;
          # Do not enable prune_attested_nodes_expired_for: join tokens are
          # single-use, so pruning an attested node would require issuing a
          # new token to re-attest the host.
          ca_subject = {
            country = [ "US" ];
            organization = [ "rvf6" ];
            common_name = "SPIRE";
          };
          federation.bundle_endpoint = {
            address = spire.bundleEndpoint.address;
            port = spire.bundleEndpoint.port;
            profile.https_spiffe = { };
          };
        };
        plugins = {
          DataStore.sql.plugin_data = {
            database_type = "postgres";
            # Peer authentication: OS user "spire" matches PostgreSQL role "spire"
            # over the local unix socket.
            connection_string = "dbname=spire user=spire host=/run/postgresql sslmode=disable";
          };
          KeyManager.disk.plugin_data.keys_path = "$STATE_DIRECTORY/keys.json";
          NodeAttestor.join_token.plugin_data = { };
        };
      };
    };

    systemd.services.spire-server = {
      requires = [ "postgresql.target" ];
      after = [ "postgresql.target" ];
      serviceConfig = {
        # Override the nixpkgs module's DynamicUser = true so PostgreSQL peer auth works.
        DynamicUser = mkForce false;
        User = "spire";
        Group = "spire";
      };
    };

    networking.firewall.extraInputRules = ''
      ip  saddr { ${
        concatMapStringsSep ", " (h: dns.${h}.ipv4) v4Hosts
      } } tcp dport ${toString spire.serverPort} accept
    ''
    + optionalString (v6Hosts != [ ]) ''
      ip6 saddr { ${
        concatMapStringsSep ", " (h: dns.${h}.ipv6) v6Hosts
      } } tcp dport ${toString spire.serverPort} accept
    '';
  };
}
