- Nested packages without a main program, such as `kdePackages.kate`, now start
  the program named by the last part (`kate`). Before, the launch failed after
  the download.
  Their terminal command changes too. If two apps now have the same command, the
  rebuild stops: set `createTerminalCommand = false` for one of them.
