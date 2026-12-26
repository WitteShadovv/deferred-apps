- A system with [nixos-selinux](https://github.com/WitteShadovv/nixos-selinux) now builds if an
  unfree app is in `packages` or `paths`. It stopped with "path ... is not valid".
- `nixos-rebuild build-vm` works with unfree apps, too.
