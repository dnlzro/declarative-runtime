# stackopshq/pangolin provider specifics: executor, resource surface, provider
# block.
#
# The resource surface is derived from the vendored provider schema
# (./provider-schema.json, parsed by ./schema.nix) via
# ../../modules/lib/tf-schema.nix. What stays hand-written is only what the
# schema cannot state: the reference graph, the single-org wiring, and env-file
# secret extraction.
#
# Shared helpers (option helpers, renderer, reconciler) live in modules/lib.
{ pkgs, nix-tf-schema }:
let
  inherit (pkgs) lib;
  genlib = import ../../modules/lib { inherit pkgs; };
  tfSchema = import ../../modules/lib/tf-schema.nix { inherit pkgs nix-tf-schema; };

  provider = import ./pkg.nix { inherit pkgs; };
  schema = import ./schema.nix;

  providerSource = "stackopshq/pangolin";
  providerVersion = provider.version;
  runtimePrefix = "services.pangolin.runtime";
  # API key (<ID>.<secret>) for Pangolin's integration API.
  tokenVar = "pangolin_api_key";
  executor = pkgs.opentofu.withPlugins (_: [ provider ]);

  # Sites, resources, and clients have server-assigned numeric IDs, so
  # references name a managed sibling by its Nix key.
  refTo = type: {
    targets = [
      {
        inherit type;
        field = "id";
      }
    ];
    managedOnly = true;
  };

  notTried = "Not tried yet.";

  # Fixed Terraform label for the single org: changing `org_id` then plans a
  # replace (which `prevent_destroy` blocks) rather than a destroy of the old
  # address.
  orgLabel = "this";

  # OpenTofu expression that extracts `NAME=value` from an env-file variable,
  # falling back to the raw value. Lets Nix point secret files straight at
  # Pangolin's, Newt's, or the CLI's environment files without a second copy.
  fromEnvFile = name: var: ''trimspace(try(regex("(?m)^${name}=(.*)$", ${var})[0], ${var}))'';

  # Extract `var.<name>` from a `"${var.<name>}"` reference emitted by mkTfConfig.
  varOf =
    ref:
    let
      found = if lib.isString ref then builtins.match "[$][{](var[.][A-Za-z0-9_]+)}" ref else null;
    in
    if found == null then null else lib.head found;

  generated = tfSchema.mkResourceTypes {
    inherit schema provider runtimePrefix;
    source = providerSource;
    resources = {
      org.nameAttr = null;
      # Pangolin ignores `docker_socket_enabled` on site create (update only),
      # so setting it to `false` on a new site fails OpenTofu's consistency check.
      site = { };
      resource = { };
      target.refs = {
        resource_id = refTo "resource";
        site_id = refTo "site";
      };
      resource_rule.refs.resource_id = refTo "resource";
      site_resource.refs.site_id = refTo "site";
      client = { };
      site_resource_client.refs = {
        site_resource_id = refTo "site_resource";
        client_id = refTo "client";
      };
    };
    unsupported = {
      api_key = "Would manage the API keys that OpenTofu itself signs in with.";
      api_key_actions = "Would manage the API keys that OpenTofu itself signs in with.";
      idp = notTried;
      idp_org = notTried;
      invitation = "One-off invitations by email.";
      org_idp = notTried;
      resource_access_token = notTried;
      resource_header_auth = notTried;
      resource_password = notTried;
      resource_pincode = notTried;
      resource_role = notTried;
      resource_user = notTried;
      resource_whitelist = notTried;
      role = notTried;
      role_user = notTried;
      site_resource_role = notTried;
      site_resource_user = notTried;
      user = notTried;
      user_role = notTried;
    };
  };

  baseTfConfig = genlib.mkTfConfig {
    inherit (generated) resourceTypes;
    inherit
      providerSource
      providerVersion
      runtimePrefix
      tokenVar
      ;
    providerName = "pangolin";
    providerBlock = cfg: {
      url = cfg.baseUrl;
      api_key = "\${${fromEnvFile "PANGOLIN_ROOT_API_KEY" "var.${tokenVar}"}}";
      org_id = cfg.org.${orgLabel}.org_id;
    };
  };

  # Layer Pangolin specifics onto `baseTfConfig`:
  # - wrap the single `cfg.org` under `orgLabel` with `prevent_destroy = true`;
  # - order sites, resources, and clients after the org (they get `org_id` from
  #   the provider block, so OpenTofu cannot infer the dependency);
  # - let `site.*.newt_secretFile` and `client.*.secretFile` be env files.
  pangolinTfConfig =
    cfg:
    let
      tf = baseTfConfig (cfg // { org.${orgLabel} = cfg.org; });
      inOrg = lib.mapAttrs (_: _: { depends_on = [ "pangolin_org.${orgLabel}" ]; });
      secretFromEnv =
        attr: name: resource:
        let
          var = varOf (resource.${attr} or null);
        in
        lib.optionalAttrs (var != null) { ${attr} = "\${${fromEnvFile name var}}"; };
      sites = tf.config.resource.pangolin_site or { };
      resources = tf.config.resource.pangolin_resource or { };
      clients = tf.config.resource.pangolin_client or { };
    in
    tf
    // {
      config = lib.recursiveUpdate tf.config {
        resource = {
          pangolin_org.${orgLabel}.lifecycle.prevent_destroy = true;
        }
        // lib.optionalAttrs (sites != { }) {
          pangolin_site = lib.recursiveUpdate (inOrg sites) (
            lib.mapAttrs (_: secretFromEnv "newt_secret" "NEWT_SECRET") sites
          );
        }
        // lib.optionalAttrs (resources != { }) { pangolin_resource = inOrg resources; }
        // lib.optionalAttrs (clients != { }) {
          pangolin_client = lib.recursiveUpdate (inOrg clients) (
            lib.mapAttrs (_: secretFromEnv "secret" "PANGOLIN_CLIENT_SECRET") clients
          );
        };
      };
    };

in
{
  inherit
    orgLabel
    pangolinTfConfig
    provider
    providerSource
    tokenVar
    ;
  inherit (generated) resourceTypes checks coverage;
  # Expose `org` as a single submodule rather than an attrsOf collection, since
  # the provider block is scoped to one `org_id`.
  resourceOptions =
    let
      all = genlib.resourceOptions generated.resourceTypes;
    in
    all
    // {
      org = lib.mkOption {
        type = all.org.type.nestedTypes.elemType;
        description = ''
          The single organization managed by this module (created if absent,
          protected with `prevent_destroy`). Requires the server admin account
          to exist first (see `adminCredentialsFile`).

          Provider documentation: <https://search.opentofu.org/provider/${providerSource}/v${providerVersion}/docs/resources/org>.
        '';
      };
    };
  mkReconcileService = args: genlib.mkReconcileService (args // { inherit executor tokenVar; });
}
