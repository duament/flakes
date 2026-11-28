{ self, ... }:
{

  presets.nogui.enable = true;
  presets.disko = {
    enable = true;
    biosBoot = true;
  };
  presets.swanctl-gfw.enableServer = true;

  sops.defaultSopsFile = ./secrets.yaml;
  sops.secrets = {
    "pki/ca".mode = "0444";
    "pki/ybk".mode = "0444";
    "pki/de1-bundle" = { };
    "pki/de1-pkcs8-key" = { };
  };

  boot.kernel.sysctl = {
    "net.core.wmem_max" = 33554432;
    "net.ipv4.tcp_wmem" = "4096 65536 33554432";
  };

  networking.hostName = "de1";

  systemd.network.networks."10-ens3" = {
    name = "ens3";
    address = [
      "${self.data.dns.de1.ipv6}/64"
      "${self.data.dns.de1.ipv4}/24"
    ];
    dns = [
      "2001:4860:4860::8888"
      "2606:4700:4700::1111"
      "8.8.8.8"
      "1.1.1.1"
    ];
    networkConfig.IPv6AcceptRA = false;
    routes = [
      {
        Gateway = "2401:1da0:22::1";
        GatewayOnLink = true;
      }
      {
        Gateway = "62.84.174.1";
        GatewayOnLink = true;
      }
    ];
  };

  home-manager.users.rvfg = import ./home.nix;

  presets.nginx.enable = true;
}
