- Experimental, NixOS only: `keepCompressed = [ "gimp" ]` keeps apps on disk as
  compressed archives. Their first launch unpacks them, so it works without a
  network. A service downloads the archives after the rebuild, without what the
  system already contains, and runs as its own system user. `deferred-apps status` shows which copies are ready.
