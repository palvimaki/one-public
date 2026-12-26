# One

One is a native plain text editor for Mac, Windows and Linux. Read `README.md` and the guide of your platform in `Desktop/`.

- Mac: Swift, AppKit and SQLite in `Apple/`. Windows and Linux: C++17 in `Desktop/`.
- Basic editing works offline and without an account. Keep it so.
- Use invented text in tests and examples. One keeps the history of each draft on the disk.
- Open pull requests against `main`.

## Cloud agent sessions

- Start from the current `main`. The Linux job in `.github/workflows/desktop.yml` is the complete check. It needs no screen.
- With root rights, install the packages with the `apt-get` line of that job. Without root rights on Debian 13, run `bash Scripts/cloud-setup.sh` and then `source ~/one-linux/env.sh`.
- Then run the commands of the step "Build and test without a display". They take about 30 seconds.
- The Mac application, signing and visual checks need a Mac. The Windows build needs Windows.
- Report the commit, commands, exit codes and results. Do not merge, tag or release.
