- In the modules, an app that is listed twice in the same way counts once. If the
  entries differ, or two apps have the same name or `.desktop` file, the configuration fails with an
  explanation.
- Launchers offer their app for the file types and links in the desktop entry of its
  package, if that is known without a download. So an app that is not downloaded yet
  can become the default browser or mail program. Set
  `extraApps.<name>.mimeTypes = [ ]` to turn this off.
- An `exe` that is a path, such as `../libexec/app`, needs `createTerminalCommand = false`.
- If a package is also installed in the normal way, it wins over its launcher.
- Terminal commands also exist in their original spelling, such as `Telegram`.
