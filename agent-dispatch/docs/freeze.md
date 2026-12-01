# Freeze (lifted)

agent-dispatch was frozen from release 1.9.5 on 2026-11-01 so its behaviour
could be captured as executable checks (conformance goldens, recordings, and
smoke checks) ahead of a possible rewrite.

The freeze was lifted on 2026-12-01. There is no port: the shell implementation
stays. The allowed-change restrictions and hotfix rules no longer apply and
have been removed.

The conformance goldens, originally recorded from the release named in
`test/conformance/BASELINE`, stay as the regression net.

One standing rule remains: a change that alters captured behaviour must
deliberately re-record the affected goldens and say so in the PR.
