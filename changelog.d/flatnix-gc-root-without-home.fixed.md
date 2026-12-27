- With flatnix's recipe mode and `gcRoot = true` or `keepFor`, a launcher says that it makes no GC
  root if neither `HOME` nor `XDG_DATA_HOME` is set. Before, root got the directory `/.local`.
