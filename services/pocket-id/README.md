# Pocket ID pairing

Declaratively manage a [Pocket ID](https://pocket-id.org/) instance's
**runtime state** (OIDC clients, user groups, users, and APIs and clients'
access to them) from NixOS, on top of the upstream `services.pocket-id`
module, through Pocket ID's own [`pocket-id/pocketid`][provider] provider.

[provider]: https://registry.terraform.io/providers/pocket-id/pocketid/latest/docs

## Installation

### Include the module

Add this flake as an input and import its `nixosModules.pocket-id` into your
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
          declarative-runtime.nixosModules.pocket-id
          ./host.nix
        ];
      };
    };
}
```

### Requirements

- **Pocket ID 3.x.** The module asserts it. If your nixpkgs has an older one,
  as NixOS 26.11 does, override the package:

  ```nix
  services.pocket-id.package = pkgs-unstable.pocket-id; # any Pocket ID 3.x
  ```

  There's no provider to override: `pkg.nix` builds the matching one (3.1.0).

  If the host ran Pocket ID 2.x before, its first 3.x start needs internet
  access: Pocket ID downloads a tool from GitHub to upgrade its database.

- **A static API key** in a file, given to Pocket ID as
  `services.pocket-id.credentials.STATIC_API_KEY`. Pocket ID wants at least 16
  characters. The provider signs in with the same key, so there's no
  credential to mint. Set `runtime.tokenFile` only if the key reaches Pocket ID
  some other way (for example, through `services.pocket-id.environmentFile`).

## Configuration examples

Set `services.pocket-id.enable = true` (the module asserts it) and declare the
runtime state under `services.pocket-id.runtime`. Each entry's attributes are
**typed options** named after the upstream resource's snake_case attributes
(validated at `nix flake check`; an unknown name or wrong type is a build
error). Clients and users name a managed group by its key, which resolves to
the group's ID, and orders the apply after the group.

Those options are **derived from the provider's own schema** rather than
hand-written, so they track the pinned provider exactly. See
[Provider updates](#provider-updates).

### Groups, users, and clients

```nix
services.pocket-id = {
  enable = true;
  settings.APP_URL = "https://id.example.com";
  credentials = {
    ENCRYPTION_KEY = "/run/secrets/pocket-id-encryption-key";
    STATIC_API_KEY = "/run/secrets/pocket-id-api-key";
  };
  runtime = {
    enable = true;

    group.family.friendly_name = "Family";

    # The key fills `username`
    user.alice = {
      email = "alice@example.com";
      first_name = "Alice";
      groups = [ "family" ];
    };

    # The key fills `client_id`. Only members of `family` can sign in.
    client.photos = {
      name = "Photos";
      callback_urls = [ "https://photos.example.com/auth/callback" ];
      allowed_user_groups = [ "family" ];
      client_secretFile = "/run/secrets/photos-oidc-secret";
    };
  };
};
```

### Public and non-redirect clients

A public client has no secret (such as a phone app), and a backend or
device-code client with no browser redirects passes an empty `callback_urls`:

```nix
services.pocket-id.runtime.client = {
  phone-app = {
    name = "Phone App";
    callback_urls = [ "phoneapp://callback" ];
    is_public = true;
  };

  worker = {
    name = "Worker";
    callback_urls = [ ];
  };
};
```

### An API, and a client's access to it

An API is a resource server that clients get access tokens for, and its
permissions are the scopes they can ask for. `api_client_access` names an API
and a client by their keys:

```nix
services.pocket-id.runtime = {
  api.orders = {
    name = "Orders";
    resource = "https://api.example.com";
    permissions = {
      "orders:read".name = "Read orders";
      "orders:write".name = "Change orders";
    };
  };

  # The key is only a label. The client may get tokens that act for itself
  # (the client credentials grant), with `orders:read` only.
  api_client_access.photos-orders = {
    api_id = "orders";
    client_id = "photos";
    client_permissions = [ "orders:read" ];
  };
};
```

`client_permissions` and `user_delegated_permissions` each tell apart an
empty list (tokens with no permission) from leaving them unset (no tokens of
that kind at all). An access holds everything the client was given for the
API, so access given to it in the web UI is taken away on the next apply.

Removing a client, group, or user from Nix deletes it from Pocket ID on the
next apply. Users and groups made in Pocket ID's web UI aren't touched, but
a declared user's `groups` and a declared client's `allowed_user_groups` are
the whole list: a group added to either in the web UI is taken away again on
the next apply.

## Module options (`services.pocket-id.runtime`)

| Option      | Type        | Default                                                 | Purpose                                                                   |
| ----------- | ----------- | ------------------------------------------------------- | ------------------------------------------------------------------------- |
| `enable`    | bool        | `false`                                                 | Turn on the reconciler.                                                   |
| `baseUrl`   | str         | `http://localhost:<settings.PORT or 1411>`              | URL the provider reaches Pocket ID at.                                    |
| `tokenFile` | null or str | `services.pocket-id.credentials.STATIC_API_KEY or null` | Host path to the static API key (read via `LoadCredential=`, not stored). |

