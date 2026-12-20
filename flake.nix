{
  description = "My NixOS configuration";

  inputs = {
    nixpkgs.url = "github:duament/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";

    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    preservation.url = "github:nix-community/preservation";

    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    treefmt-nix = {
      url = "github:numtide/treefmt-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    chn-cidr-list = {
      url = "github:fernvenue/chn-cidr-list";
      flake = false;
    };

    dnsmasq-china-list = {
      url = "github:felixonmars/dnsmasq-china-list";
      flake = false;
    };
  };

  outputs =
    inputs@{ self, nixpkgs, ... }:
    let
      data = import ./data {
        inherit inputs;
        inherit (nixpkgs) lib;
      };
    in
    inputs.flake-utils.lib.eachSystem
      [
        "aarch64-linux"
        "x86_64-linux"
      ]
      (
        system:
        let
          pkgs = import nixpkgs { inherit system; };

          nom-suffix = "--log-format internal-json -v |& ${pkgs.nix-output-monitor}/bin/nom --json";

          deploy-script = pkgs.writeShellApplication {
            name = "deploy";
            text = ''
              if [ $# -ge 2 ]; then
                ARGS=("''${@:2}")
              else
                ARGS=(switch)
              fi

              if [ $# -eq 0 ] || [ "$1" == "." ]; then
                exec sudo nixos-rebuild --flake . "''${ARGS[@]}" ${nom-suffix}
              else
                exec nixos-rebuild --flake .#"$1" --target-host deploy@"$1" --sudo --use-substitutes "''${ARGS[@]}" ${nom-suffix}
              fi
            '';
          };

          deploy-lan-script = pkgs.writeShellApplication {
            name = "deploy-lan";
            text = ''
              if [ $# -ge 2 ]; then
                ARGS=("''${@:2}")
              else
                ARGS=(switch)
              fi

              exec nixos-rebuild --flake .#"$1" --target-host deploy@"$1" --sudo "''${ARGS[@]}" ${nom-suffix}
            '';
          };

          update-script = pkgs.writeShellApplication {
            name = "update";
            text = ''
              nix flake update
              direnv reload

              TOKEN_FILE_PATH="/run/secrets/rendered/nvchecker-github-token.toml"
              args=()
              if [[ -f "$TOKEN_FILE_PATH" ]]; then
                args=("-k" "$TOKEN_FILE_PATH")
              fi
              cd pkgs
              ${pkgs.nvfetcher}/bin/nvfetcher "''${args[@]}"

              for filename in *; do
                extra_script="$filename"/update.py
                [[ -f "$extra_script" ]] && "$extra_script"
                if [[ -f "$filename/enable-nix-update" ]]; then
                  pushd ..
                  ${pkgs.nix-update}/bin/nix-update "$filename" --flake
                  popd
                fi
              done
            '';
          };

          build-script = pkgs.writeShellApplication {
            name = "build";
            text = ''
              if [ $# -eq 0 ]; then
                HOST="$(${pkgs.inetutils}/bin/hostname)"
              else
                HOST="$1"
              fi
              exec ${pkgs.nix-output-monitor}/bin/nom build .#nixosConfigurations."$HOST".config.system.build.toplevel
            '';
          };

          sops = pkgs.sops.overrideAttrs (prev: {
            src = pkgs.fetchFromGitHub {
              owner = "getsops";
              repo = "sops";
              rev = "0acf1154f793361270a3833435984457e333af73";
              hash = "sha256-++ou/3BTqDMEm+kC1hEK7CsHH8Fn7tTCSboE/HYOmSc=";
            };
            vendorHash = "sha256-8TChY4NGp9q/IzA7QcNIerQ4t/TDIZLekHrTjvwVqjc=";
          });
          sopsWithPlugins = sops.withAgePlugins (p: with p; [ age-plugin-yubikey ]);

          sopsWrapper = pkgs.writeShellApplication {
            name = "sops";
            text = ''
              DIR="''${XDG_RUNTIME_DIR:-/tmp}/age-yubikey"
              mkdir -p "$DIR"
              chmod 700 "$DIR"
              trap 'rm -rf "$DIR"' EXIT
              ${pkgs.lib.getExe pkgs.age-plugin-yubikey} -i > "$DIR/id"
              export SOPS_AGE_KEY_FILE="$DIR/id"
              ${sopsWithPlugins}/bin/sops --config ${pkgs.writeText "sops-config" data.sops.configText} "$@"
            '';
          };

          treefmtEval = inputs.treefmt-nix.lib.evalModule pkgs ./treefmt.nix;
          treefmtWrapper = treefmtEval.config.build.wrapper;
        in
        {
          formatter = treefmtWrapper;

          packages = import ./pkgs pkgs;

          devShells.default = pkgs.mkShell {
            packages = [
              # keep-sorted start
              build-script
              deploy-lan-script
              deploy-script
              sopsWrapper
              treefmtWrapper
              update-script
              # keep-sorted end
            ];
          };

          apps.gen-known-hosts = {
            type = "app";
            program =
              let
                hosts = data.sshPub.hosts ++ data.sshPub.rootHosts;
                known_hosts = pkgs.writeText "ssh_known_hosts" (
                  builtins.concatStringsSep "" (map (host: "${host}.rvf6.com ${data.sshPub.${host}}\n") hosts)
                );
              in
              (pkgs.writeShellScript "gen-known-hosts" ''
                echo ${known_hosts}
              '').outPath;
          };
        }
      )
    // {
      inherit data;
      sources = import ./pkgs/_sources/generated.nix;

      overlays.default = final: _prev: import ./pkgs final;

      nixosModules.myModules = import ./modules;
      nixosModules.myHomeModules = import ./home-modules;

      nixosConfigurations = builtins.mapAttrs (
        k: v: import (./nixos + "/${k}") { inherit inputs nixpkgs self; }
      ) (builtins.readDir ./nixos);

      homeConfigurations = builtins.mapAttrs (
        k: v: import (./home + "/${k}") { inherit inputs nixpkgs self; }
      ) (builtins.readDir ./home);

    };
}
