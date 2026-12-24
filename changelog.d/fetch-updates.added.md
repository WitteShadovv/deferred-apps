- `deferred-apps fetch --updates` downloads updates, but only of apps that you use. It
  finds apps with `gcRoot`, `keepFor` or `updates = "background"`.
- `deferred-apps doctor --online` finds apps that cannot start, because no cache has them
  and what is needed to build them is gone.
