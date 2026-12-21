### Fixed

- `Registry/work-units.yml` parses as YAML again: the four titles that held a colon followed by a space (WU-IAENG-299, WU-IAENG-356, WU-IAENG-387, WU-IAENG-470) are quoted, each with the same text as before (#589, WU-IAENG-476)
- The WU-IAENG-469 registry title gives its check counts per platform: 70 on Windows and 71 on Linux, where the dangling-link line check runs, and 6 and 7 for review round 2 (#589, WU-IAENG-476)
- `Adapters/ai-runtimes/claude-code/TROUBLESHOOTING.md`, entries C and D, name the three PreToolUse guards in force since WU-IAENG-475, `block-generic-dispatch.sh` among them, in place of two (#589, WU-IAENG-476)
- `Adapters/ai-runtimes/claude-code/TROUBLESHOOTING.md`, entry G: when the datum is only in a Pull Request body, a comment or a review, the reader goes straight to the comment step; step 2 carries the work over to a clean branch by cherry-pick or new commits, never by a rebase or an amend of the old branch (#589, WU-IAENG-476)
- `Governance/TROUBLESHOOTING.md`, entry Y, gives the local submodule URL relative to the project (`../<clone>`), so that no workstation path lands in `.gitmodules`, where `Adapters/scripts/data-policy-scan.sh` refuses it (#589, WU-IAENG-476)
