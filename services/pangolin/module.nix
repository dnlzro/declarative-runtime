# Pangolin <-> stackopshq/pangolin pairing.
#
# Enables the upstream `services.pangolin` module unchanged, and adds a
# run-once reconciler that applies declarative runtime state (the organization,
# sites, public resources with targets and rules, private resources, and
# machine clients) against Pangolin's integration API once `pangolin.service`
# is up.
#
# The provider authenticates with Pangolin's root API key
# (`PANGOLIN_ROOT_API_KEY`). Because Pangolin creates that key with no actions,
# `grantTokenActions` can grant them in SQLite; `adminCredentialsFile` can
# create the server admin required before an org can be created.
#
# `nix-tf-schema` is the schema-conversion library the resource surface is
# derived from; the flake injects it via `_module.args`, since a NixOS module
# cannot reach a flake input by path.
{
  config,
  lib,
  pkgs,
  nix-tf-schema,
  ...
}:
let
  inherit (lib)
    literalExpression
    mkEnableOption
    mkIf
    mkOption
    types
    ;

  pangolin = config.services.pangolin;
  pangolinUnit = config.systemd.services.pangolin.serviceConfig;
  cfg = pangolin.runtime;
  tflib = import ./lib.nix { inherit pkgs nix-tf-schema; };
  tf = tflib.pangolinTfConfig cfg;
  # Answers without an API key, so it works before any setup.
  healthUrl = "${cfg.baseUrl}/v1/";
  workDir = "${pangolin.dataDir}/declarative-terraform";

  waitForPangolin = ''
    curl --fail --silent --show-error --output /dev/null \
      --retry 60 --retry-connrefused --retry-delay 2 ${lib.escapeShellArg healthUrl}
  '';

  # Read the API key from `tokenFile` (bare key or `PANGOLIN_ROOT_API_KEY=...`).
  readApiKey = ''
    keyFile=$CREDENTIALS_DIRECTORY/${tflib.tokenVar}
    key=$(sed -n 's/^PANGOLIN_ROOT_API_KEY=//p' "$keyFile")
    if [[ -z $key ]]; then
      key=$(<"$keyFile")
    fi
    key=$(printf '%s' "$key" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
  '';
in
{
  options.services.pangolin.runtime = {
    enable = mkEnableOption (
      "declarative Pangolin configuration, applied via OpenTofu and the "
      + "stackopshq/pangolin provider after pangolin.service starts"
    );

    baseUrl = mkOption {
      type = types.str;
      default = "http://127.0.0.1:${toString (pangolin.settings.server.integration_port or 3003)}";
      defaultText = literalExpression ''"http://127.0.0.1:''${toString (config.services.pangolin.settings.server.integration_port or 3003)}"'';
      description = ''
        Base URL of Pangolin's integration API (without `/v1`). Requires
        `services.pangolin.settings.flags.enable_integration_api = true`.
      '';
    };

    tokenFile = mkOption {
      type = types.str;
      example = "/run/secrets/pangolin.env";
      description = ''
        Runtime path to a file holding a Pangolin API key (`<ID>.<secret>`),
        either bare or as a `PANGOLIN_ROOT_API_KEY=` line (e.g. Pangolin's own
        `environmentFile`). Loaded via `LoadCredential=`; never copied to the
        Nix store.
      '';
    };

    adminCredentialsFile = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "/run/secrets/pangolin-admin";
      description = ''
        Runtime path to an environment file with `PANGOLIN_ADMIN_EMAIL` and
        `PANGOLIN_ADMIN_PASSWORD`. Creates or updates the server admin via
        `pangctl` before apply (the password needs upper/lowercase, a digit,
        and a special character; note `pangctl` takes it on argv). If null,
        create the admin manually in the dashboard.
      '';
    };

    # Fixed in Pangolin 1.29.0; can be dropped once that lands in nixpkgs.
    grantTokenActions = mkOption {
      type = types.bool;
      default = false;
      description = ''
        Grant the key in `tokenFile` all actions before applying, by writing to
        Pangolin's SQLite database directly (Pangolin creates
        `PANGOLIN_ROOT_API_KEY` with no actions; see
        <https://github.com/fosrl/pangolin/issues/4341>).
      '';
    };
  }
  // tflib.resourceOptions;

  config = mkIf cfg.enable {
    assertions = [
      {
        assertion = pangolin.enable;
        message = "services.pangolin.runtime requires services.pangolin.enable = true.";
      }
      {
        assertion = pangolin.settings.flags.enable_integration_api or false;
        message = "services.pangolin.runtime requires services.pangolin.settings.flags.enable_integration_api = true.";
      }
    ];

    systemd.services.declarative-pangolin = lib.mkMerge [
      (tflib.mkReconcileService {
        name = "declarative-pangolin";
        tfConfig = tf.config;
        inherit (tf) credentials;
        afterUnits = [ "pangolin.service" ];
        inherit healthUrl;
        inherit (cfg) tokenFile;
        user = pangolinUnit.User;
        group = pangolinUnit.Group;
        stateDir = pangolin.dataDir;
      })

      {
        # Skip the provider's startup org check so OpenTofu can create the org.
        environment.PANGOLIN_SKIP_HEALTH_PROBE = "1";

        # Retry transient apply failures (e.g. replacing a site cascade-deletes
        # its targets, so updating them 404s until the next apply recreates them).
        serviceConfig = {
          Restart = "on-failure";
          RestartSec = "15s";
        };
        startLimitBurst = 4;
        startLimitIntervalSec = 600;
      }

      (mkIf (cfg.adminCredentialsFile != null) {
        serviceConfig.LoadCredential = [
          "pangolin_admin:${cfg.adminCredentialsFile}"
        ]
        ++ lib.optional (pangolin.environmentFile != null) "pangolin_env:${pangolin.environmentFile}";
        path = [
          pkgs.curl
          pkgs.gnused
        ];
        preStart = ''
          admin=$CREDENTIALS_DIRECTORY/pangolin_admin
          email=$(sed -n 's/^PANGOLIN_ADMIN_EMAIL=//p' "$admin")
          password=$(sed -n 's/^PANGOLIN_ADMIN_PASSWORD=//p' "$admin")
          if [[ -z $email || -z $password ]]; then
            echo "adminCredentialsFile needs PANGOLIN_ADMIN_EMAIL and PANGOLIN_ADMIN_PASSWORD" >&2
            exit 1
          fi

          ${waitForPangolin}

          (
            # pangctl reads config/config.yml and needs Pangolin's environment
            # (at least SERVER_SECRET).
            cd ${lib.escapeShellArg pangolin.dataDir}
            ${lib.optionalString (pangolin.environmentFile != null) ''
              while IFS= read -r line || [[ -n $line ]]; do
                if [[ $line =~ ^([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]]; then
                  export "''${BASH_REMATCH[1]}=''${BASH_REMATCH[2]}"
                fi
              done < "$CREDENTIALS_DIRECTORY/pangolin_env"
            ''}
            ${lib.getExe' pangolin.package "pangctl"} set-admin-credentials \
              --email="$email" --password="$password"
          )
        '';
      })

      {
        path = [
          pkgs.curl
          pkgs.gnused
          pkgs.jq
        ];
        # Import an existing org that isn't in state yet. Runs after
        # grantTokenActions so the API key already has permissions.
        preStart = lib.mkAfter ''
          workDir=${lib.escapeShellArg workDir}
          install -d -m 0700 "$workDir"
          rm -f "$workDir/import.tf.json"

          state=$workDir/terraform.tfstate
          if ! { [[ -f $state ]] && jq -e \
            'any(.resources[]?; .type == "pangolin_org" and .name == "${tflib.orgLabel}")' \
            "$state" >/dev/null; }; then
            ${readApiKey}
            ${waitForPangolin}
            orgId=${lib.escapeShellArg cfg.org.org_id}
            status=$(printf 'Authorization: Bearer %s\n' "$key" \
              | curl --silent --output /dev/null --write-out '%{http_code}' \
                --header @- \
                ${lib.escapeShellArg "${cfg.baseUrl}/v1/org/"}"$orgId")
            if [[ $status == 200 ]]; then
              echo "Org $orgId already exists in Pangolin; importing it"
              jq -n --arg id "$orgId" \
                '{import: [{to: "pangolin_org.${tflib.orgLabel}", id: $id}]}' \
                > "$workDir/import.tf.json"
            fi
          fi
        '';
      }

      (mkIf (cfg.site != { }) {
        path = [ pkgs.sqlite ];
        # Site creation fails until Gerbil registers as an exit node.
        preStart = ''
          ${waitForPangolin}
          for _ in $(seq 60); do
            nodes=$(sqlite3 -cmd '.timeout 10000' \
              ${lib.escapeShellArg "${pangolin.dataDir}/config/db/db.sqlite"} \
              "SELECT count(*) FROM exitNodes")
            if [[ $nodes -gt 0 ]]; then
              break
            fi
            sleep 2
          done
          if [[ $nodes -eq 0 ]]; then
            echo "Gerbil hasn't registered with Pangolin as an exit node yet" >&2
            exit 1
          fi
        '';
      })

      (mkIf cfg.grantTokenActions {
        path = [
          pkgs.gnused
          pkgs.sqlite
        ];
        # Runs as Pangolin's user so SQLite sidecar files stay writable by it.
        preStart = ''
          ${readApiKey}
          id=''${key%%.*}
          if [[ ! $id =~ ^[a-z0-9]{15}$ ]]; then
            echo "The API key's ID should be 15 lowercase letters and digits" >&2
            exit 1
          fi

          ${waitForPangolin}

          sqlite3 -cmd '.timeout 10000' ${lib.escapeShellArg "${pangolin.dataDir}/config/db/db.sqlite"} "
            PRAGMA foreign_keys = ON;
            INSERT INTO apiKeyActions (apiKeyId, actionId)
            SELECT '$id', actionId FROM actions
            WHERE actionId NOT IN (
              SELECT actionId FROM apiKeyActions WHERE apiKeyId = '$id'
            )"
        '';
      })
    ];
  };
}
