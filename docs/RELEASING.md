# Making a release

1. **CI is green** on the commit to release. CI runs every test against stand-ins for `claude`; for step 2's test that
   is only a rehearsal, which shows that the test still fits `cc-parallel`.
2. **`bash tests/real-claude.sh` passes** on that commit, on a machine where `claude` is signed in. Stand-ins only
   refuse what we thought of: from 0.2.39 to 0.2.46 no review could save its verdict, because Claude Code never
   matches a `Write(path)` rule, and CI stayed green. Put its last line and the Claude Code version in the release's
   pull request or notes. Update Claude Code first, so that the test meets what new users will have.
   - It works in a throwaway repository, state directory and tmux server, so lanes can run beside it.
   - Run it from an ordinary terminal. Inside a Claude Code session, remove that session's `CLAUDE*` and `ANTHROPIC*`
     variables first (`env -u NAME ...`), or the rounds inherit them.
   - After a failure, run only the parts that failed: `bash tests/real-claude.sh review plan`. The work directory it
     names holds what each round said.
   - It does not cover what needs a person's screen: Claude Code's exit dialogs, `Notification` (a lane waiting for an
     answer) and Remote Control.
3. **Make the tag and the release** on that commit.
4. **Then point the installer at it**: `bash tests/pin-installer.sh X.Y.Z`, merged after the tag exists, since
   `install.sh` is served from `main`.

Run step 2 as well after a Claude Code update that changes permissions, hooks or headless mode.
