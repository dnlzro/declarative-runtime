# Pocket ID <-> pocket-id/pocketid pairing.
#
# Adds `services.pocket-id.runtime` on top of the upstream `services.pocket-id`
# module. It declares Pocket ID's OIDC clients, groups, users, and APIs. Once
# `pocket-id.service` is up, a run-once reconciler (`declarative-pocket-id`)
# uses OpenTofu to make Pocket ID match.
#
# The provider signs in with Pocket ID's static API key
# (`services.pocket-id.credentials.STATIC_API_KEY`), so there's no credential
# to mint.
#
# It needs Pocket ID 3.x, as the provider does. Both come from nixpkgs; see
# ./README.md for a nixpkgs that is too old to have them.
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

  pocket-id = config.services.pocket-id;
  cfg = pocket-id.runtime;
  tflib = import ./lib.nix { inherit pkgs nix-tf-schema; };

  tf = tflib.pocketIdTfConfig cfg;
in
{
  options.services.pocket-id.runtime = {
    enable = mkEnableOption "declarative Pocket ID clients, groups, users, and APIs, applied with OpenTofu";

    baseUrl = mkOption {
      type = types.str;
      default = "http://localhost:${toString (pocket-id.settings.PORT or 1411)}";
      defaultText = literalExpression ''"http://localhost:''${toString (config.services.pocket-id.settings.PORT or 1411)}"'';
      description = "URL that the OpenTofu provider uses to reach Pocket ID.";
    };

    tokenFile = mkOption {
      type = types.nullOr types.str;
      # Interpolated like the upstream module's LoadCredential= so path literals match.
      default =
        if pocket-id.credentials ? STATIC_API_KEY then "${pocket-id.credentials.STATIC_API_KEY}" else null;
      defaultText = literalExpression "config.services.pocket-id.credentials.STATIC_API_KEY or null";
      example = "/run/secrets/pocket-id-api-key";
      description = ''
        Runtime path to a file containing Pocket ID's static API key.

        This is a path resolved on the target host (e.g. provisioned by
        sops-nix or agenix), NOT a store path: it is handed to the reconciler
        via systemd `LoadCredential=` and never copied into the Nix store.

        Defaults to `services.pocket-id.credentials.STATIC_API_KEY`.
      '';
    };
  }
  // tflib.resourceOptions;

  config = mkIf cfg.enable {
    assertions = [
      {
        assertion = pocket-id.enable;
        message = "services.pocket-id.runtime requires services.pocket-id.enable = true.";
      }
      {
        # The 3.x provider gets 404s from Pocket ID 2.x
        assertion = lib.versions.major pocket-id.package.version == "3";
        message = "services.pocket-id.runtime needs Pocket ID 3.x, but services.pocket-id.package is ${pocket-id.package.version}. Set services.pocket-id.package to a 3.x package.";
      }
      {
        assertion = cfg.tokenFile != null;
        message = "services.pocket-id.runtime requires an API key: set services.pocket-id.credentials.STATIC_API_KEY or services.pocket-id.runtime.tokenFile.";
      }
    ];

    systemd.services.declarative-pocket-id = tflib.mkReconcileService {
      name = "declarative-pocket-id";
      tfConfig = tf.config;
      inherit (tf) credentials;
      afterUnits = [ "pocket-id.service" ];
      healthUrl = "${cfg.baseUrl}/healthz";
      inherit (cfg) tokenFile;
      inherit (pocket-id) user group;
      stateDir = toString pocket-id.dataDir;
    };
  };
}
