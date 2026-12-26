# What the tests of the app search share. They add this to a desktop session.
#
# The app is only in the list of the search, not in the configuration. Its lookup
# evaluates the nixpkgs of the test, which the registry names as on every NixOS that is
# built from a flake.
{ self }:

{
  module =
    { lib, ... }:
    {
      programs.deferredApps = {
        packages = lib.mkForce [ ];
        search.enable = true;
      };
      nix.registry.nixpkgs.to = {
        type = "path";
        path = self.inputs.nixpkgs.outPath;
      };
      # The lookup takes more than 400 MB next to the desktop
      virtualisation.memorySize = lib.mkForce 4096;
    };

  # Python for the test script, after the helpers of the session
  helpers = ''
    def downloads() -> str:
        """The packages that the cache was asked for. A lookup only reads *.narinfo."""
        return machine.execute("journalctl -b -o cat -u slow-cache | grep -F 'GET /nar/'")[1]


    def state() -> str:
        """What the window of the search does, from its processes. Empty if there is none."""
        processes = machine.execute("pgrep -u alice -af '[m]ain.py (open|run) '")[1]
        if " --accept " in processes:
            return "download"
        if "main.py run " in processes:
            return "lookup"
        # It asks, shows the list or tells about an error
        return "waiting" if processes else ""


    def nothing_left() -> bool:
        """No window, no download and no Nix of the user."""
        nix = machine.execute("pgrep -u alice -af '(^|/)[n]ix-(store|instantiate)'")[1]
        return not state() and not nix


    def seen(name: str) -> None:
        """A picture of the screen, after the animations."""
        machine.sleep(2)
        machine.screenshot(name)
  '';
}
