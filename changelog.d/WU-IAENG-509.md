### Security

- On a public repository the Control Path Guard runs only if an Actions event policy allows `pull_request_target`. Since 2 December 2026 GitHub blocks that event by default on public repositories. A blocked guard does not run, so it does not fail either, and a Pull Request that changes a control path merges unguarded. `Adapters/scripts/setup-branch-protection.sh` now checks this, read-only, and reports it when the policy is missing (#584, WU-IAENG-509):
  - It reads the repository's `visibility`. A private or internal repository is skipped with no policy read, since the default block does not apply there. Any other answer, an empty one included, is checked.
  - It reads `GET repos/{repo}/actions/policies` and the detail of each policy. The guard is established when an active policy names `.github/workflows/control-path-guard.yml` exactly, excludes nothing, and has at least one event rule, each of which allows `pull_request_target`. No other active policy that may reach that file may have an event rule without it. A policy that includes `~ALL`, a pattern, or any entry that is not a plain path counts as reaching the file, so what the check cannot evaluate fails closed.
  - A read that fails, a policy id that is not a number, or an answer jq cannot read leaves the guard not established. The check fails closed.
  - `--check-actions-policy` reads and prints the verdict alone. It exits 0 when the guard can run or the repository is private or internal, and 1 otherwise. It refuses `--only` and does nothing off GitHub.
  - A full run still applies branch protection, which does not depend on the policy, then prints the verdict and exits 1 when the guard is not established.
  - The report names the Director's steps in GitHub, by hand. The script never writes a policy or any setting.

### Changed

- `Adapters/scripts/install.sh` lists the Actions event policy among what it does not install, and names the read-only check, `setup-branch-protection.sh --check-actions-policy` (#584, WU-IAENG-509).

### Notes

- An adopting project with a public repository runs `./ia-engineering/Adapters/scripts/setup-branch-protection.sh <owner>/<repo> --check-actions-policy` once. If it reports the guard not established, the Director creates the policy it describes: under Settings > Actions, an active policy that targets `.github/workflows/control-path-guard.yml` alone and restricts action events while allowing `pull_request_target`. Then the Director runs the check again. Nothing changes for a private or internal repository.
