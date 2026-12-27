- App search: a link in place of a lock file or a temporary file in
  `~/.local/state/deferred-apps/get` no longer leads to a write in another file. An app
  with access to this directory could overwrite files that its sandbox does not let it change.
