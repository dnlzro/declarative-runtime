# pocket-id/pocketid Terraform/OpenTofu provider, built from source.
#
# nixpkgs has it as `terraform-providers.pocket-id_pocketid` since
# NixOS/nixpkgs#605649 (merged 2026-12-21), but that isn't in nixos-unstable
# yet. Building it here means a host only has to override Pocket ID itself.
# Once the flake's nixpkgs has it, delete this file and use that one in
# ./lib.nix.
#
# The provider's major version has to match Pocket ID's; ./module.nix asserts
# that.
#
# To update: bump `rev`, then refresh `hash` (source) and `vendorHash` (Go
# module set) together, and run `nix run .#update-provider-schemas`.
{ pkgs }:
pkgs.terraform-providers.mkProvider {
  owner = "pocket-id";
  repo = "terraform-provider-pocketid";
  rev = "v3.1.0";
  spdx = "MIT";
  hash = "sha256-WG2MmgojOd0FDYtap3KBh8WJv4Wt2ZK1oLmNnMnG5FI=";
  vendorHash = "sha256-dX3VW+4k/4A++qU3Z48jKQzxXYZyKZineTdXFNHWyzQ=";
  homepage = "https://registry.terraform.io/providers/pocket-id/pocketid";
}
