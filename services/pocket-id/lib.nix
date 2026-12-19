# pocket-id/pocketid provider specifics: executor, resource surface, provider
# block.
#
# The resource surface is derived from the vendored provider schema
# (./provider-schema.json, parsed by ./schema.nix) via
# ../../modules/lib/tf-schema.nix. This file only covers what the schema can't
# say: how a client or user names a group, how an API access names its API
# and client, and why some resources aren't modelled.
#
# Shared helpers (option helpers, renderer, reconciler) live in modules/lib.
{ pkgs, nix-tf-schema }:
let
  genlib = import ../../modules/lib { inherit pkgs; };
  tfSchema = import ../../modules/lib/tf-schema.nix { inherit pkgs nix-tf-schema; };

  # Not in nixos-unstable yet, so built here; see ./pkg.nix
  provider = import ./pkg.nix { inherit pkgs; };
  schema = import ./schema.nix;

  providerSource = "pocket-id/pocketid";
  providerVersion = provider.version;
  runtimePrefix = "services.pocket-id.runtime";
  tokenVar = "pocketid_api_token";
  executor = pkgs.opentofu.withPlugins (_: [ provider ]);

  # Managed key -> `<type>.id`, or a literal ID (e.g. unmanaged groups or
  # Pocket ID's built-in API 00000000-0000-0000-0000-000000000000).
  keyRef = type: {
    targets = [
      {
        inherit type;
        field = "id";
      }
    ];
    managedOnly = false;
  };
  groupRef = keyRef "group";

  generated = tfSchema.mkResourceTypes {
    inherit schema provider runtimePrefix;
    source = providerSource;
    resources = {
      api = { };
      api_client_access.refs = {
        api_id = keyRef "api";
        client_id = keyRef "client";
      };
      client = {
        nameAttr = "client_id";
        refs.allowed_user_groups = groupRef;
      };
      group = { };
      user = {
        nameAttr = "username";
        refs.groups = groupRef;
      };
    };
    unsupported = {
      application_config = "Pocket ID only has one; use services.pocket-id.settings instead.";
      one_time_access_token = "One-off sign-in links, not something to keep in sync.";
      ldap_sync = "Deprecated upstream (Pocket ID already syncs LDAP hourly) and an imperative action, not declarative state.";
      scim_service_provider = "Not tried yet.";
    };
  };

  pocketIdTfConfig = genlib.mkTfConfig {
    inherit (generated) resourceTypes;
    inherit
      providerSource
      providerVersion
      runtimePrefix
      tokenVar
      ;
    providerName = "pocketid";
    providerBlock = cfg: {
      base_url = cfg.baseUrl;
      api_token = "\${var.${tokenVar}}";
    };
  };
in
{
  inherit
    pocketIdTfConfig
    provider
    providerSource
    tokenVar
    ;
  inherit (generated) resourceTypes checks coverage;
  resourceOptions = genlib.resourceOptions generated.resourceTypes;
  mkReconcileService = args: genlib.mkReconcileService (args // { inherit executor tokenVar; });
}
