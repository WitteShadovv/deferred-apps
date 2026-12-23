- Wrapper scripts can be executed directly by programs that do not use a shell.
- PNG icons keep their file type instead of getting a `.svg` name.
- The download notification no longer appears on every launch in pname mode.
- A dangling or outdated GC root no longer counts as a downloaded package; the
  root of an older version is replaced.
- Packages with several outputs get GC roots in pname mode too.
- Download errors are shown, and a failed launch sends a notification with the likely
  reason, such as an interrupted download or a full disk.
- Programs in the `bin` output of a package are found in package mode.
- Option values are no longer expanded by the shell.
