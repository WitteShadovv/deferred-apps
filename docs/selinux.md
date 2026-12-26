# SELinux and restricted access to the Nix daemon

The Nix daemon downloads deferred apps for the user who starts them. Some users may not talk to it:

- logins confined by SELinux with [nixos-selinux](https://github.com/WitteShadovv/nixos-selinux) (`user_u`, `staff_u`), unless `security.selinux.nixForConfinedLogins` is on
- users that `nix.settings.allowed-users` leaves out

They see the launchers and can start apps that are already in the store. They cannot download anything.

## What to do

1. Install the apps these users need with `environment.systemPackages`. This is the simplest way and works offline.
2. Use the fetch service below if the download has to be deferred.
3. `security.selinux.nixForConfinedLogins = true` gives confined users the daemon. This undoes much of their confinement, because builds run outside of it.

On nixos-selinux, the NixOS module warns at the rebuild if confined logins have deferred apps that they cannot download. The fetch service only solves this for `user_u` and `staff_u`, since other confined logins such as `guest_u` may not connect to it. To silence the warning set `programs.deferredApps.silenceConfinedLoginWarning = true`.

## The fetch service

```nix
programs.deferredApps = {
  enable = true;
  packages = [ pkgs.gimp ];
  systemFetch.enable = true;
  # systemFetch.group = "users";   # default: every local user
};
```

A user runs `deferred-apps-fetch gimp` and can then start the app. The name is the `pname` of the package or the key in `extraApps`.

Users can only request apps from `packages`, `cliPackages` and entries of `extraApps` with `package`. The service does not cover:

- `apps` and `cliApps`
- packages that no configured binary cache has, such as most unfree ones, because the service never builds
- [flatnix's recipe mode](flatnix.md), which needs the Nix daemon at every launch

The [`deferred-apps` command](cli.md) needs the Nix daemon too, so these users can only use `deferred-apps-fetch`.

With `gcRoot = true`, the service keeps the app with a root in `/var/lib/deferred-apps-fetch/gcroots`. A switch removes the root if the app was updated, removed from the list or no longer has `gcRoot`. Delete `/var/lib/deferred-apps-fetch` after you turn the service off. [`keepFor`](options.md#keep-apps-as-long-as-you-use-them) has no effect here, and the rebuild warns about it.

### How it works

systemd listens on `/run/deferred-apps/fetch.sock` and starts one instance of the service for each connection. The service reads one line and compares it with the names in the registry, a file in the Nix store. If a name matches, it asks the Nix daemon for the store path from the registry.

- It runs as the unprivileged user `deferred-apps-fetch`. It has no capabilities and no network access, and it can only write to its state directory.
- This user may connect to the Nix daemon but is not a trusted user. The daemon still checks signatures.
- The daemon does the download with its own proxy settings, substituters and SELinux domain.
- Users get no rights over systemd units. A polkit rule for a template unit would let them run any command as root with `systemd-run` whenever the unit file is missing.
- A download stops after `systemFetch.timeout`, one hour by default. At most 16 requests can be open and 4 for each user (`maxRequests`, `maxRequestsPerUser`).
- A switch applies a changed list, group or limit at once. Running downloads continue unless you turn the service off.
- Nix's messages go to the journal: `journalctl -u 'deferred-apps-fetch@*'`.

### What it does not protect against

- Users can fill the disk and use bandwidth with the listed apps and their dependencies.
- Every user can find out which apps are on the list, because the registry is in the Nix store.
- Several users together can use up all requests for a while.
- The app is not sandboxed. It runs with the rights of the user who starts it.

### On nixos-selinux

Confined logins may not connect to the socket of an unconfined service. With `systemFetch` on, the module adds rules to the policy through `security.selinux.policy.extraRules`. They define the domain `deferred_apps_fetch_t` and a type for its socket, and let `user_t` and `staff_t` domains connect. The domain itself is unconfined, like that of the Nix daemon. The systemd settings above limit the service. The policy is only written for the default flavor `fedora`.

Downloaded apps keep the label `nix_store_t`. Confined users may execute it unless the boolean `user_exec_content` or `staff_exec_content` is off. Install the apps normally on such a host.

The [app search](../search/README.md) with flatnix writes to `/var/lib/deferred-apps-search`. The module gives this directory the type `deferred_apps_search_var_lib_t` and lets `user_t` and `staff_t` write there. The search also needs the Nix daemon, so set `security.selinux.nixForConfinedLogins = true` for these logins.

If you use Home Manager as a part of NixOS, import the NixOS module of Deferred Apps as well. You do not have to enable it. Without it, the rebuild fails if Home Manager has an unfree app in `packages`.

## Tests

```bash
nix build .#vmTests.system-fetch -L     # plain NixOS, restrictive allowed-users
nix build ./tests/selinux -L            # nixos-selinux in enforcing mode
```

The second one is a flake of its own and is run by hand.
