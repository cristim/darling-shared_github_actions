# guest-test

Command line tests in a Darling guest on arm64 and x86_64. A push to `guest-test/run` starts a run.

- `request`: `DARLING=owner/darling@ref`, any number of `SUB=path=owner/repo@ref` and `BUILD=directory`,
  optionally `CPU=arm64` or `CPU=x86_64`. Refs need at least one `BUILD`.
- `tests`: one `<seconds> <path in the darling tree> [arguments]` per line. `.c` and `.m` files are
  compiled (flags from their `// CFLAGS:` line), `.sh` and `.py` run with the guest's sh and python2.7.
  `// ARGS:` lines aren't read. A `.sh` or `.py` file is copied alone, without its fixtures. A test
  that names a framework in lowercase (`-framework foundation`) doesn't compile on Linux.

The newest nightly gets the requested directories built from its commit plus each ref's own changes.
Tests run on the plain nightly (`before`) and with those directories replaced (`after`); only `after`
failures make the run red. Without `BUILD` there is one arm, `plain`.
A ref that conflicts that way, or is merged upstream but newer than the nightly, is taken with the upstream
commits since; the summary and `shas` say so. Only the `BUILD` directories come from that newer tree, the
rest stays the nightly's, so an `after` failure can also come from the mix.

Artifacts, kept 14 days: `logs-<cpu>` (one log per test, `results.tsv`, the resolved commits), `build-logs`
and `build`.

Not covered: the Linux part of Darling, GUI tests, anything that needs Apple software.
