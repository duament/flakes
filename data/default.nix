{ inputs, lib, ... }:
rec {
  dns = import ./dns.nix;
  spire = import ./spire.nix { inherit dns; };
  nftChinaIP = import ./nft-china-ip.nix { inherit inputs lib; };
  sops = import ./sops.nix;
  sshPub = import ./ssh-pubkeys.nix;
  syncthing = import ./syncthing.nix;
  systemdHarden = import ./systemd-harden.nix;
  tailscale = import ./tailscale.nix;
  ublockOriginSettings = import ./ublock-origin-settings.nix;
  wg0 = import ./wg0.nix;
  swanctl-gfw = import ./swanctl-gfw.nix { inherit dns; };

  ef = "enfla" + "me.cn";
}
