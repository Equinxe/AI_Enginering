### Added

- `Adapters/scripts/clean-worktrees.sh` lists every worktree of the repository and, only with `--remove`, removes a linked one whose branch is an ancestor of `origin/develop` or `origin/main`, as is `origin/<branch>` when it exists, and that holds no uncommitted change and no untracked file. It keeps, and says why, the main checkout, the worktree it runs from, a detached, locked or nested worktree, one holding an initialised submodule and one whose directory is gone. It never passes `--force`, never deletes a branch, locally or on the remote, never prunes, and lists the ignored files `git worktree remove` deletes. A removal git refuses is reported apart from the worktrees it kept and counted once, and the run exits 1. A dry run by default (#577 D3, WU-IAENG-501)

### Fixed

- `release.sh check` fails Step 1 when another worktree has `main` checked out, names that worktree, and says when its directory is gone; `release.sh publish` run off `main` names it too. Before, Step 7 found out when `git switch main` failed at publication time (#577 D2, WU-IAENG-501)
