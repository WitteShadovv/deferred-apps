## What and why

-

## Checks

- [ ] `./scripts/quality-gates.sh`
- [ ] `nix build .#vmTests.first-launch` if the launch or download code changed
- [ ] tests added or updated if the behavior changed
- [ ] docs updated and a file added to `changelog.d/` if users notice the change
