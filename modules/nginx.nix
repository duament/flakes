{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib)
    # keep-sorted start
    mkEnableOption
    mkIf
    mkOption
    optionalString
    optionals
    types
    # keep-sorted end
    ;

  cfg = config.presets.nginx;
  mtls = cfg.mtlsVerify;

  HSTSLine = ''add_header Strict-Transport-Security "max-age=63072000; includeSubDomains; preload" always;'';
  AltSvcH3Line = ''add_header Alt-Svc 'h3=":$server_port"; ma=86400';'';

  defaultPolicyType = types.submodule {
    options = {
      allowedEmails = mkOption {
        type = types.listOf types.str;
        default = [ "*@rvf6.com" ];
        example = [
          "*@rvf6.com"
          "alice@example.com"
        ];
        description = ''
          Allowed email addresses. Each entry is either an exact address
          (`alice@rvf6.com`) or a domain wildcard (`*@rvf6.com`).
          Matching is done against the `emailAddress` RDN in
          `$ssl_client_s_dn` (RFC2253), not against the SAN.
        '';
      };

      allowedCommonNames = mkOption {
        type = types.listOf types.str;
        default = [ ];
        example = [ "router.rvf6.com" ];
        description = ''
          Allowed exact common names. Matches the `CN` RDN in
          `$ssl_client_s_dn`. Wildcards are not supported here.
        '';
      };

      allowedFingerprints = mkOption {
        type = types.listOf types.str;
        default = [ ];
        example = [ "264758c032174a727a27497a55180bcb3851392f" ];
        description = ''
          Allowed client certificate SHA1 fingerprints, in the format
          printed by `$ssl_client_fingerprint` (40 hex digits, no colons).
        '';
      };

      allowAnyClientCertificate = mkOption {
        type = types.bool;
        default = false;
        description = ''
          Allow any client certificate that passes chain verification,
          regardless of subject. Use with care.
        '';
      };

      extraDnRegexes = mkOption {
        type = types.listOf types.str;
        default = [ ];
        description = ''
          Additional PCRE patterns matched against `$ssl_client_s_dn`.
          Patterns are matched case-insensitively and are neither escaped nor
          anchored automatically; they must include their own anchoring or
          unescaped-comma boundaries.
        '';
      };
    };
  };

  overridePolicyType = types.submodule {
    options = {
      allowedEmails = mkOption {
        type = types.nullOr (types.listOf types.str);
        default = null;
        description = "Override the default allowed email list. `[]` disables email rules.";
      };

      allowedCommonNames = mkOption {
        type = types.nullOr (types.listOf types.str);
        default = null;
        description = "Override the default allowed common names. `[]` disables CN rules.";
      };

      allowedFingerprints = mkOption {
        type = types.nullOr (types.listOf types.str);
        default = null;
        description = "Override the default allowed fingerprints. `[]` disables fingerprint rules.";
      };

      allowAnyClientCertificate = mkOption {
        type = types.nullOr types.bool;
        default = null;
        description = "Override the default allow-any setting.";
      };

      extraDnRegexes = mkOption {
        type = types.nullOr (types.listOf types.str);
        default = null;
        description = "Override the default extra DN regex list.";
      };
    };
  };

  mtlsPolicyFor =
    name: _:
    let
      override = mtls.policies.${name} or null;
      pick =
        field:
        if override != null && override.${field} != null then
          override.${field}
        else
          mtls.defaultPolicy.${field};
    in
    {
      allowedEmails = pick "allowedEmails";
      allowedCommonNames = pick "allowedCommonNames";
      allowedFingerprints = pick "allowedFingerprints";
      allowAnyClientCertificate = pick "allowAnyClientCertificate";
      extraDnRegexes = pick "extraDnRegexes";
    };

  mtlsPolicies = builtins.mapAttrs mtlsPolicyFor cfg.selfSignedVirtualHosts;

  selfSignedHostNames = builtins.attrNames cfg.selfSignedVirtualHosts;
  mtlsIndex = lib.listToAttrs (
    lib.imap0 (index: name: {
      name = name;
      value = index;
    }) selfSignedHostNames
  );
  mtlsHosts = lib.imap0 (index: name: {
    inherit name index;
    policy = mtlsPolicies.${name};
  }) selfSignedHostNames;

  selfSignedDefaults = {
    forceSSL = true;
    quic = cfg.quic;
    http3 = cfg.quic;
    kTLS = true;
    sslCertificate = config.sops.secrets."pki/rvf6.com.crt".path;
    sslCertificateKey = config.sops.secrets."pki/rvf6.com.key".path;
    sslTrustedCertificate = config.sops.secrets."pki/all-ca".path;
  };

  nginxVar = name: "$" + name;
  nginxRegex =
    regex:
    lib.replaceStrings
      [
        "\\"
        "\""
      ]
      [
        "\\\\"
        "\\\""
      ]
      regex;

  escapeDnValue =
    value:
    lib.replaceStrings
      [
        "\\"
        ","
        "+"
        "\""
        "<"
        ">"
        ";"
      ]
      [
        "\\\\"
        "\\,"
        "\\+"
        "\\\""
        "\\<"
        "\\>"
        "\\;"
      ]
      value;

  mkDnRule =
    attribute: valueRegex: ''(?<!\\)(?:^|[,+])${attribute}=${valueRegex}(?:(?<!\\),|(?<!\\)\+|$)'';

  wildcardEmailLocal = ''(?:[A-Za-z0-9._%+-]|\\[+])+'';

  mkEmailValueRegex =
    pattern:
    if lib.hasPrefix "*@" pattern then
      wildcardEmailLocal + "@" + lib.escapeRegex (lib.removePrefix "*@" pattern)
    else
      lib.escapeRegex (escapeDnValue pattern);

  mkEmailRule = pattern: mkDnRule "emailAddress" (mkEmailValueRegex pattern);
  mkCnRule = cn: mkDnRule "CN" (lib.escapeRegex (escapeDnValue cn));

  dnRulesFor =
    policy:
    map mkEmailRule policy.allowedEmails
    ++ map mkCnRule policy.allowedCommonNames
    ++ policy.extraDnRegexes;

  mkMtlsMaps =
    { index, policy, ... }:
    if policy.allowAnyClientCertificate then
      ""
    else
      let
        base = "presets_nginx_mtls_${toString index}";
        dnRules = dnRulesFor policy;
        hasDn = dnRules != [ ];
        hasFp = policy.allowedFingerprints != [ ];
        dnMap = optionalString hasDn ''
          map $ssl_client_s_dn ${nginxVar (base + "_dn")} {
            default 0;
            ${lib.concatMapStringsSep "\n" (rule: ''"~*${nginxRegex rule}" 1;'') dnRules}
          }
        '';
        fpMap = optionalString hasFp ''
          map $ssl_client_fingerprint ${nginxVar (base + "_fp")} {
            default 0;
            ${lib.concatMapStringsSep "\n" (fp: ''"${lib.toLower fp}" 1;'') policy.allowedFingerprints}
          }
        '';
        combinedMap = optionalString (hasDn && hasFp) ''
          map "${nginxVar (base + "_dn")}:${nginxVar (base + "_fp")}" ${nginxVar (base + "_ok")} {
            default 0;
            "0:1" 1;
            "1:0" 1;
            "1:1" 1;
          }
        '';
      in
      lib.concatStringsSep "\n" (
        builtins.filter (s: s != "") [
          dnMap
          fpMap
          combinedMap
        ]
      );

  mtlsMaps = optionalString mtls.enable (lib.concatMapStringsSep "\n" mkMtlsMaps mtlsHosts);

  mtlsCheckLines =
    {
      index,
      policy,
      settings,
    }:
    let
      base = "presets_nginx_mtls_${toString index}";
      dnRules = dnRulesFor policy;
      hasDn = dnRules != [ ];
      hasFp = policy.allowedFingerprints != [ ];
      identityCheck =
        if policy.allowAnyClientCertificate then
          ""
        else if hasDn && hasFp then
          "if (${nginxVar (base + "_ok")} = 0) { return 403; }"
        else if hasDn then
          "if (${nginxVar (base + "_dn")} = 0) { return 403; }"
        else if hasFp then
          "if (${nginxVar (base + "_fp")} = 0) { return 403; }"
        else
          "return 403;";
    in
    ''
      ssl_verify_depth ${toString mtls.verifyDepth};
      ${optionalString (mtls.sendCACertificateList && settings.sslTrustedCertificate != null) ''
        ssl_client_certificate ${settings.sslTrustedCertificate};
      ''}
      if ($ssl_client_verify != SUCCESS) { return 403; }
      ${identityCheck}
      ${optionalString mtls.normalizeErrors ''
        error_page 495 496 =403 @presets_nginx_mtls_denied;
        location @presets_nginx_mtls_denied {
          internal;
          return 403;
        }
      ''}
    '';

  mkSelfSignedVirtualHost =
    name: value:
    let
      settings = selfSignedDefaults // value;
      index = mtlsIndex.${name};
      policy = mtlsPolicies.${name};
    in
    settings
    // {
      extraConfig = ''
        ssl_verify_client on;
        ${optionalString mtls.enable (mtlsCheckLines {
          inherit index policy settings;
        })}
        ${optionalString (value ? "extraConfig") value.extraConfig}
        ${HSTSLine}
        ${optionalString cfg.quic AltSvcH3Line}
      '';
    };

  domainPattern = ''[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)*'';
  localPattern = "[A-Za-z0-9._%+-]+";
  isEmailPattern =
    pattern:
    if lib.hasPrefix "*@" pattern then
      builtins.match ''\*@${domainPattern}'' pattern != null
    else
      builtins.match "${localPattern}@${domainPattern}" pattern != null;

  isFingerprint = fp: builtins.match "[0-9a-fA-F]{40}" fp != null;

  unknownPolicyHosts = builtins.filter (name: !(builtins.elem name selfSignedHostNames)) (
    builtins.attrNames mtls.policies
  );

  allPolicies = builtins.attrValues mtlsPolicies;
  allEmails = lib.concatMap (policy: policy.allowedEmails) allPolicies;
  allCommonNames = lib.concatMap (policy: policy.allowedCommonNames) allPolicies;
  allFingerprints = lib.concatMap (policy: policy.allowedFingerprints) allPolicies;

  invalidEmails = builtins.filter (email: !(isEmailPattern email)) allEmails;
  invalidCommonNames = builtins.filter (cn: lib.hasInfix "*" cn) allCommonNames;
  invalidFingerprints = builtins.filter (fp: !(isFingerprint fp)) allFingerprints;
  manualVerifyHosts = builtins.filter (
    name: lib.hasInfix "ssl_verify_client" (cfg.selfSignedVirtualHosts.${name}.extraConfig or "")
  ) selfSignedHostNames;
