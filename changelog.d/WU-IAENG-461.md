### Added

- `validate-framework.sh` section 24 refuses a `grep` call whose pattern comes from a variable with no `--`, `-e` or `-f` before it, in `Adapters/git-hooks`, `Adapters/scripts` and `Adapters/ai-runtimes`, the script and hook test suites included, so a value that begins with a dash can never be read as an option; a call that cannot be read so is named in `GREP_OPERAND_ALLOW`, and an entry that names no call fails (#482, WU-IAENG-461)

### Fixed

- The script and hook test suites pass every `grep` pattern taken from a variable after `--`, as WU-IAENG-427 did for the scripts: 27 calls, none of whose patterns begins with a dash today, so no test changes meaning (#482, WU-IAENG-461)
