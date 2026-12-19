# Pocket ID 3.x, for the VM test only.
#
# The pairing needs Pocket ID 3.x, which the flake's nixpkgs doesn't have yet,
# so this builds it from nixpkgs master's recipe (NixOS/nixpkgs#600960),
# trimmed to what a Linux VM test needs. It is not exported: users bring their
# own Pocket ID through `services.pocket-id.package`.
#
# Delete this file (and the fallback in ./checks.nix) once the flake's nixpkgs
# has Pocket ID 3.x; ./checks.nix stops calling it on its own in the meantime.
{
  lib,
  fetchFromGitHub,
  fetchurl,
  go_1_27,
  buildGo127Module,
  stdenvNoCC,
  nodejs,
  pnpm_12,
  fetchPnpmDeps,
  pnpmConfigHook,
  pnpmBuildHook,
}:
let
  # 3.2.0 requires Go 1.27.4; pinned nixpkgs has 1.27.3.
  go =
    if lib.versionAtLeast go_1_27.version "1.27.4" then
      go_1_27
    else
      go_1_27.overrideAttrs {
        version = "1.27.4";
        src = fetchurl {
          url = "https://go.dev/dl/go1.27.4.src.tar.gz";
          hash = "sha256-c8+4VxrsDAEXdofbhxY9Rqog6XeWcncokaoXZU2aYJk=";
        };
      };
in
(buildGo127Module.override { inherit go; }) (finalAttrs: {
  pname = "pocket-id";
  version = "3.2.0";

  src = fetchFromGitHub {
    owner = "pocket-id";
    repo = "pocket-id";
    tag = "v${finalAttrs.version}";
    hash = "sha256-yOCAb7bWNqfNTLtPEGZEN5Ul50SPbgPkHmOVpKbImAQ=";
  };

  sourceRoot = "${finalAttrs.src.name}/backend";

  vendorHash = "sha256-6YJ0K5KQ+k6WOs5eBBSFRiHdwtp1Z7aJmfA79vmWdxI=";

  env.CGO_ENABLED = 0;
  ldflags = [
    "-X github.com/pocket-id/pocket-id/backend/internal/version.Current=${finalAttrs.version}"
    "-buildid=${finalAttrs.version}"
  ];

  preBuild = ''
    cp -r ${finalAttrs.frontend}/lib/pocket-id-frontend/dist frontend/dist
  '';

  doCheck = false;

  preFixup = ''
    mv $out/bin/cmd $out/bin/pocket-id
  '';

  frontend = stdenvNoCC.mkDerivation {
    pname = "pocket-id-frontend";
    inherit (finalAttrs) version src;

    nativeBuildInputs = [
      nodejs
      pnpmConfigHook
      pnpmBuildHook
      pnpm_12
    ];
    pnpmDeps = fetchPnpmDeps {
      inherit (finalAttrs) pname version src;
      pnpm = pnpm_12;
      fetcherVersion = 5;
      hash = "sha256-T5qyPwyJAksGtwfD2s+WflDPcTHbKmERT02MG3MUuOU=";
    };

    env.BUILD_OUTPUT_PATH = "dist";

    pnpmWorkspaces = [ "pocket-id-frontend" ];

    installPhase = ''
      runHook preInstall

      mkdir -p $out/lib/pocket-id-frontend
      cp -r frontend/dist $out/lib/pocket-id-frontend/dist

      runHook postInstall
    '';
  };

  meta.mainProgram = "pocket-id";
})
