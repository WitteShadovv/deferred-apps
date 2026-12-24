# Changelog fragments

If users notice your change, add one file here and leave `CHANGELOG.md` alone. This way pull requests do not conflict.

    changelog.d/<name>.<type>.md

- `<name>`: lower-case words joined by hyphens, for example the branch name
- `<type>`: `added`, `changed`, `deprecated`, `removed`, `fixed`, `security` or `upgrading`

Use `upgrading` for what users may have to do. It comes first in the notes.

The file holds only Markdown list items. Indent continued lines by two spaces:

    - Notifications can be turned off per app with
      `extraApps.<name>.showNotification`.

`just lint` checks the files. Preparing a release moves them into `CHANGELOG.md`, which also becomes the text of the GitHub release.