in
{
  options = {
    presets.nginx.enable = mkEnableOption "Nginx template";

    presets.nginx.useACMEHost = mkOption {
      type = with types; nullOr str;
      default = null;
    };

    presets.nginx.quic = mkOption {
      type = types.bool;
      default = true;
      description = "Enable HTTP/3 and reserve UDP 443 for preset virtual hosts.";
    };

    presets.nginx.virtualHosts = mkOption {
      type = with types; attrsOf attrs;
      default = { };
    };

    presets.nginx.selfSignedVirtualHosts = mkOption {
      type = with types; attrsOf attrs;
      default = { };
    };

    presets.nginx.mtlsVerify = {
      enable = mkOption {
        type = types.bool;
        default = true;
        description = ''
          Enforce a client certificate identity allowlist for
          `selfSignedVirtualHosts`. Client certificate chain verification
          (`ssl_verify_client on`) is always enabled; setting this to false
          keeps the previous behaviour of accepting any certificate signed by
          the configured CA.
        '';
      };

      verifyDepth = mkOption {
        type = types.ints.unsigned;
        default = 1;
        description = "`ssl_verify_depth` used for client certificate verification.";
      };

      normalizeErrors = mkOption {
        type = types.bool;
        default = true;
        description = ''
          Map missing or untrusted client certificate errors (495/496) to 403
          instead of nginx's default 400.
        '';
      };

      sendCACertificateList = mkOption {
        type = types.bool;
        default = false;
        description = ''
          Also emit `ssl_client_certificate` with the vhost's trusted CA file.
          This sends the list of acceptable CA names to clients and can help
          browsers select the correct client certificate.
        '';
      };

      defaultPolicy = mkOption {
        type = defaultPolicyType;
        default = { };
        description = ''
          Default identity policy for `selfSignedVirtualHosts`. The default
          allows any email address in the `rvf6.com` domain.
        '';
      };

      policies = mkOption {
        type = types.attrsOf overridePolicyType;
        default = { };
        description = ''
          Per-vhost identity policy overrides. Keys must exist in
          `selfSignedVirtualHosts`. A field set to null inherits the default;
          an empty list disables that rule for the vhost.
        '';
      };
    };
  };

  config = mkIf cfg.enable {
    assertions = [
      {
        assertion = unknownPolicyHosts == [ ];
        message = "presets.nginx.mtlsVerify.policies contains unknown selfSignedVirtualHosts: ${lib.concatStringsSep ", " unknownPolicyHosts}";
      }
      {
        assertion = invalidEmails == [ ];
        message = "presets.nginx.mtlsVerify has invalid allowedEmails entries: ${lib.concatStringsSep ", " invalidEmails}";
      }
      {
        assertion = invalidCommonNames == [ ];
        message = "presets.nginx.mtlsVerify.allowedCommonNames must be exact names without '*': ${lib.concatStringsSep ", " invalidCommonNames}";
      }
      {
        assertion = invalidFingerprints == [ ];
        message = "presets.nginx.mtlsVerify.allowedFingerprints must be 40 hex digits: ${lib.concatStringsSep ", " invalidFingerprints}";
      }
      {
        assertion =
          !mtls.enable
          || builtins.all (
            name: (selfSignedDefaults // cfg.selfSignedVirtualHosts.${name}).sslTrustedCertificate != null
          ) selfSignedHostNames;
        message = "presets.nginx.mtlsVerify requires sslTrustedCertificate for all selfSignedVirtualHosts.";
      }
      {
        assertion = manualVerifyHosts == [ ];
        message = "Do not set ssl_verify_client manually in selfSignedVirtualHosts.extraConfig: ${lib.concatStringsSep ", " manualVerifyHosts}";
      }
    ];

    networking.firewall = {
      allowedTCPPorts = [
        # keep-sorted start numeric=yes
        80
        443
        # keep-sorted end
      ];
      allowedUDPPorts = optionals cfg.quic [ 443 ];
    };

    security.acme.acceptTerms = true;
    security.acme.defaults.email = "le@rvf6.com";

    services.nginx = {
      enable = true;
      package = pkgs.nginxMainline;
      recommendedBrotliSettings = true;
      recommendedGzipSettings = true;
      recommendedOptimisation = true;
      recommendedProxySettings = true;
      recommendedTlsSettings = true;
      appendHttpConfig = ''
        access_log syslog:server=unix:/dev/log;
      '';
      commonHttpConfig = mtlsMaps;
      virtualHosts =
        builtins.mapAttrs (
          name: value:
          {
            forceSSL = true;
            enableACME = cfg.useACMEHost == null;
            inherit (cfg) useACMEHost;
            quic = cfg.quic;
            http3 = cfg.quic;
            kTLS = true;
          }
          // value
          // {
            extraConfig = ''
              ${optionalString (value ? "extraConfig") value.extraConfig}
              ${HSTSLine}
              ${optionalString cfg.quic AltSvcH3Line}
            '';
          }
        ) cfg.virtualHosts
        // builtins.mapAttrs mkSelfSignedVirtualHost cfg.selfSignedVirtualHosts;
    };

    presets.nginx.virtualHosts."${config.networking.hostName}.rvf6.com" = {
      default = true;
      reuseport = true;
    };
  };
}
