## Writing Brix

`docs/index.md` lists the guides for writing Brix, which releases also ship to agents outside this
repo. Read each guide below before the work it covers:

| Before | Read |
| --- | --- |
| Writing code in the Brix language | `docs/style/agent-brix-correctness.md` |
| Writing or editing a `.bx` file | The required sections of `docs/style/agent-brix.md`; look up an unfamiliar form or uncertain syntax there as needed |
| Writing GUI markup | `docs/style/agent-brix-gui-checklist.md` |
| Writing a GUI that a surface host embeds, with `PanelWindow` | `docs/agent/gui-panel-hosting.md` |
| Adding or changing a Brix diagnostic or rule | `docs/style/agent-brix-enforcement.md` |
| Reviewing Brix style, only when explicitly asked | `docs/style/agent-brix-review.md` |

Brix is not production yet; treat all authoring as compiler/language work. Expect rough edges; fix
compiler/language bugs instead of employing workarounds.

Preserve architecture boundaries: generic compiler code must not hardcode stdlib classes outside of
core unless explicitly told to.

## Tests

Do not add permanent tests outside `stdlib/core/tests`, `stdlib/lang/tests/parse`, or
`stdlib/lang/tests/diagnostics` unless the user explicitly asks for them. Check library and app
changes by compiling and with scratch cases instead.

Tests here are a spec, not a safety net. Source code is the record of how libraries and apps behave.
`stdlib/core/tests` and `stdlib/lang/tests/parse` are the record of how the language behaves.

Before creating, editing, or running tests, read `docs/style/agent-brix-tests.md`. It decides where
a permanent test may go, how to check a change with a scratch case in `.tmp/scratch`, which
selectors to run, and what to report.

## Verification

Read the guide for what you are about to do:

| To | Read |
| --- | --- |
| See what a program does, or why a case fails | `docs/style/agent-brix-probes.md` |
| Find where the compiler goes wrong | "Inside The Compiler" in `docs/style/agent-brix-verification.md` |
| Measure or compare performance | `docs/style/agent-brix-benchmarks.md` |
| See or change how a GUI looks | "GUI Previews" in `docs/style/agent-brix-verification.md` |
| Check a TUI change | `docs/style/agent-brix-style-tui.md` |
| Run lint, or control the user's computer | `docs/style/agent-brix-verification.md` |

To see what a program does, write a probe such as `(probe-log _ (text: "state " state))` instead of
a print, and run it with `--probes`. Before handoff, remove the probes you added only to look.

For performance work, save a baseline before editing with
`bin/brix bench run <selectors> --profile <profile> --save <name>`, then rerun the same selectors
and profile with `--compare <name>` after editing.

To see or check how a GUI looks, render it headlessly with `/gui/preview` ("GUI Previews"). Do not
open or launch the app to look.

Do not lint Brix files as part of verification. Run the linter only when explicitly asked.
