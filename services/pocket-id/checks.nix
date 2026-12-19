# Pocket ID pairing checks, returned as an attrset merged into the flake's
# per-system `checks`.
#
#   pocket-id - Full integration test: boots a VM with services.pocket-id +
#     services.pocket-id.runtime and lets the run-once reconciler apply the
#     fixtures at boot. Clients and users name groups by their keys, and API
#     accesses name APIs and clients, so a successful apply proves reference
#     resolution and apply ordering. A client secret from a file proves
#     per-secret credential indirection: the secret works against Pocket ID's
#     token endpoint, and is absent from the generated `.tf.json`. A
#     specialisation then removes a client, to check that the next apply
#     deletes it, and another has a user name a group made outside Nix by its
#     ID. Requires KVM (a NixOS VM test).
{ pkgs, self }:
let
  inherit (pkgs) lib;
  fixtures = import ./fixtures.nix;
  outsideGroupId = builtins.head fixtures.outsideGroup.user.bob.groups;
  # Pocket ID enforces a 16-character minimum on each secret with no override.
  apiKey = "api-key-hackme-hackme";
  encryptionKey = "encryption-key-hackme";
  clientSecret = "web-app-secret-hackme";
  # Non-default port to verify baseUrl follows settings.PORT.
  port = 8411;
  url = "http://localhost:${toString port}";

  # Built locally until pinned nixpkgs has Pocket ID 3.x; see ./pocket-id-v3.nix.
  package =
    if lib.versionAtLeast pkgs.pocket-id.version "3" then
      pkgs.pocket-id
    else
      pkgs.callPackage ./pocket-id-v3.nix { };
