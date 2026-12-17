{
  config,
  lib,
  pkgs,
  data,
  ...
}:
let
  ports = config.kp2pml30.server.ports;
  tun = data.network.tunnel;
  common = import ./common.nix data;
  inherit (data.mail)
    domain
    accounts
    reserved
    internal
    dkim
    ;

  address = local: "${local}@${domain}";
  secrets = "/run/secrets/mail";
  keys = "/run/mail-keys";
  inherit (config.kp2pml30.server) hooks;

  localParts =
    lib.attrNames accounts ++ lib.concatMap (a: a.aliases) (lib.attrValues accounts) ++ reserved.names;

  inboxOnly = acc: acc.inbox-only or false;
  extraTrusted = config.kp2pml30.server.mail-trusted;
  trustedSenders =
    name: acc:
    lib.concatMap (t: map address ([ t ] ++ accounts.${t}.aliases)) (acc.trusted or [ ])
    ++ extraTrusted.${name} or [ ];
  sieveList = xs: "[${lib.concatMapStringsSep ", " (x: ''"${x}"'') xs}]";
  sep = config.mailserver.hierarchySeparator;
  storage = config.mailserver.storage.path;
  # Dovecot right names; `doveadm acl` does not take IMAP letters
  ownerRights = "lookup read write write-seen write-deleted insert post expunge create delete admin";
  # Observers may set keywords, but not \Seen or \Deleted, so the owner's view stays as it was
  shares =
    acc:
    map (name: {
      inherit name;
      rights = "lookup read write write-seen write-deleted expunge";
    }) (acc.readers or [ ])
    ++ map (name: {
      inherit name;
      rights = "lookup read write";
    }) (acc.observers or [ ]);
