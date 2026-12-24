- Experimental: with `updates = "background"`, an app whose update is not downloaded
  yet starts in the version you used last, and the update is downloaded behind it. A
  notification says so and names both versions. If it cannot be sent, the launch
  waits as before; "Do not disturb" hides it. After `updatesMaxAge`, 7 days by default, it waits too.
- `deferred-apps status` shows updates that are missing or downloading, how long
  `keepFor` still protects an app, and the folders of `paths`.
