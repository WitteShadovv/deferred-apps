# What a NixOS or Home Manager configuration ends up installing, the launchers
# included. Only for warnings and assertions: options that decide what is installed
# must not depend on it.
{
  lib,
  target,
  config,
}:

lib.filter lib.isDerivation (
  if target == "nixos" then
    config.environment.systemPackages
    ++ lib.concatMap (user: user.packages) (lib.attrValues config.users.users)
  else
    config.home.packages
)
