# Security Policy

deferred-apps generates wrapper scripts and Nix/Home Manager configuration that defer package downloads to first launch. This policy explains how to report a security issue privately.

## Scope

This policy applies to security issues in the deferred-apps repository, including:

- the generated wrapper scripts and their launch behavior
- the NixOS and Home Manager module code in this repository
- anything that could cause a wrapped application to run code other than the intended package

This policy does **not** cover:

- vulnerabilities in the wrapped applications themselves
- vulnerabilities in upstream projects such as NixOS, Nixpkgs, or Home Manager
- local deployment mistakes or unsupported operating environments

If you are unsure whether something is in scope, report it anyway.

## Supported Versions

Security fixes are applied to the latest release first. Earlier releases are not supported; please upgrade before reporting.

## Reporting a Vulnerability

Report vulnerabilities by email to **security@witteshadovv.dev**.

PGP: [FCEB 73CE 73A7 00A8 8548 F25D CB4B BA75 1B7B 4D4D](https://witteshadovv.dev/pgp-key.asc)

Please **do not** open public GitHub issues, discussions, or pull requests for suspected vulnerabilities.

Please include as much of the following as you can:

- affected version or commit
- environment details relevant to reproduction
- clear reproduction steps or proof of concept
- impact assessment and any suggested mitigations
- whether and how you would like to be credited

This project is maintained by a solo developer. As best-effort targets, expect acknowledgement within **72 hours** and an initial triage assessment within **7 days**. The default goal is coordinated disclosure within **90 days**, adjusted by severity and mutual agreement.
