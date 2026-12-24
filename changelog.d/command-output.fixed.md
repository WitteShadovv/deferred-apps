- `deferred-apps fetch`, `clean`, `stop` and `rescue` exit with status 1 if the program
  that reads their output ends before the work is done. Before, the status was 0.
- `deferred-apps` works without an input, output or error stream. It says when it cannot
  write its output to a full disk.
