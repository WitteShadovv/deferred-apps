---
name: Bug report
about: Report incorrect behavior, regressions, or integration problems
title: "bug: "
labels: [bug]
assignees: []
---

## Summary

What happened?

## Reproduction

Provide the smallest reproduction you can.

```nix
# Minimal flake/module/home-manager snippet if relevant
```

Steps:

1. 
2. 
3. 

## Expected Behavior

What should have happened?

## Actual Behavior

What happened instead?

Include the exact error message if there is one.

```text
paste error output here
```

## Configuration Context

- Deferred Apps mode: `packages` / `apps` / `cliPackages` / `cliApps` / `extraApps`
- Target: `NixOS` / `Home Manager standalone` / `Home Manager on NixOS`
- Package or app name(s):
- `allowUnfree` used?: yes / no / not relevant
- `gcRoot` used?: yes / no
- Custom `flakeRef` used?: yes / no
- Custom `extraApps` overrides used?: yes / no

## Environment

- System: `x86_64-linux`, `aarch64-linux`, etc.
- Nix version:
- NixOS release (if applicable):
- Home Manager release (if applicable):
- Deferred Apps revision/commit:

## Checks

What did you already try?

- [ ] `nix flake check`
- [ ] `nixos-rebuild build` or `home-manager build`
- [ ] reproduced with a minimal configuration
- [ ] checked whether the package works without Deferred Apps

## Additional Context

Anything else that would help diagnose the issue?