Plus one collection option per modelled provider resource (next section).

## Resources

What each collection accepts comes from the vendored provider schema, not from
this table: the authoritative option list is

```sh
nix build .#checks.x86_64-linux.pocket-id-options-doc     # every option, typed
nix build .#checks.x86_64-linux.pocket-id-schema-coverage # what is covered
```

| Option              | Key defaults | Reference inputs                       |
| ------------------- | ------------ | -------------------------------------- |
| `api`               | `name`       | -                                      |
| `api_client_access` | - (a label)  | `api_id` -> api, `client_id` -> client |
| `client`            | `client_id`  | `allowed_user_groups` -> group         |
| `group`             | `name`       | -                                      |
| `user`              | `username`   | `groups` -> group                      |

A reference names a managed entry by its key, or takes a literal ID for one
that is managed elsewhere. For `api_id`, that includes Pocket ID's own API,
`00000000-0000-0000-0000-000000000000`, whose permissions are admin access to
Pocket ID itself.

Not modelled, each with its reason in `lib.nix`'s `unsupported`:
`application_config` (Pocket ID has exactly one; use
`services.pocket-id.settings`), `one_time_access_token` (one-off sign-in
links), `ldap_sync` (deprecated upstream; Pocket ID already syncs LDAP
hourly), and `scim_service_provider` (not tried yet).

## State

The reconciler runs as Pocket ID's own user and keeps its Terraform state in
`<services.pocket-id.dataDir>/declarative-terraform`, next to Pocket ID's
data, so a backup of Pocket ID's state directory holds both. The state holds
every confidential client's `client_secret` (mode `0600`, owned by Pocket ID's
user).

## Provider updates

The option surface is generated from `provider-schema.json`, a normalized dump
of the provider's schema, committed next to `module.nix`. The provider is built
by `pkg.nix`; after bumping it there:

```sh
nix run .#update-provider-schemas
nix flake check
```

The check names every difference the bump introduces: resources added or
removed, attributes added, removed, or retyped, and any correction in `lib.nix`
that no longer matches the schema. A new resource must either be modelled or
listed in the pairing's `unsupported` set with a reason.

Once this flake's `nixpkgs` input has `terraform-providers.pocket-id_pocketid`
(NixOS/nixpkgs#605649) and Pocket ID 3.x (NixOS/nixpkgs#600960), both vendored
files can be dropped: delete `pkg.nix` and switch `lib.nix` to
`pkgs.terraform-providers.pocket-id_pocketid`, and delete `pocket-id-v3.nix`
and drop its fallback in `checks.nix`.

## Security note

The secret-valued _resource_ attribute `client_secret` (`client`) accepts a
`client_secretFile` form that takes a **host file path** instead of the literal
value. The file is read at apply time via systemd `LoadCredential=` into a
sensitive Terraform variable and **never enters the Nix store**; the generated
`.tf.json` holds only a `${var....}` reference (the same mechanism that
protects the API key). Setting `client_secret` _literally_ still works, but
renders the value verbatim into the **world-readable** `.tf.json` store path.
`client_secret` and `client_secretFile` are mutually exclusive.
