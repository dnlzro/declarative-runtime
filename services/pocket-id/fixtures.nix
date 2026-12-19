# `services.pocket-id.runtime` fixtures, shared by the VM test in ./checks.nix
# and by the `pocket-id-rendered-fixtures` package, so the `.tf.json` snapshot
# is made from exactly the configuration the VM test applies.
{
  # Everything the VM test declares at boot: groups, a user in two of them, a
  # confidential client limited to one group with its secret in a file, a
  # public client, a client with no callback URLs, and APIs. The confidential
  # client may get tokens for `orders`, but only with one of its two
  # permissions. The other two APIs tell an empty permission list from an unset
  # one: the client may get tokens for `reports` with no permission, and for
  # `billing` only ones that act for a signed-in user.
  main = {
    group = {
      admins.friendly_name = "Admins";
      family = {
        friendly_name = "Family";
        notes = "Everyone at home";
      };
    };

    client.web-app = {
      name = "Web App";
      callback_urls = [ "https://web-app.example.com/auth/callback" ];
      allowed_user_groups = [ "family" ];
      client_secretFile = "/etc/pocket-id-web-app-secret";
      skip_consent = true;
    };

    client.phone-app = {
      name = "Phone App";
      callback_urls = [ "phoneapp://callback" ];
      is_public = true;
    };

    # No browser redirects (client_credentials / device code).
    client.worker = {
      name = "Worker";
      callback_urls = [ ];
    };

    user.alice = {
      email = "alice@example.com";
      first_name = "Alice";
      groups = [
        "admins"
        "family"
      ];
    };

    api.orders = {
      name = "Orders";
      resource = "https://api.example.com";
      permissions = {
        "orders:read".name = "Read orders";
        "orders:write" = {
          name = "Change orders";
          description = "Place and cancel orders";
        };
      };
    };

    api.reports = {
      name = "Reports";
      resource = "https://reports.example.com";
      permissions."reports:read".name = "Read reports";
    };

    api.billing = {
      name = "Billing";
      resource = "https://billing.example.com";
      permissions."billing:read".name = "Read billing";
    };

    api_client_access.web-app-orders = {
      api_id = "orders";
      client_id = "web-app";
      client_permissions = [ "orders:read" ];
    };

    api_client_access.web-app-reports = {
      api_id = "reports";
      client_id = "web-app";
      client_permissions = [ ];
    };

    api_client_access.web-app-billing = {
      api_id = "billing";
      client_id = "web-app";
      user_delegated_permissions = [ "billing:read" ];
    };
  };

  # Added on top of `main` once the VM test has made a group outside Nix and
  # given it this ID, so a user can name a group Nix doesn't manage by its ID.
  outsideGroup = {
    user.bob = {
      email = "bob@example.com";
      first_name = "Bob";
      groups = [ "5f1c2a3e-8b4d-4c6a-9e7f-0a1b2c3d4e5f" ];
    };
  };
}
