- With `flatnix.enable`, a launcher that downloads an app again also adds its garbage
  collection root again. Before, every garbage collection could remove the app if Nix had
  forgotten the root.
