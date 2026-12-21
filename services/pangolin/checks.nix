# Pangolin pairing check, returned as a single-entry attrset merged into the
# flake's per-system `checks`.
#
#   pangolin - Full integration test: boots a VM with services.pangolin +
#     services.pangolin.runtime and lets the run-once reconciler apply the
#     fixtures at boot. Asserts runtime state via Pangolin's API, Newt/OLM
#     auth with file-backed secrets, secret absence from `.tf.json`, org
#     import, in-place updates, secret rotation (site replacement + retry),
#     and `prevent_destroy` on the org. Requires KVM (a NixOS VM test).
{ pkgs, self }:
let
  fixtures = (import ./fixtures.nix).main;
  # Pangolin requires a 15-character lowercase alphanumeric API key ID.
  apiKeyId = "testkeyhackme00";
  apiKeySecret = "api-key-secret-hackme";
  apiKey = "${apiKeyId}.${apiKeySecret}";
  org = fixtures.org.org_id;
  adminEmail = "admin@example.test";
  # Pangolin hard-codes password complexity rules (server/auth/passwordSchema.ts)
  # with no setting to relax them; leading `-`, `$`, and quotes also check
  # flag/shell safety.
  adminPassword = "-Hackme-$HOME-'1\"";
  newtSecret = "newt-secret-hackme-hackme";
  newNewtSecret = "new-newt-secret-hackme-hackme";
  clientSecret = "client-secret-hackme-hackme";
  integrationAPI = "http://127.0.0.1:3003/v1";
  dashboardAPI = "http://127.0.0.1:3000/api/v1";
