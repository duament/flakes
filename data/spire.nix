{ dns }:
let
  trustDomain = "rvf6.com";
  serverHost = "jp";
  serverAddress = "jp.rvf6.com";
  serverPort = 9443;

  nodeId = host: "spiffe://${trustDomain}/node/${host}";
  workloadId = host: role: "spiffe://${trustDomain}/host/${host}/${role}";
  fqdn = host: dns.${host}.fqdn;

  bundleEndpoint = {
    address = "127.0.0.1";
    port = 7910;
    path = "/spire-bundle/";
  };
  trustBundleUrl = "https://${serverAddress}${bundleEndpoint.path}";

  # Hosts that enable presets.metrics by default (see modules/metrics.nix) and are covered by mTLS
  metricsHosts = [
    # keep-sorted start
    "de1"
    "de2"
    "jp"
    "jp3"
    "nl"
    "or1"
    "or2"
    "or3"
    "sg"
    # keep-sorted end
  ];
  scraperHost = "or3";

  workloadEntries =
    map (host: {
      spiffeID = workloadId host "telegraf";
      parentID = nodeId host;
      selectors = [ "systemd:id:spiffe-helper-telegraf.service" ];
      dnsNames = [ (fqdn host) ];
    }) metricsHosts
    ++ [
      {
        spiffeID = workloadId scraperHost "victoriametrics";
        parentID = nodeId scraperHost;
        selectors = [ "systemd:id:spiffe-helper-victoriametrics.service" ];
        # Authenticated by telegraf via URI SAN (tls_allowed_clients = ["uri:..."]),
        # so no DNS SAN is needed on the scraper SVID.
        dnsNames = [ ];
      }
    ];
in
{
  inherit
    trustDomain
    serverHost
    serverAddress
    serverPort
    nodeId
    workloadId
    fqdn
    bundleEndpoint
    trustBundleUrl
    metricsHosts
    scraperHost
    workloadEntries
    ;

  # Add hosts here before enabling their SPIRE agent. Each host also needs
  # `spire/join-token` in nixos/<host>/secrets.yaml, generated on jp with:
  #   spire-server token generate -spiffeID spiffe://rvf6.com/node/<host> -ttl 3600
  # Notes:
  # - `-ttl` is in seconds (default 600)
  # - copy only the token value from the `Token: <value>` output
  # - join tokens are single-use and expire; if a host loses
  #   /var/lib/spire/agent or its attested node is removed, generate a new
  #   token and update the sops secret
  agentHosts = metricsHosts;
}
