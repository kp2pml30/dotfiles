{
  config,
  data,
  ...
}:
let
  common = import ./common.nix data;
  inherit (common) fqdn;
  tls = ''
    [
      'ssl' => [
        'peer_name' => '${fqdn}',
        'verify_peer' => true,
      ],
    ]'';
in
{
  services.roundcube = {
    enable = true;
    hostName = fqdn;
    extraConfig = ''
      // ::1, so the hooks master login (127.0.0.1 only) is out of reach
      $config['imap_host'] = 'ssl://[::1]:993';
      $config['imap_conn_options'] = ${tls};
      $config['smtp_host'] = 'ssl://127.0.0.1:465';
      $config['smtp_conn_options'] = ${tls};
      $config['username_domain'] = '${data.mail.domain}';

      $config['use_https'] = true;
      $config['session_samesite'] = 'Strict';
      $config['ip_check'] = true;
      // Compose recovery copies drafts into localStorage; the server keeps them in Drafts anyway
      $config['compose_save_localstorage'] = false;
      // Remote images would land in the browser cache under their own sites' headers
      $config['show_images'] = 0;
      $config['dont_override'] = ['compose_save_localstorage', 'show_images'];
    '';
  };

  # Nothing else on this host takes 443, which nix/server/firewall.nix opens on every interface
  boot.kernel.sysctl."net.ipv6.ip_nonlocal_bind" = 1;
  services.nginx.virtualHosts.${fqdn} = {
    enableACME = false;
    useACMEHost = fqdn;
    forceSSL = false;
    onlySSL = true;
    # MagicDNS points ${fqdn} here
    listen = [
      {
        addr = "[${data.network.tailnet.nanopi-m5}]";
        port = 443;
        ssl = true;
      }
    ];
    # Attachments and contact photos would otherwise stay in the browser cache for hours
    locations."~* \\.php(/|$)".extraConfig = ''
      fastcgi_hide_header Cache-Control;
      fastcgi_hide_header Expires;
      fastcgi_hide_header Pragma;
      fastcgi_hide_header Last-Modified;
      add_header Cache-Control "no-store" always;
      add_header Clear-Site-Data $roundcube_clear_site_data always;
      add_header Set-Cookie $roundcube_clear_cookie always;
    '';
  };
  # On logout, the login form and an expired session, so a closed tab is wiped by the next login.
  # "cookies" would clear the whole registrable domain; Roundcube expires its session ones itself,
  # but the Elastic dark mode cookie lasts a year
  services.nginx.commonHttpConfig = ''
    map "$arg__task:$arg__err" $roundcube_clear_site_data {
      ~^log(in|out):  '"cache", "storage"';
      ~:session$      '"cache", "storage"';
      default         "";
    }
    map $roundcube_clear_site_data $roundcube_clear_cookie {
      ""       "";
      default  "colorMode=; Path=/; Max-Age=0; Secure; SameSite=Strict";
    }
  '';

  users.users.nginx.extraGroups = [ config.security.acme.certs.${fqdn}.group ];

  users.users.roundcube.uid = data.uids.roundcube;
  users.groups.roundcube.gid = data.gids.roundcube;
}
