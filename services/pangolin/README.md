# Pangolin pairing

Declaratively manage a [Pangolin](https://github.com/fosrl/pangolin) server's
**runtime state** (its organization, sites, public resources with targets and
rules, private resources, and machine clients) from NixOS, on top of the
upstream `services.pangolin` module, through the
[`stackopshq/pangolin`][provider] provider.

[provider]: https://registry.terraform.io/providers/stackopshq/pangolin/latest/docs

## Installation

### Include the module

Add this flake as an input and import its `nixosModules.pangolin` into your
host. Pointing the input's `nixpkgs` at your own keeps the provider build in
step with the rest of your system.

```nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

    # This repository.
    declarative-runtime.url = "github:youruser/declarative-runtime";
    declarative-runtime.inputs.nixpkgs.follows = "nixpkgs";
  };

  outputs =
    { nixpkgs, declarative-runtime, ... }:
    {
      nixosConfigurations.myhost = nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        modules = [
          declarative-runtime.nixosModules.pangolin
          ./host.nix
        ];
      };
    };
}
```

### Requirements

- **The integration API**:
  `services.pangolin.settings.flags.enable_integration_api = true` (asserted by
  the module).
- **A root API key**: `PANGOLIN_ROOT_API_KEY=<ID>.<secret>` (15 lowercase
  alphanumeric characters for `<ID>`) in Pangolin's `environmentFile`. Point
  `runtime.tokenFile` at the same file so there is no second copy.
- **`grantTokenActions = true`** (or grant actions to the key manually).
  Pangolin creates the root key with no permissions
  ([fosrl/pangolin#4341](https://github.com/fosrl/pangolin/issues/4341)), so
  this option writes them to Pangolin's SQLite database directly.
- **A server admin** before creating an org. Set `adminCredentialsFile` to have
  the reconciler manage it via `pangctl`, or create it manually in the
  dashboard.
- **SQLite backend** (`<dataDir>/config/db/db.sqlite`, the upstream default)
  when using `grantTokenActions` or declaring any `site` (the reconciler waits
  for Gerbil to register an exit node there).

## Configuration examples

Set `services.pangolin.enable = true` (the module asserts it) and declare the
runtime state under `services.pangolin.runtime`. Each entry's attributes are
**typed options** named after the upstream resource's snake_case attributes
(validated at `nix flake check`; an unknown name or wrong type is a build
error). References (`site_id`, `resource_id`, `client_id`, …) name a managed
entry by its Nix key and resolve to Pangolin's numeric ID.

Those options are **derived from the provider's own schema** rather than
hand-written, so they track the pinned provider exactly - see
[Provider updates](#provider-updates).

### An org, a site, and a public resource

```nix
services.pangolin = {
  enable = true;
  baseDomain = "example.com";
  environmentFile = "/run/secrets/pangolin.env"; # SERVER_SECRET, PANGOLIN_ROOT_API_KEY
  settings.flags.enable_integration_api = true;

  runtime = {
    enable = true;
    tokenFile = "/run/secrets/pangolin.env";
    grantTokenActions = true;
    adminCredentialsFile = "/run/secrets/pangolin-admin"; # PANGOLIN_ADMIN_EMAIL, PANGOLIN_ADMIN_PASSWORD

    org = {
      org_id = "home";
      name = "Home";
      subnet = "100.90.128.0/24";
      utility_subnet = "100.96.128.0/24";
    };

    site.house = {
      nice_id = "house";
      newt_id = "housenewtid0000";
      newt_secretFile = "/run/secrets/newt.env"; # bare secret or NEWT_SECRET=...
    };

    resource.wiki = {
      name = "Wiki";
      subdomain = "wiki";
      domain_id = "domain1"; # upstream module's ID for baseDomain
      sso = false;
    };

    target.wiki = {
      resource_id = "wiki";
      site_id = "house";
      method = "http";
      ip = "127.0.0.1";
      port = 3000;
    };
  };
};
```

### Rules

Evaluate rules in ascending `priority` order when `apply_rules = true`:

```nix
services.pangolin.runtime = {
  resource.wiki.apply_rules = true;
  resource_rule = {
    wiki-public = {
      resource_id = "wiki";
      action = "ACCEPT";
      match = "PATH";
      value = "/public/*";
      priority = 1;
    };
    wiki-rest = {
      resource_id = "wiki";
      action = "DROP";
      match = "PATH";
      value = "/*";
      priority = 2;
    };
  };
};
```

### A private resource and a machine client

```nix
services.pangolin.runtime = {
  site_resource.notes = {
    name = "Notes";
    site_id = "house";
    mode = "http";
    domain_id = "domain1";
    subdomain = "notes";
    ssl = true;
    scheme = "http";
    destination = "127.0.0.1";
    destination_port = 3003;
  };

  client.laptop = {
    name = "Laptop";
    olm_id = "laptopolmid0000";
    secretFile = "/run/secrets/laptop.env"; # bare secret or PANGOLIN_CLIENT_SECRET=...
  };

  site_resource_client.laptop-notes = {
    site_resource_id = "notes";
    client_id = "laptop";
  };
};
```

## Module options (`services.pangolin.runtime`)

| Option                 | Type        | Default                               | Purpose                                                                                             |
| ---------------------- | ----------- | ------------------------------------- | --------------------------------------------------------------------------------------------------- |
| `enable`               | bool        | `false`                               | Turn on the reconciler.                                                                             |
| `baseUrl`              | str         | `http://127.0.0.1:<integration_port>` | Integration API base URL, without `/v1`.                                                            |
| `tokenFile`            | str         | -                                     | Host path to the API key, bare or as a `PANGOLIN_ROOT_API_KEY=` line (read via `LoadCredential=`).  |
| `grantTokenActions`    | bool        | `false`                               | Grant the key all actions in Pangolin's SQLite database before each apply.                          |
| `adminCredentialsFile` | null or str | `null`                                | Host path to an env file with `PANGOLIN_ADMIN_EMAIL` and `PANGOLIN_ADMIN_PASSWORD` (for `pangctl`). |
| `org`                  | submodule   | -                                     | The single organization managed by this module.                                                     |

Plus one collection option per other modelled provider resource (next section).

## Resources

What each collection accepts comes from the vendored provider schema, not from
this table: the authoritative option list is

```sh
nix build .#checks.x86_64-linux.pangolin-options-doc     # every option, typed
nix build .#checks.x86_64-linux.pangolin-schema-coverage # what is covered
```

| Option                 | Key defaults | Reference inputs                                           |
| ---------------------- | ------------ | ---------------------------------------------------------- |
| `org`                  | - (single)   | -                                                          |
| `site`                 | `name`       | -                                                          |
| `resource`             | `name`       | -                                                          |
| `target`               | -            | `resource_id` -> resource, `site_id` -> site               |
| `resource_rule`        | -            | `resource_id` -> resource                                  |
| `site_resource`        | `name`       | `site_id` -> site                                          |
| `client`               | `name`       | -                                                          |
| `site_resource_client` | -            | `site_resource_id` -> site_resource, `client_id` -> client |

Unmodelled resources are listed in `lib.nix`'s `unsupported` with a reason.

`org` has `prevent_destroy = true`, so changing `org_id`, `subnet`, or
`utility_subnet` fails the apply rather than wiping the org. If Pangolin
already has `org_id` outside OpenTofu's state, the reconciler imports it.

Leave `site.<name>.docker_socket_enabled` unset when creating a site: Pangolin
only accepts it on update, so setting `false` on a new site fails OpenTofu's
consistency check.

## State

The reconciler runs as Pangolin's user and keeps its Terraform state in
`<services.pangolin.dataDir>/declarative-terraform`, next to Pangolin's data.
The state holds site/client secrets and the org's SSH CA private key in clear,
so it is kept `0700`/`0600`.

## Provider updates

The option surface is generated from `provider-schema.json`, a normalized dump
of the pinned, patched provider's schema, committed next to `pkg.nix`. After
bumping `pkg.nix` or dropping a patch:

```sh
nix run .#update-provider-schemas
nix flake check
```

The check names every difference the bump introduces: resources added or
removed, attributes added, removed or retyped, and any correction in `lib.nix`
that no longer matches the schema. A new resource must either be modelled or
listed in `unsupported` with a reason - it cannot be ignored.

An upstream attribute that becomes **required** turns into a required option,
which fails evaluation for configurations that never set it. That is usually
the right signal, but `forceOptional` in the collection's overlay is the
release valve when it is not.

## Security note

The secret-valued _resource_ attributes `newt_secret` (`site`) and `secret`
(`client`) accept `newt_secretFile` and `secretFile` forms that take a **host
file path** (bare secret, or `NEWT_SECRET=` / `PANGOLIN_CLIENT_SECRET=` in an
env file). Each is read at apply time via systemd `LoadCredential=` into a
sensitive Terraform variable and **never enters the Nix store**; the generated
`.tf.json` holds only a `${var....}` reference (same as `tokenFile`). Setting
the attribute _literally_ still works, but renders the value verbatim into the
**world-readable** `.tf.json` store path. An attribute and its `<attr>File`
form are mutually exclusive.

`adminCredentialsFile` is loaded the same way, but `pangctl` takes the password
on argv, so other local users can see it in the process list while it runs.
