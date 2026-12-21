{
  hostConfig,
  inputs,
  lib,
  pkgs,
  self,
  ...
}:
{

  imports = [
    inputs.home-manager.nixosModules.home-manager
    inputs.sops-nix.nixosModules.sops
    self.nixosModules.myModules
  ];

  nixpkgs.flake.source = hostConfig.nixpkgs.flake.source;

  users.allowNoPasswordLogin = true;

  services.openssh.enable = true;

  networking = {
    hostName = "nix";
    useHostResolvConf = false;
  };

  presets.nogui.enable = true;
  presets.users.hashedPasswordFile = null;

  systemd.services.sing-box = {
    serviceConfig = self.data.systemdHarden // {
      PrivateNetwork = false;
      RestrictAddressFamilies = [
        # keep-sorted start
        "AF_INET"
        "AF_INET6"
        "AF_NETLINK"
        "AF_UNIX"
        # keep-sorted end
      ];
      StateDirectory = "sing-box";
      StateDirectoryMode = "0700";
      RuntimeDirectory = "sing-box";
      RuntimeDirectoryMode = "0700";
      ExecStart = [
        ""
        "${lib.getExe pkgs.sing-box} -D \${STATE_DIRECTORY} -C /etc/sing-box run"
      ];
    };
    wantedBy = [ "multi-user.target" ];
  };

  home-manager.users.rvfg = { config, ... }: {

    imports = [
      self.nixosModules.myHomeModules
    ];

    presets.ssh.enable = true;
    presets.git.enable = true;
    presets.python.enable = true;

    programs.cargo.enable = true;
    programs.go = {
      enable = true;
      env.GOPATH = "${config.xdg.dataHome}/go";
    };

    home.packages = with pkgs; [
      # keep-sorted start
      pi-coding-agent
      # keep-sorted end
    ];

  };

}