in
{
  assertions = [
    {
      assertion = config.kp2pml30.server.tunnel == "host";
      message = "mail host receives and sends through the tunnel";
    }
    {
      assertion = accounts ? ${reserved.owner};
      message = "mail: reserved owner ${reserved.owner} is not an account";
    }
    {
      assertion = lib.length (lib.unique localParts) == lib.length localParts;
      message = "mail: local parts must be unique across accounts, aliases and reserved";
    }
    {
      assertion = lib.all (n: lib.elem n localParts) internal;
      message = "mail: internal names an address that is not served";
    }
    {
      assertion = lib.all (
        n:
        let
          names = map (s: s.name) (shares accounts.${n});
        in
        lib.unique names == names && lib.all (r: r != n && accounts ? ${r}) names
      ) (lib.attrNames accounts);
      message = "mail: readers and observers must be distinct other accounts";
    }
    {
      assertion = lib.all (acc: !(inboxOnly acc && acc.tag-suspect or false)) (lib.attrValues accounts);
      message = "mail: inbox-only and tag-suspect each bring their own sieve script";
    }
    {
      assertion = lib.all (
        name:
        let
          acc = accounts.${name} or { };
        in
        trustedSenders name acc != [ ]
        ->
          acc.tag-suspect or false
          && lib.all (t: accounts ? ${t}) (acc.trusted or [ ])
          && lib.all (t: builtins.match ''[^"\\@]+@[^"\\@]+'' t != null) (extraTrusted.${name} or [ ])
      ) (lib.attrNames accounts ++ lib.attrNames extraTrusted);
      message = "mail: trusted senders need tag-suspect, accounts in trusted and plain addresses in mail-trusted";
    }
  ];

  mailserver = {
    enable = true;
    stateVersion = 5;
    inherit (common) fqdn;
    # vdsina's PTR, shared with everything else it hosts
    sendingFqdn = domain;
    domains = [ domain ];
    openFirewall = false;

    accounts = lib.mapAttrs' (
      name: acc:
      lib.nameValuePair (address name) (
        {
          aliases = map address (acc.aliases ++ lib.optionals (name == reserved.owner) reserved.names);
        }
        // (
          if inboxOnly acc then
            {
              # Never verifies, so neither IMAP nor submission accepts this account;
              # the hooks master login still does
              hashedPassword = "!";
              # Canceling the implicit keep skips the global after script that files spam into Junk
              sieveScript = ''
                require "fileinto";
                fileinto "INBOX";
              '';
            }
          else
            {
              hashedPasswordFile = "${secrets}/${name}.hash";
            }
            // lib.optionalAttrs (acc.tag-suspect or false) {
              # A sender can add a header that claims a pass, never remove ours: trust needs no other
              # DMARC result anywhere. Keeping implicitly leaves spam to the global after script
              sieveScript = ''
                require ["imap4flags", "relational", "comparator-i;ascii-numeric"];
                if allof (
                  header :count "eq" :comparator "i;ascii-numeric" "from" "1",
                  address :is "from" ${sieveList (trustedSenders name acc)},
                  header :contains "Authentication-Results" "dmarc=pass",
                  not header :contains "Authentication-Results" [
                    "dmarc=fail", "dmarc=temperror", "dmarc=permerror", "dmarc=none"
                  ]
                ) {
                } elsif anyof (
                  header :contains "Authentication-Results" "dmarc=fail",
                  header :is "X-Rspamd-Action" [ "add header", "rewrite subject" ]
                ) {
                  addflag "suspect";
                }
              '';
            }
        )
      )
    ) accounts;

    # Applies on port 25 only; submissions has its own restrictions
    rejectRecipients = map address internal;

    x509.useACMEHost = common.fqdn;

    # Implicit TLS only; clients reach these over the tailnet (trusted interface)
    listeners = {
      imap.enable = false;
      imaps.enable = true;
      pop3.enable = false;
      pop3s.enable = false;
      submission.enable = false;
      submissions.enable = true;
      manageSieve.enable = true;
    };

    dkim.domains.${domain}.selectors.${dkim.selector}.keyFile = "${keys}/dkim-mail.key";

    storage = {
      uid = data.uids.virtualMail;
      gid = data.gids.virtualMail;
    };
  };

  services.postfix.settings.main = {
    # Port 25 is public; logins belong on submissions, which re-enables this
    smtpd_sasl_auth_enable = lib.mkForce false;
    smtp_bind_address = tun.nanopi-m5.ipv4;
    smtp_bind_address6 = tun.nanopi-m5.ipv6;
    # Receivers are strictest about IPv6 senders (PTR, reputation)
    smtp_address_preference = "ipv4";
    # Behind vdsina's DNAT: an MX pointing there is this host
    proxy_interfaces = "${data.network.machines.vdsina.ipv4}, [${data.network.machines.vdsina.ipv6}]";
  };

  # A PTR lookup of a container's address takes 15 s, longer than Zulip waits for the handshake
  services.postfix.submissionsOptions.smtpd_peername_lookup = "no";

  # Spamhaus & co refuse queries arriving through public resolvers
  services.knot-resolver = {
    enable = true;
    settings.network.listen = [
      {
        interface = [ "127.0.0.1" ];
        port = data.mail.resolver-port;
        kind = "dns";
      }
    ];
  };
  # The system resolver is set in ../tunnel.nix
  networking.resolvconf.useLocalResolver = false;
  services.rspamd.locals."options.inc".text = ''
    dns {
      nameserver = ["127.0.0.1:${toString data.mail.resolver-port}"];
    }
  '';

  users.users.redis-rspamd.uid = data.uids.redis-rspamd;
  users.groups.redis-rspamd.gid = data.gids.redis-rspamd;
  users.users.knot-resolver.uid = data.uids.knot-resolver;
  users.groups.knot-resolver.gid = data.gids.knot-resolver;
  users.users.postfix-tlspol.uid = data.uids.postfix-tlspol;
  users.groups.postfix-tlspol.gid = data.gids.postfix-tlspol;
  users.users.acme.uid = data.uids.acme;
  users.groups.acme.gid = data.gids.acme;

  security.acme = {
    acceptTerms = true;
    defaults.email = "kp2pml30@gmail.com";
    certs.${common.fqdn}.listenHTTP = ":${toString ports.mail-acme}";
  };

  networking.firewall.interfaces.${tun.interface}.allowedTCPPorts = common.publicPorts ++ [
    ports.mail-acme
  ];

  # /run/secrets is root-only; hand rspamd its own copy
  systemd.services.mail-keys = {
    description = "Install mail secrets for their consumers";
    wantedBy = [ "multi-user.target" ];
    requires = [ "decrypt-secrets.service" ];
    after = [ "decrypt-secrets.service" ];
    before = [ "rspamd.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      install -d -m 0711 ${keys}
      install -m 0400 -o rspamd -g rspamd ${secrets}/dkim-mail.key ${keys}/dkim-mail.key
    ''
    # A missing hooks secret must not take mail down with it
    + lib.optionalString hooks ''
      if [ -e ${secrets}/hooks-master.passwd ]; then
        install -m 0400 -o dovecot2 -g dovecot2 ${secrets}/hooks-master.passwd ${keys}/hooks-master.passwd
      fi
    '';
  };
  systemd.services.rspamd = {
    requires = [ "mail-keys.service" ];
    after = [ "mail-keys.service" ];
  };
  systemd.services.dovecot = {
    requires = [ "mail-keys.service" ];
    after = [ "mail-keys.service" ];
  };

  services.dovecot2.settings = lib.mkMerge [
    {
      # Every protocol, or LMTP and ManageSieve scripts could write into others' mailboxes via `shared.`
      mail_plugins.acl = true;
      "protocol imap".mail_plugins.imap_acl = true;
      acl_driver = "vfile";
      # Master logins act as the account, not as the master user
      acl_user = "%{user}";
      # Only `doveadm acl` and SETACL fill it; mail-shares rebuilds it from dotfiles-private data/mail.toml
      acl_sharing_map."dict file".path = "${storage}/shared-mailboxes.db";
      "namespace shared" = {
        type = "shared";
        separator = sep;
        # The domain's dots would split a full address into hierarchy levels
        prefix = "shared${sep}$username${sep}";
        # Matches the userdb home, without looking it up
        mail_path = "${storage}/%{owner_user | domain}/%{owner_user | username}/mail";
        mail_index_private_path = "~/shared/%{owner_user | username}";
        subscriptions = false;
        list = "children";
      };
    }
    # `<account>*hooks` logs into any account with the hooks service's own password,
    # over IMAP from this host only: SASL for submission and ManageSieve share this auth
    (lib.mkIf hooks {
      auth_master_user_separator = "*";
      "protocol imap"."passdb master" = {
        driver = "passwd-file";
        passwd_file_path = "${keys}/hooks-master.passwd";
        master = true;
        # Only for accounts the next passdb knows
        result_success = "continue";
        # Not ::1: webmail logs in from there on behalf of tailnet users
        fields.allow_nets = "127.0.0.1/32";
      };
    })
  ];

  # Every account is visited so readers dropped from dotfiles-private data/mail.toml lose access
  systemd.services.mail-shares = {
    description = "Share INBOXes with the readers dotfiles-private data/mail.toml lists";
    wantedBy = [ "multi-user.target" ];
    requires = [ "dovecot.service" ];
    after = [ "dovecot.service" ];
    path = [ config.services.dovecot2.package ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      set -o pipefail
    ''
    + lib.concatStrings (
      lib.mapAttrsToList (
        name: acc:
        let
          owner = lib.escapeShellArg (address name);
          mailbox = lib.escapeShellArg "shared${sep}${name}${sep}INBOX";
          keep = map (s: "user=${address s.name}") (shares acc);
        in
        # Once a dovecot-acl file exists, the owner's implicit full rights are gone
        lib.optionalString (shares acc != [ ]) ''
          doveadm acl set -u ${owner} INBOX owner ${ownerRights}
        ''
        + lib.concatMapStrings (s: ''
          doveadm acl set -u ${owner} INBOX ${lib.escapeShellArg "user=${address s.name}"} ${s.rights}
          doveadm mailbox subscribe -u ${lib.escapeShellArg (address s.name)} ${mailbox}
        '') (shares acc)
        + ''
          doveadm -f tab -h acl get -u ${owner} INBOX | cut -f1 | while read -r id; do
            case "$id" in
              ${lib.concatMapStringsSep "|" lib.escapeShellArg (keep ++ [ "owner" ])}) ;;
              user=*)
                doveadm acl delete -u ${owner} INBOX "$id"
                doveadm mailbox unsubscribe -u "''${id#user=}" ${mailbox} || true
                ;;
            esac
          done
        ''
      ) accounts
    );
  };

  # The HTTP-01 challenge arrives over the tunnel
  systemd.services."acme-order-renew-${common.fqdn}" = {
    wants = [ "tunnel-keys.service" ];
    after = [ "tunnel-keys.service" ];
  };
}