in
{
  pocket-id = pkgs.testers.runNixOSTest {
    name = "declarative-pocket-id";

    nodes.machine =
      { pkgs, ... }:
      {
        imports = [ self.nixosModules.default ];

        environment.systemPackages = [
          pkgs.curl
          pkgs.jq
          pkgs.sqlite
        ];

        environment.etc = {
          "pocket-id-api-key".text = apiKey;
          "pocket-id-encryption-key".text = encryptionKey;
          "pocket-id-web-app-secret".text = clientSecret;
        };

        services.pocket-id = {
          enable = true;
          inherit package;
          settings = {
            APP_URL = url;
            PORT = port;
            ANALYTICS_DISABLED = true;
            VERSION_CHECK_DISABLED = true;
          };
          credentials = {
            ENCRYPTION_KEY = "/etc/pocket-id-encryption-key";
            STATIC_API_KEY = "/etc/pocket-id-api-key";
          };
          runtime = {
            enable = true;
          }
          // fixtures.main;
        };

        specialisation = {
          without-phone-app.configuration = {
            services.pocket-id.runtime.client = lib.mkForce (
              builtins.removeAttrs fixtures.main.client [ "phone-app" ]
            );
          };

          outside-group.configuration = {
            services.pocket-id.runtime = fixtures.outsideGroup;
          };
        };

        virtualisation.memorySize = 2048;
      };

    testScript = ''
      import base64
      import json

      def api_status(path):
          return machine.succeed(
              "curl -s -o /dev/null -w '%{http_code}' "
              f"-H 'X-API-Key: ${apiKey}' ${url}/api{path}"
          ).strip()

      def api(path):
          return json.loads(machine.succeed(
              f"curl -fsS -H 'X-API-Key: ${apiKey}' ${url}/api{path}"
          ))

      def token_status(secret):
          return machine.succeed(
              "curl -s -o /dev/null -w '%{http_code}' "
              f"-u 'web-app:{secret}' -d grant_type=client_credentials "
              "${url}/api/oidc/token"
          ).strip()

      def api_token(resource, scope=None):
          return machine.succeed(
              "curl -s -w '\\n%{http_code}' -u 'web-app:${clientSecret}' "
              "-d grant_type=client_credentials "
              f"--data-urlencode resource={resource} "
              + (f"--data-urlencode 'scope={scope}' " if scope else "")
              + "${url}/api/oidc/token"
          ).rsplit("\n", 1)

      def audience(token):
          payload = token["access_token"].split(".")[1]
          claims = json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))
          return claims["aud"] if isinstance(claims["aud"], list) else [claims["aud"]]

      def last_apply():
          lines = machine.succeed(
              "journalctl -u declarative-pocket-id.service --no-pager --output=cat "
              "| grep 'Apply complete'"
          ).strip().splitlines()
          assert lines, "no 'Apply complete!' line in the journal"
          return lines[-1]

      machine.start()
      machine.wait_for_unit("declarative-pocket-id.service")

      with subtest("groups exist"):
          groups = {g["name"]: g for g in api("/admin/user-groups")["data"]}
          assert {"admins", "family"} <= set(groups), f"groups missing: {list(groups)}"
          assert groups["family"]["friendlyName"] == "Family", groups["family"]

      with subtest("user is in both groups, found by key"):
          family = api(f"/admin/user-groups/{groups['family']['id']}")
          alice = next(u for u in family["users"] if u["username"] == "alice")
          assert alice["email"] == "alice@example.com", alice
          # Users nested in a group come without their own groups, so ask for them
          alice_groups = api(f"/admin/users/{alice['id']}/groups")
          assert sorted(g["name"] for g in alice_groups) == ["admins", "family"], alice_groups

      with subtest("confidential client is limited to its group"):
          web_app = api("/admin/clients/web-app")
          assert web_app["name"] == "Web App", web_app
          assert web_app["callbackURLs"] == ["https://web-app.example.com/auth/callback"], web_app
          assert not web_app["isPublic"], web_app
          assert [g["name"] for g in web_app["allowedUserGroups"]] == ["family"], web_app
          assert [c["id"] for c in family["allowedClients"]] == ["web-app"], family["allowedClients"]

      with subtest("public client exists"):
          assert api("/admin/clients/phone-app")["isPublic"]

      with subtest("client with no callback URLs exists"):
          worker = api("/admin/clients/worker")
          assert worker["name"] == "Worker", worker
          assert not worker.get("callbackURLs"), worker

      with subtest("group notes and skipped consent"):
          assert family["notes"] == "Everyone at home", family
          assert web_app["skipConsent"], web_app

      with subtest("API exists with its permissions"):
          apis = {a["resource"]: a for a in api("/admin/apis")["data"]}
          orders = apis["https://api.example.com"]
          assert orders["name"] == "Orders", orders
          permissions = {p["key"]: p for p in orders["permissions"]}
          assert sorted(permissions) == ["orders:read", "orders:write"], permissions
          assert permissions["orders:write"]["description"] == "Place and cancel orders", permissions

      with subtest("client gets tokens for the API, with only the permission it was given"):
          body, status = api_token("https://api.example.com", "orders:read")
          assert status == "200", (status, body)
          token = json.loads(body)
          assert token["scope"] == "orders:read", token
          assert "https://api.example.com" in audience(token), token

          body, status = api_token("https://api.example.com", "orders:write")
          assert status == "400" and "invalid_scope" in body, (status, body)

      with subtest("an empty permission list gives tokens with no permission, an unset one none"):
          grants = api("/admin/api-access/web-app/apis")
          grants = grants["data"] if isinstance(grants, dict) else grants
          grants = {g["api"]["resource"]: g for g in grants}
          reports = grants["https://reports.example.com"]
          assert reports["clientAccess"] and not reports["clientPermissionIds"], reports
          assert not reports["userDelegatedAccess"], reports
          billing = grants["https://billing.example.com"]
          assert not billing["clientAccess"] and billing["userDelegatedAccess"], billing

          body, status = api_token("https://reports.example.com")
          assert status == "200", (status, body)
          token = json.loads(body)
          assert not token.get("scope"), token
          assert "https://reports.example.com" in audience(token), token

          body, status = api_token("https://reports.example.com", "reports:read")
          assert status == "400" and "invalid_scope" in body, (status, body)

          # Unset: no client-credentials grant on this API.
          body, status = api_token("https://billing.example.com")
          assert status == "403" and "access_denied" in body, (status, body)

      with subtest("client secret from its file works, and a wrong one doesn't"):
          assert token_status("${clientSecret}") == "200", token_status("${clientSecret}")
          assert token_status("wrong-secret-wrong-secret") == "401"

      with subtest("no secrets in the generated config"):
          tfjson = machine.succeed("cat /var/lib/pocket-id/declarative-terraform/main.tf.json")
          for secret in ["${apiKey}", "${clientSecret}"]:
              assert secret not in tfjson, f"{secret} leaked into main.tf.json"

      with subtest("state belongs to pocket-id and nobody else"):
          owner, mode = machine.succeed(
              "stat -c '%U %a' /var/lib/pocket-id/declarative-terraform/terraform.tfstate"
          ).split()
          assert (owner, mode) == ("pocket-id", "600"), (owner, mode)

      with subtest("applying again changes nothing"):
          machine.succeed("systemctl restart declarative-pocket-id.service")
          assert "0 added, 0 changed, 0 destroyed" in last_apply(), last_apply()

      with subtest("removing a client from Nix deletes it"):
          machine.succeed(
              "/run/current-system/specialisation/without-phone-app/bin/switch-to-configuration test"
          )
          machine.wait_for_unit("declarative-pocket-id.service")
          assert "1 destroyed" in last_apply(), last_apply()
          assert api_status("/admin/clients/phone-app") == "404", api_status("/admin/clients/phone-app")
          assert api_status("/admin/clients/web-app") == "200", api_status("/admin/clients/web-app")

      with subtest("a user can name a group made outside Nix by its ID"):
          # Pocket ID assigns group IDs on create; rewrite it to match outsideGroupId.
          machine.succeed(
              "curl -fsS -H 'X-API-Key: ${apiKey}' -H 'Content-Type: application/json' "
              "-d '{\"name\": \"outsiders\", \"friendlyName\": \"Outsiders\"}' "
              "${url}/api/admin/user-groups"
          )
          machine.succeed(
              "runuser -u pocket-id -- sqlite3 -cmd '.timeout 10000' "
              "/var/lib/pocket-id/data/pocket-id.db "
              "\"UPDATE user_groups SET id = '${outsideGroupId}' WHERE name = 'outsiders'\""
          )
          machine.succeed(
              "/run/booted-system/specialisation/outside-group/bin/switch-to-configuration test"
          )
          machine.wait_for_unit("declarative-pocket-id.service")
          outsiders = api("/admin/user-groups/${outsideGroupId}")
          assert [u["username"] for u in outsiders["users"]] == ["bob"], outsiders
          assert outsiders["friendlyName"] == "Outsiders", outsiders
    '';
  };
}
