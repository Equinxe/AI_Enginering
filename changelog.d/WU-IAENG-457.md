### Changed

- `install-hooks.sh` refuses a project whose `.claude` is a link. When `.claude` is a symbolic link or a Windows junction, a run used to write `settings.json` into the directory the link leads to, and `--check` reported nothing. A run now refuses every such link, wherever it leads: it writes nothing (no directory, no temporary file, no `.gitattributes` line), exits 1, names where the link leads and gives one remedy, to replace the link with a directory of the project's own. `--check` reports the link as a fault, so it exits 1, and reads nothing behind it. `install-skills.sh` applies the same rule to `.claude`, `.claude/skills` and each `.claude/skills/<name>` it writes. No option installs through the link; an explicit opt-in for a project that shares `.claude/` on purpose is #545 (part of #282, WU-IAENG-457)

### Fixed

- `install-hooks.sh` and `install-skills.sh` no longer append their line to a `.gitattributes` that is a symbolic link, nor count the line present when the file such a link leads to holds it. The append wrote into the file the link leads to, or created one where a dangling link pointed, and git 2.32 and newer does not read such a `.gitattributes` at all. A run now writes nothing, prints the line a file of the project's own needs, and exits 1, and `--check` reports a fault (part of #255, WU-IAENG-457)

### Notes

- A project whose `.claude/` is a link gets exit 1 from both `install-hooks.sh` and `install-skills.sh`. One whose `.claude/skills` or a skill's directory is a link gets it from `install-skills.sh` alone: `install-hooks.sh` writes nothing there. Each installer's `--check` reports a link on the path that installer writes to as a fault (and the full `check-framework-drift.sh`, which runs both `--check`, lists it; session start's `--quick` run does not), until the link is replaced by a directory of the project's own. A project whose `.gitattributes` is a symbolic link gets exit 1 from both installers, and a fault from each `--check`, until the link is replaced by a file of its own (WU-IAENG-457)
