- Apps from `packages` and `cliPackages` that are downloaded already start faster. In our
  measurement, the launcher added about 5 ms instead of 17 ms in v0.4.0. The first start
  after a login takes as long as before, and so does every start with `keepFor` or with
  updates in the background.
