### Added

- `Workflows/RELEASE.md`, A Release That Fixes a Reported Vulnerability: the Security Engineer updates the draft security advisory each time a fix merges into `develop`. Every text written into the draft comes from a file, never from the command line, whose shell changes backticks, `$` and quotes without saying so. After each write the draft is read back and checked to be still a draft. Publication is unchanged, with the Director's approval (#577, D6, WU-IAENG-508)

### Changed

- `Workflows/FEATURE_DEVELOPMENT.md` Step 8 item 6: whoever ran item 5 deletes the merged branch, locally and on the remote. The merge takes no delete option, and the host's automatic deletion of merged branches stays off. The item never deletes `main`, `develop` or a `release/*` branch. When the runtime refuses the remote deletion, the branch is not deleted another way: the refusal is reported, and a human runs the command if the Director decides the branch goes. The Exit Criteria say the branch is deleted on the remote too (#577, C5, WU-IAENG-508)
- `Workflows/RELEASE.md` Steps 6 and 10: the release merge deletes no branch. The Release Manager deletes the bump and back-merge branches once merged into `develop`, and each fix branch once merged into `release/vX.X.X`, and never a `release/*` branch (#577, C5, WU-IAENG-508)
- `Workflows/RELEASE.md` Step 2 item 4: the `CHANGELOG.md` section is the release notes that Step 7 publishes as written. It is read and corrected on the bump, and the bump review reads it the same way. A correction found after Step 3 is a Step 4 fix (#577, D7, WU-IAENG-508)
- `Workflows/RELEASE.md` Step 11: the retrospective is recorded before the first Work Unit planned after the release is tagged. When milestones overlap, the bound does not reach back to Work Units planned before the tag. The Output and Exit Criteria use the same deadline, and so do the closing text of `Adapters/scripts/release.sh publish` and its test (#513, WU-IAENG-508)

### Notes

- Not taken: #577 D5, the release step that lists the fixed issues, belongs to another Work Unit. Step 2 adds no separate writer to read the release notes: under the Economy Rules a document-only Pull Request gets one review, so adding that read is a Director decision. `Workflows/HOTFIX.md` does not yet send a hotfix for a reported vulnerability to the new advisory section.
