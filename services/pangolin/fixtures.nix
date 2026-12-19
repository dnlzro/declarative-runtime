# `services.pangolin.runtime` fixtures, shared by the VM test in ./checks.nix
# and by the `pangolin-rendered-fixtures` package.
#
# why the indirection: `pangolin-rendered-fixtures` renders these through the
# real option system and renderer, so the `.tf.json` snapshot that guards
# refactors of the resource surface is produced from exactly the configuration
# the VM test proves converges against a live Pangolin.
{
  # Everything the VM test declares at boot: all 8 modelled resources, each
  # reference kind, and `<attr>File` indirection (including env-file extraction).
  main = {
    org = {
      org_id = "default";
      name = "Default";
      subnet = "100.90.128.0/24";
      utility_subnet = "100.96.128.0/24";
    };

    site.home = {
      nice_id = "home";
      # Explicit ID + secret so Newt can be configured ahead of time.
      newt_id = "homenewtid00000";
      newt_secretFile = "/etc/pangolin-site-home-secret";
    };

    resource = {
      wiki = {
        name = "Wiki";
        subdomain = "wiki";
        # Upstream `services.pangolin` registers `baseDomain` as "domain1".
        domain_id = "domain1";
        sso = false;
        apply_rules = true;
      };
      photos = {
        name = "Photos";
        subdomain = "photos";
        domain_id = "domain1";
        sso = false;
      };
    };

    resource_rule = {
      wiki-public = {
        resource_id = "wiki";
        action = "ACCEPT";
        match = "PATH";
        value = "/public/*";
        priority = 1;
      };
      wiki-rest = {
        resource_id = "wiki";
        action = "DROP";
        match = "PATH";
        value = "/*";
        priority = 2;
      };
    };

    site_resource.notes = {
      name = "Notes";
      site_id = "home";
      mode = "http";
      domain_id = "domain1";
      subdomain = "notes";
      ssl = true;
      scheme = "http";
      destination = "127.0.0.1";
      destination_port = 3003;
    };

    client.laptop = {
      name = "Laptop";
      # Explicit ID + secret so the CLI can be configured ahead of time.
      olm_id = "laptopolmid0000";
      secretFile = "/etc/pangolin-client-laptop-env";
    };

    site_resource_client.laptop-notes = {
      site_resource_id = "notes";
      client_id = "laptop";
    };

    target = {
      wiki = {
        resource_id = "wiki";
        site_id = "home";
        method = "http";
        ip = "127.0.0.1";
        port = 3000;
      };
      photos = {
        resource_id = "photos";
        site_id = "home";
        method = "http";
        ip = "127.0.0.1";
        port = 3001;
      };
    };
  };
}
