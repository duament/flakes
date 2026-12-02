{
  config,
  lib,
  pkgs,
  sysConfig,
  ...
}:
let
  cfg = config.presets.cert;

  ca = sysConfig.sops.secrets."pki/ca".path;
  openssl = "${pkgs.openssl}/bin/openssl";

  openssl-conf = pkgs.runCommand "openssl-conf" { } ''
    install -Dm644 ${pkgs.openssl.out}/etc/ssl/openssl.cnf $out
    sed -i '/^\[openssl_init\]/a engines=engine_section' $out
    cat <<EOT >> $out
    [engine_section]
    pkcs11 = pkcs11_section
    [pkcs11_section]
    engine_id = pkcs11
    dynamic_path = ${pkgs.libp11}/lib/engines/pkcs11.so
    MODULE_PATH = ${pkgs.opensc}/lib/opensc-pkcs11.so
    init = 0
    EOT
  '';

  openssl-p11 = pkgs.writeShellApplication {
    name = "openssl-p11";
    text = ''
      export OPENSSL_CONF=${openssl-conf}
      exec ${openssl} "$@"
    '';
  };

  sign-cert = pkgs.writers.writePython3Bin "sign-cert" { } ''
    import argparse
    import os
    import subprocess
    import sys
    from pathlib import Path

    OPENSSL = '${openssl}'  # noqa: E501
    ENGINE_CONF = '${openssl-conf}'
    YKMAN = '${pkgs.yubikey-manager}/bin/ykman'  # noqa: E501
    CA = '${ca}'
    DOMAIN = 'rvf6.com'

    USAGES = {
        'sign-server': 'server',
        'sign-client': 'client',
        'sign-client-p12': 'client',
    }


    def prefix(name):
        return name.split('@', 1)[0].split('.', 1)[0]


    def openssl(*args, pkcs11=False):
        env = {**os.environ, 'OPENSSL_CONF': ENGINE_CONF} if pkcs11 else None
        subprocess.run([OPENSSL, *args], check=True, env=env)


    def bundle(out, *parts):
        with open(out, 'wb') as f:
            for part in parts:
                f.write(Path(part).read_bytes())


    def ensure_key(name):
        key = f'{name}.key'
        if not Path(key).exists():
            openssl('ecparam', '-out', key, '-name', 'secp384r1', '-genkey')
        if not Path(f'{name}-pkcs8-key').exists():
            openssl(
                'pkcs8', '-topk8',
                '-in', key,
                '-out', f'{name}-pkcs8-key',
                '-nocrypt',
            )
        return key


    def create(names, usage, filename, days):
        key = ensure_key(filename)

        if usage == 'client':
            subject = f'/CN={names[0]}/emailAddress={names[0]}'
            san = f'email:{names[0]}'
            for name in names[1:]:
                san += f',email:{name}'
        elif usage == 'server':
            subject = f'/CN={names[0]}'
            san = f'DNS:{names[0]}'
            for name in names[1:]:
                san += f',DNS:{name}'
        else:
            raise ValueError(f'invalid usage: {usage}')

        openssl(
            'req', '-new', '-key', key, '-out', f'{filename}.csr', '-sha384',
            '-subj', subject,
            '-addext', 'basicConstraints = critical, CA:FALSE',
            '-addext', f'subjectAltName = {san}',
            '-addext', f'extendedKeyUsage = critical, {usage}Auth',
        )

        if not Path('ybk.crt').exists():
            subprocess.run(
                [YKMAN, 'piv', 'certificates', 'export', '9c', 'ybk.crt'],
                check=True,
            )
        openssl(
            'x509', '-req', '-engine', 'pkcs11',
            '-CAkeyform', 'engine', '-CAkey', 'slot_0-id_2',
            '-in', f'{filename}.csr', '-CA', 'ybk.crt',
            '-days', f'{days}', '-out', f'{filename}.crt',
            '-sha384', '-copy_extensions', 'copy',
            pkcs11=True,
        )

        if not Path('ca').exists():
            subprocess.run(['cp', CA, 'ca'], check=True)
        bundle(f'{filename}-bundle', f'{filename}.crt', 'ybk.crt', 'ca')


    def main():
        prog = Path(sys.argv[0]).name
        usage = USAGES.get(prog)
        parser = argparse.ArgumentParser(
            prog=prog,
            description='Issue a certificate signed by the YubiKey CA.',
        )
        parser.add_argument(
            'names', nargs='+',
            help='certificate names, domains or emails',
        )
        parser.add_argument('-d', '--days', type=int, default=3650)
        args = parser.parse_args()
        if usage is None:
            parser.error(f'unsupported command: {prog}')
        if len(args.names) == 1 and usage == 'client' and '@' not in args.names[0]:
            args.names[0] += f'@{DOMAIN}'
        if len(args.names) == 1 and usage == 'server' and '.' not in args.names[0]:
            args.names[0] += f'.{DOMAIN}'

        filename = prefix(args.names[0])

        create(args.names, usage, filename, args.days)

        if prog == 'sign-client':
            openssl(
                'pkcs8', '-topk8',
                '-in', f'{filename}.key',
                '-out', f'{filename}.key.p8',
                '-nocrypt',
            )
        elif prog == 'sign-client-p12':
            bundle(f'{filename}-bundle.crt', f'{filename}.crt', 'ybk.crt', CA)
            openssl(
                'pkcs12', '-export',
                '-out', f'{filename}.p12',
                '-inkey', f'{filename}.key',
                '-in', f'{filename}-bundle.crt',
                '-legacy',
            )


    if __name__ == '__main__':
        main()
  '';

  cert-scripts = pkgs.symlinkJoin {
    name = "cert-scripts";
    paths = [ sign-cert ];
    postBuild = ''
      for script in sign-server sign-client sign-client-p12; do
        ln -s $out/bin/sign-cert $out/bin/$script
      done
    '';
  };
in
{
  options = {
    presets.cert.enable = lib.mkEnableOption "Enable cert signing scripts";
  };

  config = lib.mkIf cfg.enable {
    home.packages = [
      # keep-sorted start
      cert-scripts
      openssl-p11
      # keep-sorted end
    ];
  };
}
