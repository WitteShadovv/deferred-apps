# Changelog fragments

A change that users notice adds one file here instead of editing
`CHANGELOG.md`, so that pull requests do not conflict:

    changelog.d/<name>.<type>.md

- `<name>`: lower-case words joined by hyphens, for example the branch name
- `<type>`: `added`, `changed`, `deprecated`, `removed`, `fixed` or `security`, or
  `upgrading` for what users may have to do; it comes first in the notes

The file holds Markdown list items and nothing else. Indent continued lines by
two spaces:

    - Notifications can be turned off per app with
      `extraApps.<name>.showNotification`.

`just lint` validates the files. Preparing a release moves them into
`CHANGELOG.md`, which also becomes the text of the GitHub release.
