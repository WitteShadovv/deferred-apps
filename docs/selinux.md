# SELinux and restricted access to the Nix daemon

**Experimental.** The service is tested in virtual machines only, and its options can still change.

Deferred apps are downloaded by the Nix daemon, on behalf of the user who starts
them. Two kinds of users may not talk to it:

- logins confined by SELinux with
  [nixos-selinux](https://github.com/WitteShadovv/nixos-selinux) (`user_u`,
  `staff_u`), unless `security.selinux.nixForConfinedLogins` is on;
- users that `nix.settings.allowed-users` leaves out.

They see the launchers, can start apps that are already in the store, but cannot
download anything. Unconfined logins on an SELinux host are not affected.

## What to do

1. **Preload.** Install what these users need with the system: name the apps in
   `programs.deferredApps.preload`, or install them normally with
   `environment.systemPackages`. It works offline, needs no extra service, and on
   nixos-selinux the app gets the labels of installed software.
2. **The fetch service** described below, if the download has to be deferred.
3. `security.selinux.nixForConfinedLogins = true` gives the users the daemon.
   This undoes much of their confinement: builds run outside of it.

On nixos-selinux, the rebuild warns if confined logins have deferred apps that
they cannot download. The fetch service counts as a remedy for `user_u` and
`staff_u` only: its policy does not let other confined logins, such as `guest_u`,
connect. If these users do not need the apps, silence it with
`programs.deferredApps.silenceConfinedLoginWarning = true`. The warning exists in
the NixOS module only, not in the Home Manager one.

## The fetch service

```nix
programs.deferredApps = {
  enable = true;
  packages = [ pkgs.gimp ];
  systemFetch.enable = true;
  # systemFetch.group = "users";   # default: every local user
};
```

A user can then run `deferred-apps-fetch gimp`, and start the app. The name is the
launcher's: the `pname` of the package, or the key in `extraApps`.

Only the download of an app on the list can be requested, by name. The list is
what the configuration has in package mode: `packages`, `cliPackages`, and
entries of `extraApps` with `package`. Not covered:

- `apps` and `cliApps`, whose store path is only known after evaluating a flake;
- packages that no configured binary cache has, such as most unfree ones. The
  service never builds. Preload them.

It does not help with [flatnix's recipe mode](flatnix.md) either, and neither does
`preload`: that mode asks the Nix daemon at every launch, so these users cannot start
such apps. The rebuild does not warn about this.

The optional [`deferred-apps` command](cli.md) needs the Nix daemon too and does not
know this service. These users can only use `deferred-apps-fetch`.

With `gcRoot = true` (global or per app), the service keeps the app with a
system-wide root in `/var/lib/deferred-apps-fetch/gcroots`. The root goes away at
the next switch when the app is removed from the list, updated, or no longer has
`gcRoot`, also if a download of it is still running then. After disabling the service, delete `/var/lib/deferred-apps-fetch` to let
these apps be collected.
[`keepFor`](options.md#keep-apps-as-long-as-you-use-them) (v0.4.0) has no effect here:
the service does not know when an app is started. The rebuild warns about it.

### How it works, and why there is no polkit rule

systemd listens on `/run/deferred-apps/fetch.sock` and starts one instance of a
service for each connection. The service reads one line, compares it with the
names in the registry (a file in the Nix store), and asks the Nix daemon for the
store path recorded there. The user's text is never used as anything but one side
of that comparison until it has matched.

The obvious alternative is a template unit, `deferred-fetch@NAME.service`, and a
polkit rule that lets users start it. That is dangerous: polkit asks the same
question for *transient* units. As long as the template is on disk, systemd
refuses to create a transient unit with its name. If the template is missing
while the rule is still in effect, any user can run

```
systemd-run --unit=deferred-fetch@x.service COMMAND
```

and `COMMAND` runs as root. This was confirmed in a VM. The two files can come
apart through a mistake in the configuration, or possibly for a moment during a
switch that disables the feature. With a socket there is no rule to be left over:
users never get any right over units, and if a part is missing, the connection
fails.

Other properties:

- It runs as the unprivileged user `deferred-apps-fetch`, without capabilities,
  without network access, and with a read-only file system except for its state
  directory. That user is added to those who may connect to the Nix daemon, but is
  not a trusted user, so the daemon still checks signatures.
- The daemon does the download, so its proxy settings, substituters and SELinux
  domain apply.
- Tools have fixed store paths. Names are limited to 128 letters, digits and
  `._+-`.
- A switch applies a changed list, group or limit at once. Downloads that are
  already running continue, unless the service is disabled.
- Requests for the same app wait for each other. A download that exceeds
  `systemFetch.timeout` (one hour) is stopped. At most 16 requests are open at a
  time, 4 for each user (`maxRequests`, `maxRequestsPerUser`), and a request that
  names no app within 10 seconds is dropped. The lock files are out of reach for
  other users, who could otherwise block an app by holding its lock.
- Nix's messages go to the journal
  (`journalctl -u 'deferred-apps-fetch@*'`), not to the user.

### What it does not protect against

- Users can fill the disk and use bandwidth, within the listed apps and their
  dependencies.
- Someone who may use the service can find out whether an app is on the list. The
  registry is in the world-readable Nix store anyway.
- Several users together can occupy all places for a while. Others then have to
  try again.
- It does not confine or sandbox the app. It runs with the rights of the user who
  starts it.

### On nixos-selinux

Confined logins may not connect to the socket of an ordinary, unconfined service.
With `systemFetch` enabled, the module therefore adds a few rules to the policy
(through `security.selinux.policy.extraRules`): a domain for the service,
`deferred_apps_fetch_t`, a type for its socket, and permission for `user_t` and
`staff_t` domains to connect to it. The domain itself is unconfined, like that of
the Nix daemon; what limits the service are the systemd settings above. The
policy is only written for the default flavor, `fedora`.

Downloaded apps keep the label the daemon gives new store paths, `nix_store_t`.
Confined users may execute it unless the boolean `user_exec_content` (or
`staff_exec_content`) is off. deferred-apps does not change labels, because that
would let confined system services execute the app too. On a host with the
boolean off, preload the apps.

## Tests

```
nix build .#vmTests.system-fetch -L     # plain NixOS, restrictive allowed-users
nix build ./tests/selinux -L            # nixos-selinux in enforcing mode
```

The second one is a flake of its own, so that nixos-selinux does not become an
input of deferred-apps. It is run by hand.
