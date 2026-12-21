# stackopshq/pangolin Terraform/OpenTofu provider, built from source.
#
# Not packaged in nixpkgs, so vendored here via `terraform-providers.mkProvider`.
# The patches let Nix set site/client credentials up front (so Newt and the CLI
# can be configured ahead of time) and set `ssl` on private HTTP resources.
# Drop each patch once an upstream release includes it.
#
# To update: bump `rev`, refresh `hash` and `vendorHash` together, then run
# `nix run .#update-provider-schemas`.
{ pkgs }:
(pkgs.terraform-providers.mkProvider {
  owner = "stackopshq";
  repo = "terraform-provider-pangolin";
  rev = "v1.7.1";
  spdx = "MPL-2.0";
  hash = "sha256-XEcE7YdAMmtGsD/C4njZ188JJdmCfB+nyQAW4npuN4k=";
  vendorHash = "sha256-cuK6e9jQgG031An+MBfmPle1C+65cvsy1SSW8eup1iE=";
  homepage = "https://registry.terraform.io/providers/stackopshq/pangolin";
}).overrideAttrs
  (prevAttrs: {
    patches = (prevAttrs.patches or [ ]) ++ [
      # Allow configuring a site's nice_id, newt_id, and newt_secret.
      # https://github.com/stackopshq/terraform-provider-pangolin/pull/90
      ./patches/site-credentials.patch
      # Allow setting `ssl` on private HTTP resources (upstream only reads it).
      # https://github.com/stackopshq/terraform-provider-pangolin/pull/89
      ./patches/site-resource-ssl.patch
      # Allow configuring a client's olm_id and secret.
      # https://github.com/stackopshq/terraform-provider-pangolin/pull/91
      ./patches/client-credentials.patch
    ];
  })
