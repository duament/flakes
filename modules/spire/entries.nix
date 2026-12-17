{
  config,
  lib,
  pkgs,
  self,
  ...
}:
let
  inherit (lib)
    concatMapStringsSep
    concatStringsSep
    escapeShellArg
    makeBinPath
    mkIf
    ;
  cfg = config.presets.spire.server;
  spire = self.data.spire;

  entryCalls = concatMapStringsSep "\n" (
    e:
    concatStringsSep " " (
      [
        "sync_entry"
        (escapeShellArg e.parentID)
        (escapeShellArg e.spiffeID)
        (escapeShellArg (concatStringsSep "," e.dnsNames))
      ]
      ++ map escapeShellArg e.selectors
    )
  ) spire.workloadEntries;

  syncScript = pkgs.writeShellScript "spire-sync-entries" ''
    export PATH=${
      makeBinPath [
        pkgs.spire
        pkgs.jq
        pkgs.coreutils
      ]
    }
    set -eu

    SOCKET=/run/spire/server/private/api.sock

    for _ in $(seq 1 120); do
      if [ -S "$SOCKET" ]; then
        break
      fi
      sleep 0.5
    done
    if [ ! -S "$SOCKET" ]; then
      echo "spire-server socket $SOCKET not ready" >&2
      exit 1
    fi

    sync_entry() {
      parent="$1"
      spiffe="$2"
      dns_csv="$3"
      shift 3

      show_json=""
      queried=false
      for _ in $(seq 1 60); do
        if show_json=$(spire-server entry show -socketPath "$SOCKET" -parentID "$parent" -spiffeID "$spiffe" -output json); then
          queried=true
          break
        fi
        sleep 0.5
      done
      if [ "$queried" != true ]; then
        echo "failed to query SPIRE entry parent=$parent spiffe=$spiffe" >&2
        exit 1
      fi

      id=$(printf '%s' "$show_json" | jq -r '.entries[0].id // empty')

      entry_args=(-socketPath "$SOCKET" -parentID "$parent" -spiffeID "$spiffe")
      for selector in "$@"; do
        entry_args+=(-selector "$selector")
      done
      if [ -n "$dns_csv" ]; then
        old_ifs="$IFS"
        IFS=,
        for dns_name in $dns_csv; do
          entry_args+=(-dns "$dns_name")
        done
        IFS="$old_ifs"
      fi

      if [ -z "$id" ]; then
        spire-server entry create "''${entry_args[@]}"
      else
        spire-server entry update -entryID "$id" "''${entry_args[@]}"
      fi
    }

    ${entryCalls}
  '';
in
{
  config = mkIf cfg.enable {
    systemd.services.spire-entries = {
      description = "Sync SPIRE registration entries";
      wantedBy = [ "multi-user.target" ];
      requires = [ "spire-server.service" ];
      after = [ "spire-server.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = syncScript;
      };
    };
  };
}
