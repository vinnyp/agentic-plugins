# Changelog

## [3.0.0](https://github.com/vinnyp/agentic-plugins/compare/agent-dispatch-v2.0.0...agent-dispatch-v3.0.0) (2026-12-26)


### ⚠ BREAKING CHANGES

* **agent-dispatch:** codex review runs no longer load the user's codex config (MCP servers, plugins, hooks, profiles), and are refused when the platform does not enforce the permission profile.
* **agent-dispatch:** codex backup is on by default for `review-gate cross-model`; `REVIEW_GATE_CODEX_BACKUP` must be `enabled` or `disabled` (empty or other values exit 1); the smoke-probe bound defaults to 35 s; codex launches are refused when the final brief names the live checkout.
* **agent-dispatch:** dispatch-worker --review refuses --timeout 0/none and the unbounded path. 124 no longer means "after one retry". A thin codex review exits 8, not 0. Codex reviews the committed HEAD in a minimal clone and refuses a dirty-path brief. Every review pays a smoke probe. The default bound moves from 14 to 15 minutes. The --review verdict is the last DISPATCH_RESULT line on stderr; stdout never carries one. review-gate cross-model exits 0/16/17 by aggregate outcome instead of the worst worker rc. --runtime reorders rather than pins. Error-class exit 3 is not-run, and 124 without a result line is hung/no-result. Flag and knob value errors exit 1. The 400-byte backstop and stop-on-10 are replaced. review-gate brief writes SHA ranges and treats an empty endpoint as HEAD. docs/commands.md lists every change.
* **agent-dispatch:** a gate or setup command that read a variable from the caller's environment now finds it unset unless its name is passed with --pass-env-gate. CODING_DISPATCH_INHERIT_ENV=1 restores the old behaviour for now and warns when used.

### Features

