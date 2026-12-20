{
  config,
  inputs,
  lib,
  pkgs,
  self,
  ...
}:
with lib;
{
  nixpkgs.overlays = [ self.overlays.default ];

  nix = {
    settings = {
      experimental-features = [
        "nix-command"
        "flakes"
        "auto-allocate-uids"
        "cgroups"
      ];
      substituters = [
        "https://nix-community.cachix.org"
        "https://rvfg.cachix.org"
      ];
      trusted-public-keys = [
        "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
        "rvfg.cachix.org-1:Y4KBTduWzzLGMyy/SQPkzXuHiYeeaIFszIQI0kA59lQ="
      ];
      trusted-users = [ "deploy" ];
      flake-registry = "/etc/nix/registry.json";
      auto-allocate-uids = mkDefault true;
      use-cgroups = mkDefault true;
      nix-path = [ "nixpkgs=${inputs.nixpkgs}" ];
      max-substitution-jobs = 32;
    };
    gc = {
      automatic = true;
      options = "--delete-older-than 14d";
      dates = "weekly";
    };
    channel.enable = false;
    registry.nixpkgs.flake = inputs.nixpkgs;
  };

  environment.systemPackages = with pkgs; [
    # keep-sorted start
    bandwhich
    compsize
    conntrack-tools
    dig
    lsof
    tcpdump
    # keep-sorted end
  ];

  boot = {
    loader = {
      systemd-boot.editor = mkDefault false;
      timeout = mkDefault 2;
      efi.efiSysMountPoint = mkDefault "/efi";
    };
    kernelPackages = pkgs.linuxPackages_latest;
    kernel.sysctl = {
      "net.core.default_qdisc" = "fq_codel";
      "net.ipv4.tcp_congestion_control" = "bbr";
      "net.core.rmem_max" = mkDefault 16777216;
      "net.core.wmem_max" = mkDefault 16777216;
      "net.core.rmem_default" = mkDefault 262144;
      "net.core.wmem_default" = mkDefault 262144;
      "net.ipv4.tcp_rmem" = mkDefault "4096 262144 16777216";
      "net.ipv4.tcp_wmem" = mkDefault "4096 65536 16777216";
      "net.ipv4.tcp_slow_start_after_idle" = mkDefault 0;
    };
    tmp.useTmpfs = mkDefault true;
  };

  system.etc.overlay.enable = mkIf (!config.boot.isContainer) (mkDefault true);
  system.nixos-init.enable = mkIf (!config.boot.isContainer) (mkDefault true);

  networking = {
    useNetworkd = true;
    firewall = {
      allowedTCPPorts = [ 22 ];
      filterForward = true;
      logRefusedConnections = false;
      pingLimit = "20/second";
    };
    nftables = {
      enable = mkDefault true;
      flushRuleset = false;
      preCheckRuleset = "sed '/^include/d' -i ruleset.conf";
    };
  };
  systemd.network.networks = lib.mkIf config.networking.useDHCP {
    "99-ethernet-default-dhcp" = {
      dhcpV6Config.UseDelegatedPrefix = false;
      networkConfig.IPv6AcceptRA = true;
    };
    "99-wireless-client-dhcp" = {
      dhcpV6Config.UseDelegatedPrefix = false;
      networkConfig.IPv6AcceptRA = true;
    };
  };

  security.acme.defaults.dnsResolver = mkDefault "1.1.1.1:53";

  time.timeZone = "Asia/Taipei";

  i18n.defaultLocale = "C.UTF-8";

  users.mutableUsers = false;
  users.defaultUserShell = pkgs.fish;

  home-manager = {
    extraSpecialArgs = {
      inherit self;
      sysConfig = config;
    };
    useGlobalPkgs = true;
    useUserPackages = true;
  };

  programs.fish.enable = true;

  services.dbus.implementation = "broker";
  services.nscd.enableNsncd = true;

  services.openssh = {
    enable = mkDefault true;
    hostKeys = [
      {
        path = "/etc/ssh/ssh_host_ed25519_key";
        type = "ed25519";
      }
      {
        path = "/etc/ssh/ssh_host_mldsa44_ed25519_key";
        type = "mldsa44-ed25519";
      }
    ];
    settings = {
      PermitRootLogin = "no";
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      AuthenticationMethods = "publickey";
      AllowUsers = [
        "rvfg"
        "deploy"
      ];
      KexAlgorithms = [
        "mlkem768x25519-sha256"
        "sntrup761x25519-sha512"
      ];
      Ciphers = [
        "chacha20-poly1305@openssh.com"
        "aes256-gcm@openssh.com"
      ];
      Macs = [
        "hmac-sha2-512-etm@openssh.com"
        "umac-128-etm@openssh.com"
      ];
    };
    knownHosts =
      builtins.listToAttrs (
        map (host: {
          name = host;
          value = {
            hostNames = [ "${host}.rvf6.com" ];
            publicKey = self.data.sshPub."${host}";
          };
        }) (self.data.sshPub.hosts ++ self.data.sshPub.rootHosts)
      )
      // {
        "github" = {
          hostNames = [ "github.com" ];
          publicKey = self.data.sshPub.github;
        };
      };
  };

  services.postgresql.package = mkOverride 900 pkgs.postgresql_18;

  systemd.services.systemd-importd.environment.SYSTEMD_IMPORT_BTRFS_QUOTA = "0";

  sops =
    let
      sops-install-secrets =
        inputs.sops-nix.packages.${pkgs.stdenv.targetPlatform.system}.sops-install-secrets;
    in
    {
      package = sops-install-secrets.overrideAttrs (prev: {
        patches = (prev.patches or [ ]) ++ [
          ../sops-nix.patch
        ];
        vendorHash = "sha256-TUidjTXyf+Twz3EPrEvWvpPXauBBeKNpOjZEA27wIng=";
      });
      age = {
        keyFile = "/persist/key.txt";
        sshKeyPaths = [ "/persist/etc/ssh/ssh_host_ed25519_key" ];
      };
    };

  system.stateVersion = "25.11";
}
