- On NixOS, `config.system.build.deferredApps` downloads or builds all real apps with
  a known package, for a check before a switch, in CI, or to fill a private binary
  cache. The system does not refer to it.