* **agent-dispatch:** bound, fail-fast different-model review lane ([#119](https://github.com/vinnyp/agentic-plugins/issues/119)) ([d191f0b](https://github.com/vinnyp/agentic-plugins/commit/d191f0bd302e372a401a279baca6bb5ab1a71750))
* **agent-dispatch:** confirm codex limits and show the worker's last message ([#113](https://github.com/vinnyp/agentic-plugins/issues/113)) ([8b9d121](https://github.com/vinnyp/agentic-plugins/commit/8b9d12196a8874df0d45386030ce237c118dc0b0))
* **agent-dispatch:** deny codex review reads at the OS level ([#124](https://github.com/vinnyp/agentic-plugins/issues/124)) ([1013600](https://github.com/vinnyp/agentic-plugins/commit/101360012375fbeb45e0196278ba0efae970ab33))
* **agent-dispatch:** limit gates and reject changed shared git settings ([#115](https://github.com/vinnyp/agentic-plugins/issues/115)) ([c53fc33](https://github.com/vinnyp/agentic-plugins/commit/c53fc33298ceb1946bdc9eec5037e284c333191c))
* **agent-dispatch:** measured review-lane defaults and codex brief guards ([#121](https://github.com/vinnyp/agentic-plugins/issues/121)) ([1ef30cc](https://github.com/vinnyp/agentic-plugins/commit/1ef30cce3a5633397ef3d68bece36e17a51aa5f8))
* **agent-dispatch:** retry a phase task once after a silent stop ([#116](https://github.com/vinnyp/agentic-plugins/issues/116)) ([924208e](https://github.com/vinnyp/agentic-plugins/commit/924208e6d725db3cfbda1a1b53bb234b7c8352ed))
* **agent-dispatch:** run workers in an allowlisted environment ([#117](https://github.com/vinnyp/agentic-plugins/issues/117)) ([f6408ea](https://github.com/vinnyp/agentic-plugins/commit/f6408eab8186cabdaf1de2fc1f1dbc6bc8275c45))


### Bug Fixes

* **agent-dispatch:** clear the exact persona body; fail closed on setpgid ([#123](https://github.com/vinnyp/agentic-plugins/issues/123)) ([5cab975](https://github.com/vinnyp/agentic-plugins/commit/5cab9754cb9f9dc10378ebded4a1467fb8851238))
* **agent-dispatch:** close brief identity-check gaps and bound its cost ([#131](https://github.com/vinnyp/agentic-plugins/issues/131)) ([0d1d1f4](https://github.com/vinnyp/agentic-plugins/commit/0d1d1f4756761270afb3f009e61c2deb13a12fff))
* **agent-dispatch:** close codex review read-deny gaps ([#129](https://github.com/vinnyp/agentic-plugins/issues/129)) ([915a809](https://github.com/vinnyp/agentic-plugins/commit/915a809ad6d016958b581ae3f9641dc6adbff0ef))
* **agent-dispatch:** close remaining brief identity-check residuals ([#132](https://github.com/vinnyp/agentic-plugins/issues/132)) ([598918a](https://github.com/vinnyp/agentic-plugins/commit/598918a3e862b675e063bceb39b3384962161379))
* **agent-dispatch:** fail closed on review-brief text-check gaps ([#128](https://github.com/vinnyp/agentic-plugins/issues/128)) ([e2c1f04](https://github.com/vinnyp/agentic-plugins/commit/e2c1f048dd9f6f5a486c75195d7cb47af47e26d6))
* **agent-dispatch:** reap the codex probe on a signal before its pid is set ([#120](https://github.com/vinnyp/agentic-plugins/issues/120)) ([f8c6fc1](https://github.com/vinnyp/agentic-plugins/commit/f8c6fc1fb073505ad6cbd239a8797eb4d14a7eeb))
* **agent-dispatch:** remove the review supervisor setpgid race ([#135](https://github.com/vinnyp/agentic-plugins/issues/135)) ([032068e](https://github.com/vinnyp/agentic-plugins/commit/032068e4c692d31b2601ec07d750fc451f07e35f))
* **agent-dispatch:** report runner retry skips and denied temp roots ([#134](https://github.com/vinnyp/agentic-plugins/issues/134)) ([b3c2a17](https://github.com/vinnyp/agentic-plugins/commit/b3c2a1788a824d5c76de7efc7c41b39fcfe4a3a5))
* **agent-dispatch:** retry timing-only test failures once; per-suite timeout ([#126](https://github.com/vinnyp/agentic-plugins/issues/126)) ([da0a277](https://github.com/vinnyp/agentic-plugins/commit/da0a2770e3a314f24eda4599495cec4d7a2cb905))
* **agent-dispatch:** scan text after the closing template; refuse partial globs ([#125](https://github.com/vinnyp/agentic-plugins/issues/125)) ([e9bbaf9](https://github.com/vinnyp/agentic-plugins/commit/e9bbaf91d3f2ba5a1f6e49ebabf8bf802e355cd3))
* **agent-dispatch:** signal only running probe jobs on early cancel ([#122](https://github.com/vinnyp/agentic-plugins/issues/122)) ([569830f](https://github.com/vinnyp/agentic-plugins/commit/569830f692c241c6cb291d82fc4d432b757bcd2d))
* **agent-dispatch:** stop treating sockets as critical repo-state drift ([#118](https://github.com/vinnyp/agentic-plugins/issues/118)) ([3bd7a97](https://github.com/vinnyp/agentic-plugins/commit/3bd7a97c5acbfcea33b42c2e16bb1253639f2192))

## [2.0.0](https://github.com/vinnyp/agentic-plugins/compare/agent-dispatch-v1.9.7...agent-dispatch-v2.0.0) (2026-12-16)


### ⚠ BREAKING CHANGES

* **agent-dispatch:** ok is reported only when earned; stdout ends with `DISPATCH_RESULT kind= reason=` and exit codes are new (0 1 2 6 9 10 11 12 13 143). Dispatch defaults to an isolated worktree and leaves the work uncommitted there; --in-place works in the caller checkout, where the worker commits its own work. Unknown, extra or conflicting options fail with usage exit 2; --keep-on-fail and --commit-subject require --in-place. Full contract: [docs/commands.md](https://github.com/vinnyp/agentic-plugins/blob/main/agent-dispatch/docs/commands.md).

### Features

* **agent-dispatch:** report ok only when earned, with typed results ([dfe9003](https://github.com/vinnyp/agentic-plugins/commit/dfe9003b79e027d64d2cac8daa0e834fc464096f))


### Bug Fixes

* **agent-dispatch:** pre-release fixes for 2.0 (signals, stderr copy, shared libs) ([f707576](https://github.com/vinnyp/agentic-plugins/commit/f7075769490b667676117e643d3b785f5187e57d))
* **agent-dispatch:** reject Refs and malformed Completes trailers in CI ([#107](https://github.com/vinnyp/agentic-plugins/issues/107)) ([c33cb85](https://github.com/vinnyp/agentic-plugins/commit/c33cb85fbca7c7ecb63f2b65ab7b67909254b6e8))

## [1.9.7](https://github.com/vinnyp/agentic-plugins/compare/agent-dispatch-v1.9.6...agent-dispatch-v1.9.7) (2026-12-06)


### Bug Fixes

* **agent-dispatch:** require review-briefs cleanup on every gate exit ([#105](https://github.com/vinnyp/agentic-plugins/issues/105)) ([d07ac83](https://github.com/vinnyp/agentic-plugins/commit/d07ac83938ca0261bb3449c5921a8445b621181e))

## [1.9.6](https://github.com/vinnyp/agentic-plugins/compare/agent-dispatch-v1.9.5...agent-dispatch-v1.9.6) (2026-12-02)


### Bug Fixes

* **agent-dispatch:** default agy models to gemini-4-neon ([#98](https://github.com/vinnyp/agentic-plugins/issues/98)) ([889e31a](https://github.com/vinnyp/agentic-plugins/commit/889e31ae6badfd53689d1efc0d1a8e46f8b7fb20))
* **agent-dispatch:** keep review briefs in a per-run directory ([#99](https://github.com/vinnyp/agentic-plugins/issues/99)) ([e273189](https://github.com/vinnyp/agentic-plugins/commit/e273189a6bfc0b99dd3ae2986ca86c87c0589572))
* **agent-dispatch:** let preflight own the codex probe so a PID signal stops it ([#103](https://github.com/vinnyp/agentic-plugins/issues/103)) ([6d75750](https://github.com/vinnyp/agentic-plugins/commit/6d75750324dcb6699cf85a453e201a46b1228fd1))
* **agent-dispatch:** name the cause when repo-state-check gets a relative path ([#100](https://github.com/vinnyp/agentic-plugins/issues/100)) ([de1da19](https://github.com/vinnyp/agentic-plugins/commit/de1da1940a854ae454893aed9d1ec7b6d7e0c7aa))

## [1.9.5](https://github.com/vinnyp/agentic-plugins/compare/agent-dispatch-v1.9.4...agent-dispatch-v1.9.5) (2026-11-01)


### Bug Fixes

* **agent-dispatch:** stop false success on no-op dispatches ([#88](https://github.com/vinnyp/agentic-plugins/issues/88)) ([f43a0c5](https://github.com/vinnyp/agentic-plugins/commit/f43a0c5705583be048c8a247282f9cb30bf711b8))

## [1.9.4](https://github.com/vinnyp/agentic-plugins/compare/agent-dispatch-v1.9.3...agent-dispatch-v1.9.4) (2026-11-01)


### Bug Fixes

* **agent-dispatch:** refuse to ship a reviewer brief with no preamble ([0d87580](https://github.com/vinnyp/agentic-plugins/commit/0d87580ffb6a4e2388f33b01f5e2e2b264e8670e))

## [1.9.3](https://github.com/vinnyp/agentic-plugins/compare/agent-dispatch-v1.9.2...agent-dispatch-v1.9.3) (2026-10-31)


### Bug Fixes

* **agent-dispatch:** bound agent runs and tests on stock macOS ([#81](https://github.com/vinnyp/agentic-plugins/issues/81)) ([c7c9ada](https://github.com/vinnyp/agentic-plugins/commit/c7c9ada98cedb86d9dc549a098f0973b39200897))
* **agent-dispatch:** state exceptions, not scopes, in preamble clauses ([2617ce3](https://github.com/vinnyp/agentic-plugins/commit/2617ce388d08acb34756a3d45fe96a797ed44eb8))
* **agent-dispatch:** stop build-phase task blocks at level-2 headings ([18bc5bb](https://github.com/vinnyp/agentic-plugins/commit/18bc5bb8c6de253a1760c2b77c6b3f0afc6d2493))

## [1.9.2](https://github.com/vinnyp/agentic-plugins/compare/agent-dispatch-v1.9.1...agent-dispatch-v1.9.2) (2026-10-30)


### Bug Fixes

* **agent-dispatch:** bound review launch-time git and keep repo-state verdicts in memory ([#79](https://github.com/vinnyp/agentic-plugins/issues/79)) ([2503510](https://github.com/vinnyp/agentic-plugins/commit/2503510ab0df65cd3fab3ee984ccaf5f1b519f92))
* **agent-dispatch:** keep inherited tmux history limits; reap leaked test groups ([#77](https://github.com/vinnyp/agentic-plugins/issues/77)) ([0445541](https://github.com/vinnyp/agentic-plugins/commit/0445541bedc642e7984429ddb170e26dd282910b))

## [1.9.1](https://github.com/vinnyp/agentic-plugins/compare/agent-dispatch-v1.9.0...agent-dispatch-v1.9.1) (2026-10-29)


### Bug Fixes

* **agent-dispatch:** bound the standalone repo-state-check ([#75](https://github.com/vinnyp/agentic-plugins/issues/75)) ([8b61feb](https://github.com/vinnyp/agentic-plugins/commit/8b61feb2d50b031ae93fc033e2c895b5882e7749))

## [1.9.0](https://github.com/vinnyp/agentic-plugins/compare/agent-dispatch-v1.8.5...agent-dispatch-v1.9.0) (2026-10-27)


### Features

* **agent-dispatch:** attribute mutation catches with expected text and a knock-out ([#68](https://github.com/vinnyp/agentic-plugins/issues/68)) ([c854fc2](https://github.com/vinnyp/agentic-plugins/commit/c854fc2149b2d116bbe410ed33d317e1d2390753))
* **agent-dispatch:** parallel mutation sweeps and a measurement design round ([#73](https://github.com/vinnyp/agentic-plugins/issues/73)) ([0b68fdb](https://github.com/vinnyp/agentic-plugins/commit/0b68fdbf053b0a97f8a30bf89fd50336932320c3))
* **agent-dispatch:** run test suites in parallel with fail-closed accounting ([d82f103](https://github.com/vinnyp/agentic-plugins/commit/d82f103ef20f6fbd3c6c07ded2a9d95bd1bfae44))


### Bug Fixes

* **agent-dispatch:** repo-state test flake, credential redaction and drift-gate hardening ([#71](https://github.com/vinnyp/agentic-plugins/issues/71)) ([9f6cf0e](https://github.com/vinnyp/agentic-plugins/commit/9f6cf0e586cafbd5690ec7054c32a4b03a9f000c))
* **agent-dispatch:** stop capture readers leaking when no writer arrives ([#72](https://github.com/vinnyp/agentic-plugins/issues/72)) ([f3cb715](https://github.com/vinnyp/agentic-plugins/commit/f3cb71570a5c21f978dd4a68713c9c5e9fbcda6f))


### Performance Improvements

* **agent-dispatch:** split the dispatch-worker suite and raise the default job cap ([#74](https://github.com/vinnyp/agentic-plugins/issues/74)) ([6240fa0](https://github.com/vinnyp/agentic-plugins/commit/6240fa025b30462925d6c7f75fab77df202ae546))

## [1.8.5](https://github.com/vinnyp/agentic-plugins/compare/agent-dispatch-v1.8.4...agent-dispatch-v1.8.5) (2026-10-26)


### Bug Fixes

* **agent-dispatch:** explain a SIGPIPE baseline; bound load generators ([#66](https://github.com/vinnyp/agentic-plugins/issues/66)) ([142b07c](https://github.com/vinnyp/agentic-plugins/commit/142b07c45fc2f579d7ca0c8ddf727d5c4fa15419))

## [1.8.4](https://github.com/vinnyp/agentic-plugins/compare/agent-dispatch-v1.8.3...agent-dispatch-v1.8.4) (2026-10-24)


### Bug Fixes

* **agent-dispatch:** exempt mutation suites from the marker guard, visibly ([#62](https://github.com/vinnyp/agentic-plugins/issues/62)) ([462fb02](https://github.com/vinnyp/agentic-plugins/commit/462fb026a05061f2a83d36605d6f8e5713856262))
* **agent-dispatch:** keep agy review timeouts cross-model via a codex re-run ([#64](https://github.com/vinnyp/agentic-plugins/issues/64)) ([12d4392](https://github.com/vinnyp/agentic-plugins/commit/12d4392dd186cec9b9a1897587d2bf7e99345f5f))
* **agent-dispatch:** refresh a restored file's mtime past the mutant's second ([#61](https://github.com/vinnyp/agentic-plugins/issues/61)) ([cbd069d](https://github.com/vinnyp/agentic-plugins/commit/cbd069d4da5c4183e01cc9c8cff8996333fe684f))
* **agent-dispatch:** send the plan preamble with every build-phase task ([#63](https://github.com/vinnyp/agentic-plugins/issues/63)) ([4e18baf](https://github.com/vinnyp/agentic-plugins/commit/4e18baf908169aed64e7c9e77fae76be4ed31da0))

## [1.8.3](https://github.com/vinnyp/agentic-plugins/compare/agent-dispatch-v1.8.2...agent-dispatch-v1.8.3) (2026-10-21)


### Bug Fixes

* **agent-dispatch:** lower-case the build-phase task commit subject ([#59](https://github.com/vinnyp/agentic-plugins/issues/59)) ([cbd247f](https://github.com/vinnyp/agentic-plugins/commit/cbd247fb1c49c72de20a5f1870d3cce17790655c))

## [1.8.2](https://github.com/vinnyp/agentic-plugins/compare/agent-dispatch-v1.8.1...agent-dispatch-v1.8.2) (2026-10-20)


### Bug Fixes

* **agent-dispatch:** isolate review workspaces in a private clone and fail on source-repo drift ([#57](https://github.com/vinnyp/agentic-plugins/issues/57)) ([cd59347](https://github.com/vinnyp/agentic-plugins/commit/cd59347b11257fb1c54ebfac0feaef4b9385fb03))

## [1.8.1](https://github.com/vinnyp/agentic-plugins/compare/agent-dispatch-v1.8.0...agent-dispatch-v1.8.1) (2026-10-19)


### Bug Fixes

* **agent-dispatch:** distinct verdict when the agent is at capacity ([#53](https://github.com/vinnyp/agentic-plugins/issues/53)) ([c8bf416](https://github.com/vinnyp/agentic-plugins/commit/c8bf416c4d5db84e8e91cb3f075da275b6036056))

## [1.8.0](https://github.com/vinnyp/agentic-plugins/compare/agent-dispatch-v1.7.3...agent-dispatch-v1.8.0) (2026-10-19)


### Features

* **agent-dispatch:** role-based agy model defaults + codex exec probe in preflight ([#50](https://github.com/vinnyp/agentic-plugins/issues/50)) ([1bb04a5](https://github.com/vinnyp/agentic-plugins/commit/1bb04a5ab9b944ea9edf6d062a17b7a562292af2))

## [1.7.3](https://github.com/vinnyp/agentic-plugins/compare/agent-dispatch-v1.7.2...agent-dispatch-v1.7.3) (2026-10-10)


### Bug Fixes

* **agent-dispatch:** verify where the peer-review log landed, never assume it ([#46](https://github.com/vinnyp/agentic-plugins/issues/46)) ([d5102ae](https://github.com/vinnyp/agentic-plugins/commit/d5102ae229edf6e49c1175d7c6a1633ce035898d))

## [1.7.2](https://github.com/vinnyp/agentic-plugins/compare/agent-dispatch-v1.7.1...agent-dispatch-v1.7.2) (2026-10-10)


### Bug Fixes

* **agent-dispatch:** make drive-cold-session fail loudly instead of returning a cut transcript ([#43](https://github.com/vinnyp/agentic-plugins/issues/43)) ([45988ca](https://github.com/vinnyp/agentic-plugins/commit/45988ca280d500e47e9d0eba338f71eadd87ca31))
* **agent-dispatch:** wait for codex stderr capture before limit/auth detection ([#45](https://github.com/vinnyp/agentic-plugins/issues/45)) ([71c5711](https://github.com/vinnyp/agentic-plugins/commit/71c571167cf7e30a7ef0d045f201a19452a4b69e))

## [1.7.1](https://github.com/vinnyp/agentic-plugins/compare/agent-dispatch-v1.7.0...agent-dispatch-v1.7.1) (2026-09-26)


### Bug Fixes

* **agent-dispatch:** default agy model to Gemini 3.8 Flash (Medium) ([#41](https://github.com/vinnyp/agentic-plugins/issues/41)) ([dd73c9a](https://github.com/vinnyp/agentic-plugins/commit/dd73c9a8f9516894d9aebb34cd45634d023e973a))

## [1.7.0](https://github.com/vinnyp/agentic-plugins/compare/agent-dispatch-v1.6.1...agent-dispatch-v1.7.0) (2026-09-21)


### Features

* **running-the-peer-review-gate:** name both requirements-mode callers ([#36](https://github.com/vinnyp/agentic-plugins/issues/36)) ([8905b74](https://github.com/vinnyp/agentic-plugins/commit/8905b7494ccc1bec5112a2656709f85ad7980c08))
* **peer-review-tiers:** the PRD tier's test-lens carve-out names both PRD skills instead of dropping the lens for a document not authored with `writing-prds`, and `peer-interface-reviewer` joins the tier for an agent-format PRD ([#36](https://github.com/vinnyp/agentic-plugins/issues/36)) ([8905b74](https://github.com/vinnyp/agentic-plugins/commit/8905b7494ccc1bec5112a2656709f85ad7980c08))

## [1.6.1](https://github.com/vinnyp/agentic-plugins/compare/agent-dispatch-v1.6.0...agent-dispatch-v1.6.1) (2026-09-09)


### Bug Fixes

* **agent-dispatch:** accept per-row verdicts as review evidence ([f39604a](https://github.com/vinnyp/agentic-plugins/commit/f39604a7c6fa056596e5f8f1e8644357fa8d240b))

## [1.6.0](https://github.com/vinnyp/agentic-plugins/compare/agent-dispatch-v1.5.0...agent-dispatch-v1.6.0) (2026-09-06)


### Features

* add the writing-prds skill and the review-gate requirements mode ([7f19808](https://github.com/vinnyp/agentic-plugins/commit/7f19808d4e82b00d6ed28a810ed2b27cb3b53003))

## [1.5.0](https://github.com/vinnyp/agentic-plugins/compare/agent-dispatch-v1.4.0...agent-dispatch-v1.5.0) (2026-09-05)


### Features

* add the staff-software-engineer / peer-staff-software-engineer-reviewer operator+reviewer pair ([#21](https://github.com/vinnyp/agentic-plugins/issues/21)) ([54f3d83](https://github.com/vinnyp/agentic-plugins/commit/54f3d83c210346f4878921feebe598acc6cf5683))


### Bug Fixes

* **agent-dispatch:** reach installed agy personas safely; actually run the test suite ([#20](https://github.com/vinnyp/agentic-plugins/issues/20)) ([243c3ed](https://github.com/vinnyp/agentic-plugins/commit/243c3edb9506154b1b7d381ba27934e4e87ea97a))

## [1.4.0](https://github.com/vinnyp/agentic-plugins/compare/agent-dispatch-v1.3.0...agent-dispatch-v1.4.0) (2026-08-31)


### Features

* **peer-reviewer-agents:** add the peer-apps-script-reviewer lens ([#14](https://github.com/vinnyp/agentic-plugins/issues/14)) ([af05cfc](https://github.com/vinnyp/agentic-plugins/commit/af05cfcc64b58fea703f6bc8c510387a083d9217))

## [1.3.0](https://github.com/vinnyp/agentic-plugins/compare/agent-dispatch-v1.2.0...agent-dispatch-v1.3.0) (2026-08-31)


### Features

* dual-runtime agent frontmatter for Antigravity (agy) support ([#10](https://github.com/vinnyp/agentic-plugins/issues/10)) ([8226cd3](https://github.com/vinnyp/agentic-plugins/commit/8226cd36f8e9231751c19c2421527ee5c5c0b961))

## [1.2.0](https://github.com/vinnyp/agentic-plugins/compare/agent-dispatch-v1.1.0...agent-dispatch-v1.2.0) (2026-08-31)


### Features

* **agent-dispatch:** add three agent-dev-workflow skills ([#8](https://github.com/vinnyp/agentic-plugins/issues/8)) ([3c52790](https://github.com/vinnyp/agentic-plugins/commit/3c52790c56a02d7868ecdab9ebc5c506c997c13f))

## [1.1.0](https://github.com/vinnyp/agentic-plugins/compare/agent-dispatch-v1.0.0...agent-dispatch-v1.1.0) (2026-08-31)


### Features

* **agent-dispatch:** add the peer-review gate (skill + review-gate CLI) ([#6](https://github.com/vinnyp/agentic-plugins/issues/6)) ([d21408d](https://github.com/vinnyp/agentic-plugins/commit/d21408dff600243693ae211d546c08d4cd7da57c))

## 1.0.0

- Initial public release of `agent-dispatch`.
- Published the bare-PATH dispatch CLIs (`coding-preflight.sh`, `coding-dispatch.sh`,
  `coding-build-phase.sh`, `dispatch-worker`, `agent-dispatch-doctor`, and the
  `drive-*-session.sh` scripts) plus the `driving-agent-sessions` skill.
