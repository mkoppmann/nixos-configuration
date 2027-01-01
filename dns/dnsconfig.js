var REG_INWX = NewRegistrar("inwx");
var DSP_INWX = NewDnsProvider("inwx");

// Apollo’s addresses and web hosts. A flake check compares the file with the
// Nginx virtual hosts.
var apollo = require("./hosts.json");

// Hosts that have address records instead of an alias of their zone.
var noAlias = ["matrix.ncrypt.at"];

// Only Apollo’s ACME account is allowed to get certificates, and only by
// answering over HTTP.
function letsencrypt(ttl) {
  return CAA(
    "@",
    "issue",
    "letsencrypt.org; accounturi=https://acme-v02.api.letsencrypt.org/acme/acct/1884672326; validationmethods=http-01",
    CAA_CRITICAL,
    TTL(ttl)
  );
}

// The MX and DKIM records of the domains with mail at mailbox.org. Their
// MTA-STS policies, which Apollo serves, also read mailbox-org.json.
function mailboxOrg() {
  var mx = require("./mailbox-org.json").map(function (host) {
    return MX("@", 10, host + ".", TTL(10800));
  });
  var dkim = ["mbo0001", "mbo0002", "mbo0003", "mbo0004"].map(function (selector) {
    var label = selector + "._domainkey";
    return CNAME(label, label + ".mailbox.org.");
  });
  return mx.concat(dkim);
}

function webHosts(zone) {
  var records = [A("@", apollo.ipv4), AAAA("@", apollo.ipv6)];
  apollo.hosts.forEach(function (host) {
    if (host.slice(-zone.length - 1) !== "." + zone) {
      return;
    }
    var label = host.slice(0, -zone.length - 1);
    if (noAlias.indexOf(host) === -1) {
      records.push(CNAME(label, zone + "."));
    } else {
      records.push(A(label, apollo.ipv4), AAAA(label, apollo.ipv6));
    }
  });
  return records;
}

D(
  "ncrypt.at",
  REG_INWX,
  DnsProvider(DSP_INWX),
  NAMESERVER_TTL(86400),
  AUTODNSSEC_ON,
  webHosts("ncrypt.at"),
  letsencrypt(1800),
  MX("@", 10, "smtp-in0.prod0.webspace.bz.", TTL(3600)),
  MX("@", 20, "smtp-in1.prod0.webspace.bz.", TTL(3600)),
  TXT("@", "v=spf1 redirect=_spf.web-server.biz", TTL(10800)),
  TXT("prod0.webspacebz._domainkey", "v=DKIM1;k=rsa;p=MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA3vRezTQz50A0afbcwxW0j+NnEIYi2lLAuZh9hFEbRfPnOyONqc9qh7qW9E/F2mTAeTwnil0mfGTGcZMnSWjCg7ljo6AXpHXWv/BqACxKmIe0fuYuP3uS3Q3CmLV0xAFvBlOxXhbIIG0nxkaYMSTSo9MuH94O75zLC6dWFRoHegJVcKEA1GwG6zJKkKzNjGxwllLU7bh/nI6hMHkiksMFCz3GaNbmZk6KVfbyupkajtpPcsWMRDLxmzsAR6S2qAJJKz6x5f5rDvLX4jcNsBdKCsm/N9Wdq7nMtJZ+8I1/+8P2fcljzffg6Z5Tr4abgWlDjWh7cUzZxqFZyDYofUEDSwIDAQAB", TTL(3600)),
  TXT("_dmarc", "v=DMARC1; p=quarantine;", TTL(3600)),
);

D(
  "mkoppmann.at",
  REG_INWX,
  DnsProvider(DSP_INWX),
  NAMESERVER_TTL(86400),
  AUTODNSSEC_ON,
  DefaultTTL(3600),
  webHosts("mkoppmann.at"),
  letsencrypt(10800),
  CNAME("autoconfig", "mailbox.org."),
  mailboxOrg(),
  SRV("_autodiscover._tcp", 0, 0, 443, "mailbox.org."),
  TXT("8b06f93a62a4ad3d9cc9051c19ec963d8f7ade7a", "9ae4340f2cf4cbf617654cb25019fe05b68c3b80"),
  TXT("@", "keybase-site-verification=3mAPitVK7OAQtxqhmhy-A557ptSSm02XSc3ZTVNUbiE", TTL(10800)),
  TXT("@", "v=spf1 include:mailbox.org ~all", TTL(10800)),
  TXT("_dmarc", "v=DMARC1; p=quarantine; rua=mailto:admin@mkoppmann.at"),
  TXT("_mta-sts", "v=STSv1; id=20261115T000000Z;"),
  TXT("_smtp._tls", "v=TLSRPTv1; rua=mailto:admin@mkoppmann.at"),
);

D(
  "cypherpunk.observer",
  REG_INWX,
  DnsProvider(DSP_INWX),
  NAMESERVER_TTL(86400),
  AUTODNSSEC_ON,
  DefaultTTL(3600),
  webHosts("cypherpunk.observer"),
  letsencrypt(10800),
  CNAME("autoconfig", "mailbox.org."),
  mailboxOrg(),
  SRV("_autodiscover._tcp", 0, 0, 443, "mailbox.org."),
  TXT("@", "v=spf1 include:mailbox.org ~all", TTL(10800)),
  TXT("_dmarc", "v=DMARC1; p=quarantine; rua=mailto:mcp@cypherpunk.observer"),
  TXT("_mta-sts", "v=STSv1; id=20261115T000000Z;"),
  TXT("_smtp._tls", "v=TLSRPTv1; rua=mailto:mcp@cypherpunk.observer"),
);
