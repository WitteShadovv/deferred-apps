# Deferred Apps - NixOS Module
#
# Thin wrapper around the shared module factory.
# See ./shared.nix for the implementation.
#
# Example:
#   programs.deferredApps = {
#     enable = true;
#     apps = [ "spotify" "obs-studio" "discord" "blender" ];
#     allowUnfree = true;  # Required for spotify, discord
#   };
#
{
  imports = [
    (import ./shared.nix { target = "nixos"; })
    ./system-fetch.nix
    ./deferred-paths.nix
    ./keep-compressed.nix
    ./confined-logins.nix
  ];
}