in
{
  pangolin = pkgs.testers.runNixOSTest {
    name = "declarative-pangolin";

    nodes.machine =
      { lib, pkgs, ... }:
      let
        changed = {
          services.pangolin.runtime = {
            resource = lib.mkForce { inherit (fixtures.resource) wiki; };
            target = lib.mkForce {
              wiki = fixtures.target.wiki // {
                port = 3002;
              };
            };
          };
        };
        rotated = {
          imports = [ changed ];
          services.pangolin.runtime.site.home.newt_secretFile =
            lib.mkForce "/etc/pangolin-site-home-new-secret";
        };
      in
      {
        imports = [ self.nixosModules.default ];

        environment.systemPackages = [
          pkgs.curl
          pkgs.jq
        ];

        # Mock secrets: env-file format for Pangolin/Newt/CLI, bare value for rotation.
        environment.etc = {
          "pangolin.env".text = ''
            SERVER_SECRET=server-secret-hackme-hackme
            PANGOLIN_ROOT_API_KEY=${apiKey}
          '';
          "pangolin-site-home-secret".text = ''
            NEWT_SECRET=${newtSecret}
          '';
          "pangolin-admin".text = ''
            PANGOLIN_ADMIN_EMAIL=${adminEmail}
            PANGOLIN_ADMIN_PASSWORD=${adminPassword}
          '';
          "pangolin-client-laptop-env".text = ''
            PANGOLIN_CLIENT_SECRET=${clientSecret}
          '';
          "pangolin-site-home-new-secret".text = newNewtSecret;
        };

        services.pangolin = {
          enable = true;
          baseDomain = "example.test";
          letsEncryptEmail = "";
          environmentFile = "/etc/pangolin.env";
          settings = {
            flags.enable_integration_api = true;
            server.integration_port = 3003;
          };
          runtime = {
            enable = true;
            tokenFile = "/etc/pangolin.env";
            grantTokenActions = true;
            adminCredentialsFile = "/etc/pangolin-admin";
          }
          // fixtures;
        };

        specialisation = {
          changed.configuration = changed;
          rotated.configuration = rotated;
          orgReplaced.configuration = {
            imports = [ rotated ];
            services.pangolin.runtime.org.subnet = lib.mkForce "100.90.129.0/24";
          };
        };

        virtualisation.memorySize = 2048;
      };

    testScript = ''
      import json

      def api(path):
          return json.loads(machine.succeed(
              f"curl -fsS -H 'Authorization: Bearer ${apiKey}' ${integrationAPI}{path}"
          ))["data"]

      def newt_token_status(newt_id, secret):
          return machine.succeed(
              "curl -s -o /dev/null -w '%{http_code}' "
              "-H 'Content-Type: application/json' -H 'X-CSRF-Token: x-csrf-protection' "
              f"-d '{json.dumps({'newtId': newt_id, 'secret': secret})}' "
              "${dashboardAPI}/auth/newt/get-token"
          ).strip()

      def olm_token_status(olm_id, secret):
          return machine.succeed(
              "curl -s -o /dev/null -w '%{http_code}' "
              "-H 'Content-Type: application/json' -H 'X-CSRF-Token: x-csrf-protection' "
              f"-d '{json.dumps({'olmId': olm_id, 'secret': secret})}' "
              "${dashboardAPI}/auth/olm/get-token"
          ).strip()

      def resources():
          return {r["name"]: r for r in api("/org/${org}/resources")["resources"]}

      def targets(resource):
          return api(f"/resource/{resource['resourceId']}/targets")["targets"]

      def rules(resource):
          found = api(f"/resource/{resource['resourceId']}/rules")["rules"]
          return sorted(
              [(r["priority"], r["action"], r["match"], r["value"]) for r in found]
          )

      def private_resources():
          found = api("/org/${org}/site-resources")["siteResources"]
          return {r["name"]: r for r in found}

      def last_apply():
          lines = machine.succeed(
              "journalctl -u declarative-pangolin.service --no-pager --output=cat "
              "| grep 'Apply complete'"
          ).strip().splitlines()
          assert lines, "no 'Apply complete!' line in the journal"
          return lines[-1]

      machine.start()
      machine.wait_for_unit("declarative-pangolin.service")

      with subtest("the admin can sign in with the password from the file"):
          def sign_in(password):
              return machine.succeed(
                  "curl -s -o /dev/null -w '%{http_code}' "
                  "-H 'Content-Type: application/json' -H 'X-CSRF-Token: x-csrf-protection' "
                  "-d @- ${dashboardAPI}/auth/login <<'EOF'\n"
                  + json.dumps({"email": "${adminEmail}", "password": password})
                  + "\nEOF"
              ).strip()
          assert sign_in(${builtins.toJSON adminPassword}) == "200"
          assert sign_in("Wrong-password-1") != "200"

      with subtest("the org exists, owned by the admin"):
          found = api("/org/${org}")["org"]
          assert (found["name"], found["subnet"]) == ("${fixtures.org.name}", "${fixtures.org.subnet}"), found
          owners = machine.succeed(
              "${pkgs.sqlite}/bin/sqlite3 /var/lib/pangolin/config/db/db.sqlite "
              "\"SELECT email FROM user JOIN userOrgs ON user.id = userOrgs.userId "
              "WHERE orgId = '${org}' AND isOwner\""
          ).split()
          assert owners == ["${adminEmail}"], owners

      with subtest("site exists, as set in Nix"):
          sites = [s["niceId"] for s in api("/org/${org}/sites")["sites"]]
          assert sites == ["home"], sites
          home = api("/org/${org}/site/home")
          assert home["type"] == "newt", home
          assert home["newtId"] == "${fixtures.site.home.newt_id}", home

      with subtest("Newt can sign in with the secret from its file, and not without"):
          status = newt_token_status("${fixtures.site.home.newt_id}", "${newtSecret}")
          assert status == "200", status
          status = newt_token_status("${fixtures.site.home.newt_id}", "wrong-secret-wrong-secret")
          assert status != "200", status

      with subtest("resources exist, with no Pangolin sign-in in front"):
          found = resources()
          assert sorted(found) == ["Photos", "Wiki"], list(found)
          wiki, photos = found["Wiki"], found["Photos"]
          assert wiki["fullDomain"] == "wiki.example.test", wiki
          assert photos["fullDomain"] == "photos.example.test", photos
          assert not wiki["sso"] and not photos["sso"], (wiki, photos)

      with subtest("each resource sends traffic to its port on the site"):
          for resource, port in [(wiki, 3000), (photos, 3001)]:
              found = targets(resource)
              assert len(found) == 1, found
              target = found[0]
              assert target["siteId"] == home["siteId"], target
              assert (target["method"], target["ip"], target["port"]) == ("http", "127.0.0.1", port), target

      with subtest("Wiki lets anyone see /public, and drops everything else"):
          detail = api(f"/resource/{wiki['resourceId']}")
          assert detail["applyRules"], detail
          found = rules(wiki)
          assert found == [
              (1, "ACCEPT", "PATH", "/public/*"),
              (2, "DROP", "PATH", "/*"),
          ], found
          assert rules(photos) == [], rules(photos)

      with subtest("the private service exists, served over HTTPS by its site"):
          found = private_resources()
          assert list(found) == ["Notes"], list(found)
          notes = found["Notes"]
          assert notes["mode"] == "http", notes
          assert notes["ssl"], notes
          assert notes["fullDomain"] == "notes.example.test", notes
          assert (notes["destination"], notes["destinationPort"]) == ("127.0.0.1", 3003), notes
          assert notes["siteIds"] == [home["siteId"]], notes

      with subtest("the machine client exists, and can reach Notes"):
          found = api("/org/${org}/clients")["clients"]
          assert [c["name"] for c in found] == ["Laptop"], found
          laptop = found[0]
          clients = api(f"/site-resource/{notes['siteResourceId']}/clients")["clients"]
          assert [c["clientId"] for c in clients] == [laptop["clientId"]], clients

      with subtest("the client can sign in with the secret from its file, and not without"):
          status = olm_token_status("${fixtures.client.laptop.olm_id}", "${clientSecret}")
          assert status == "200", status
          status = olm_token_status("${fixtures.client.laptop.olm_id}", "wrong-secret-wrong-secret")
          assert status != "200", status

      with subtest("no secrets in the generated config"):
          tfjson = machine.succeed("cat /var/lib/pangolin/declarative-terraform/main.tf.json")
          for secret in ["${apiKeySecret}", "${newtSecret}", "${clientSecret}"]:
              assert secret not in tfjson, f"{secret} leaked into main.tf.json"

      with subtest("state belongs to pangolin and nobody else"):
          owner, mode = machine.succeed(
              "stat -c '%U %a' /var/lib/pangolin/declarative-terraform/terraform.tfstate"
          ).split()
          assert (owner, mode) == ("pangolin", "600"), (owner, mode)
          owner, mode = machine.succeed(
              "stat -c '%U %a' /var/lib/pangolin/declarative-terraform"
          ).split()
          assert (owner, mode) == ("pangolin", "700"), (owner, mode)

      with subtest("applying again changes nothing"):
          machine.succeed("systemctl restart declarative-pangolin.service")
          assert "0 added, 0 changed, 0 destroyed" in last_apply(), last_apply()

      with subtest("an org Pangolin has but the state doesn't is imported, not made again"):
          state = "/var/lib/pangolin/declarative-terraform/terraform.tfstate"
          # Rewrite in place so owner and mode are preserved.
          machine.succeed(
              f"jq 'del(.resources[] | select(.type == \"pangolin_org\"))' {state} > /tmp/state"
              f" && cat /tmp/state > {state}"
          )
          machine.succeed("systemctl restart declarative-pangolin.service")
          assert "already exists in Pangolin; importing it" in machine.succeed(
              "journalctl -u declarative-pangolin.service --no-pager --output=cat"
          )
          assert "1 imported, 0 added, 0 changed, 0 destroyed" in last_apply(), last_apply()
          assert [o["orgId"] for o in api("/orgs")["orgs"]] == ["${org}"], api("/orgs")

      with subtest("removing a resource deletes it, and changing a target changes it in place"):
          machine.succeed(
              "/run/booted-system/specialisation/changed/bin/switch-to-configuration test"
          )
          machine.wait_for_unit("declarative-pangolin.service")
          assert "0 added, 1 changed, 2 destroyed" in last_apply(), last_apply()
          found = resources()
          assert list(found) == ["Wiki"], list(found)
          assert [t["port"] for t in targets(found["Wiki"])] == [3002], targets(found["Wiki"])

      with subtest("a new Newt secret replaces the site, and its target comes back"):
          # Exit code 4 is expected: replacing the site cascade-deletes its
          # target, so the first apply fails updating it and the retry recreates it.
          status, output = machine.execute(
              "/run/booted-system/specialisation/rotated/bin/switch-to-configuration test"
          )
          assert status in (0, 4), output
          machine.wait_until_succeeds("systemctl is-active --quiet declarative-pangolin.service")
          sites = api("/org/${org}/sites")["sites"]
          assert [s["niceId"] for s in sites] == ["home"], sites
          assert sites[0]["siteId"] != home["siteId"], "the site wasn't replaced"
          status = newt_token_status("${fixtures.site.home.newt_id}", "${newNewtSecret}")
          assert status == "200", status
          status = newt_token_status("${fixtures.site.home.newt_id}", "${newtSecret}")
          assert status != "200", status
          found = targets(resources()["Wiki"])
          assert [(t["siteId"], t["port"]) for t in found] == [(sites[0]["siteId"], 3002)], found
          found = private_resources()
          assert [r["siteIds"] for r in found.values()] == [[sites[0]["siteId"]]], found
          notes = found["Notes"]
          clients = api(f"/site-resource/{notes['siteResourceId']}/clients")["clients"]
          assert [c["clientId"] for c in clients] == [laptop["clientId"]], clients

      with subtest("OpenTofu refuses to replace the org, and the deploy doesn't wait forever"):
          status, output = machine.execute(
              "/run/booted-system/specialisation/orgReplaced/bin/switch-to-configuration test 2>&1",
              timeout=300,
          )
          assert status == 4, output
          assert "declarative-pangolin.service" in output, output
          assert "pangolin_org.this has prevent_destroy set" in machine.succeed(
              "journalctl -u declarative-pangolin.service --no-pager --output=cat"
          )
          found = api("/org/${org}")["org"]
          assert found["subnet"] == "${fixtures.org.subnet}", found
          assert [s["niceId"] for s in api("/org/${org}/sites")["sites"]] == ["home"]
    '';
  };
}
