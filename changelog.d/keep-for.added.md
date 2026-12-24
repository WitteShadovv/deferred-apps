- Experimental: `keepFor = "60d"` protects a downloaded app from garbage collection
  until it was not started for that long. A systemd user timer then removes the
  protection. `extraApps.<name>.keepFor` sets it for one app.
