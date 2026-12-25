- A content-addressed package is now refused with a clear error. Its launcher could never
  start the app, because Nix only knows the store path after the build.
