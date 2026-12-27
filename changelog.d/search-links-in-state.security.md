- App search: links in `~/.local/state/deferred-apps/get` no longer lead to writes in other
  files. An app that can write to this directory could overwrite files that its sandbox
  does not let it change.
