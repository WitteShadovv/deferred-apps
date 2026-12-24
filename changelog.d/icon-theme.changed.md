- `iconTheme.enable` is off by default. The icons of deferred apps do not need the
  icon theme, which adds about 1 GB. `GTK_ICON_THEME` is no longer set; GTK 3 and 4
  do not appear to read it. If you use the theme for your desktop, set `iconTheme.enable = true`
  to keep it.
- Building the first launcher downloads about 50 MiB instead of 215 MiB: icons come
  from the source of the Papirus theme, without GTK, Qt and Python.
