- PNG icons of an icon theme are found, not only SVG ones.
- The download notification no longer appears on every launch of apps given by name.
- A dangling or outdated GC root no longer counts as a downloaded package; the
  root of an older version is replaced.
- Packages with several outputs get GC roots too if they are given by name.
- Download errors are shown, and a failed launch sends a notification with the likely
  reason, such as an interrupted download or a full disk.
- Programs in the `bin` output of a package are found for apps from `packages`.
- Option values are no longer expanded by the shell.
