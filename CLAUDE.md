# Working in this repo

## "Commit and push"

Unless told otherwise, "commit and push" means landing the work on the main
line of both repos, not leaving it on a side branch:

- this repo: `main`
- the fork at `gtk/ghostty` (`puntium/ghostty`): `webmux-shell`, the branch
  `.gitmodules` tracks. The fork's own `main` is not its main line, so don't
  merge there.

Push the fork first, then commit the submodule pointer here, so the pointer
never names a commit that isn't on GitHub.

## INTENT.md

`INTENT.md` (repo root) is the record of the maintainer's decisions and
input: what was chosen, when, why. Read it before starting work. Whenever
the user makes a decision, states a preference, or redirects the work, add or
update an entry there in the same change as the work. Don't save these to
agent memory: memory doesn't travel to other checkouts.
