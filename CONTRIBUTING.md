# Contributing to Deferred Apps

Thanks for contributing.

Deferred Apps is a small project with a strict bar for correctness: wrappers must stay lightweight, documentation must match behavior, and contributor changes should be easy to review.

## Before You Start

- Read the [README](README.md) for user-facing behavior and examples.
- Read [TESTING.md](TESTING.md) before changing code or tests.
- If you are changing core behavior, skim `AGENTS.md` for architecture notes and common pitfalls.
- Keep changes focused. Small, reviewable patches are preferred.

## Development Setup

### Requirements

- [Nix](https://nixos.org/)
- Flakes enabled
- A Linux environment for the full test and module workflow

### Enter the development shell

```bash
nix develop
```

This provides the tools used by local checks and CI.

## Recommended Workflow

1. Start from a clean branch.
2. Understand the requirement before editing code.
3. Add or update tests first when behavior changes.
4. Implement the smallest change that satisfies the requirement.
5. Update docs in the same patch when user-facing behavior or options change.
6. Run local quality gates before opening a PR.

## Required Quality Gates

Run these before submitting a pull request:

```bash
nix flake check
statix check .
deadnix --fail -L .
nix fmt . -- --check
```

If any check fails, fix it before requesting review.

## Testing Expectations

### When tests are required

Add or update tests for:

- library behavior in `package.nix`
- module option behavior in `modules/shared.nix`
- regression fixes
- new configuration surface
- collision detection or closure-size-sensitive behavior

Documentation-only changes usually do not need new tests, but they should still keep examples and option references accurate.

### Pick the right test style

- Use `mkCheck` for pure evaluation assertions.
- Use `mkBuildCheck` for wrapper output structure.
- Use `mkClosureCheck` for closure-size and dependency guarantees.
- Use `testShouldFail` / `testListShouldFail` for expected failures.

See [TESTING.md](TESTING.md) for categories, commands, and manual checks.

## Documentation Parity

Documentation is part of the product.

If your change affects user-visible behavior, also update the relevant docs in the same PR:

- `README.md` for user-facing configuration and behavior
- `TESTING.md` for contributor-facing test guidance
- inline code comments where they explain non-obvious design constraints

Examples in documentation should be realistic and consistent with the current module surface.

## Commit Messages

Use concise, descriptive commits:

```text
<type>: <short description>
```

Common types:

- `feat`
- `fix`
- `docs`
- `test`
- `refactor`
- `chore`

Examples:

- `fix: prevent terminal command collisions in cli mode`
- `docs: document cliPackages and notification overrides`

## Pull Requests

PRs should explain both the change and the reason for it.

Include:

- a short summary
- relevant context or linked issue
- tests run locally
- screenshots or launcher behavior notes if desktop-facing behavior changed

Before opening a PR, confirm:

- the patch is scoped and reviewable
- tests and checks are green locally
- docs were updated for any user-facing change
- no unrelated cleanup was bundled in

## Issue Reports and Feature Requests

Please use the GitHub issue templates.

For bugs, include:

- Nix / NixOS / Home Manager context
- whether you used `packages`, `apps`, `cliPackages`, `cliApps`, or `extraApps`
- the exact error message
- a minimal reproducer when possible

## Review Guidelines

The fastest-reviewed contributions tend to:

- preserve existing architecture
- avoid expanding closure size accidentally
- include regression coverage
- keep option docs synchronized with `modules/shared.nix`
- explain tradeoffs clearly when behavior changes

## Need Help?

If you are unsure whether a change belongs in this project, open an issue or draft PR with the proposed approach before doing a large implementation pass.
