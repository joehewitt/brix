# Brix Verification For Agents

Read this before running lint, benchmarks, probes, or interactive checks in this repo. For tests,
read `docs/style/agent-brix-tests.md` instead; it decides what to write and what to run.

## Commands

- Type checks: `bin/brix <file>`.
- Builds: `bin/brix <file> --compile -o <path>` builds a source into an executable without running
  it. `--target` and `--probes` pick the platform and the probes compiled in.
- Tests: `bin/brix test run <selectors>`. Which selectors to run is decided by
  `docs/style/agent-brix-tests.md`.
- Lint: `bin/brix lint <files>`, with the config in `.brix/lint.json`. `--list-rules` lists the
  rules, `--rule <id>` runs only the rules named, and `--semantic-rules` adds the rules that type the
  program; add those only when requested or necessary.
- Benchmarks: `bin/brix bench list` shows the profiles and suites,
  `bin/brix bench run <selectors> --profile <profile>` runs them, and `bin/brix bench runs` lists
  the saved runs that `--compare` accepts.

## Scope And Method

Report exact selectors, targets, rules, and profiles, and say what you did not check.

Lint Brix only when the user asks. Follow `docs/style/agent-brix-lint.md`, or
`docs/style/agent-brix-review.md` for a full style review.

For performance work, compare the same profile and selectors against a saved pre-change baseline.
Reject gains that change correctness, visual semantics, lifecycle behavior, or the acceptance
target, or add complexity disproportionate to the measured win. Use probes when totals are
insufficient.

The user checks app behavior in the app and reports what is wrong.

## Probes

`docs/style/agent-brix-probes.md` says how to write probes, run programs with them, and query and
compare traces. In this repo:

- Build a probed app for the user into a folder of its own, so a rebuild cannot replace it, and
  check that it has probes before asking them to run it:

  ```text
  bin/brix examples/games/resonance/resonance-app.bx -o .tmp/build/resonance-probes/resonance-app --compile --probes 'key.one key.two'
  bin/brix probes run --quiet --trace .tmp/build/resonance-probes/resonance-app.trace -- .tmp/build/resonance-probes/Resonance.app/Contents/MacOS/Resonance
  ```

- Tests stay the spec: a trace explains one run.

### Inside The Compiler

Write probes in `stdlib/lang` as in any program, keyed under the part of the compiler they explain,
such as `(probe-log dispatch.rank (text: "candidate " decl " ranks " rank))`. Then run
`bin/brix --compiler-probes dispatch x.bx`. It builds a copy of the compiler with those probes at
`.tmp/build/tools/brix-probed`, which is reused until the compiler's sources or the selectors
change. It then runs that compiler on the rest of the command line, as `brix probes run` would, and
records its trace as `last`. Add `-o` to build and run `x` too. The selectors work as they do for
`--probes`. Without selectors, every probe in `apps/compiler/brix-cli.bx` and every probe with no
key compiles in. Keyed probes in the compiler compile out of `bin/brix` itself, so leaving them in
costs nothing.

## GUI Previews

To see or check how a GUI looks, render it headlessly in the states that matter with `/gui/preview`.
Do not open or launch the app to look. Before changing spacing, alignment or layout, preview the
component as it is, then preview each option. Write the preview in `.tmp/scratch` with mock data,
and run it with `bin/brix <file> -o <path>`:

```brix
(import /gui)
(import /gui/preview)
(import /os/path)

(main
  (call write-previews (call Path ".tmp/scratch/previews" 0)
    (block
      (arg
        (list
          (call Preview "short" (=> () (call account-row "Ada")))
          (call Preview "narrow" (=> () (call account-row "A name too long for a narrow row")) (:width 240))
          (call Preview "hover" (=> () (call account-row "Ada")) (:hover "Remove"))
          (call Preview "light" (=> () (call account-row "Ada")) (:appearance (. WindowAppearance light)))
        )
      )
    )
  )
)

(fn-do _ account-row Box
  (param name String)
  (let row
    (<> Box (• flex-row) (• items-center) (• p 8)
      (<> Label (• flex 1)
        (= text name)
      )
      (<> Button
        (= title "Remove")
      )
    )
  )
  (return row)
)
```

- Each `Preview` has a name, a function that makes the component, and a `width`. Names in `clicks`
  are clicked in order, the keys in `keys` are then pressed, the one in `hover` is then hovered,
  and the one in `press` is then pressed and held. `(:keys (list (. Key tab)))` gives the first
  control keyboard focus, so it shows its focus ring. `appearance` is dark unless set.
- For each preview, `write-previews` saves a PNG at 2x and a JSON file that lists its elements in
  points, and prints their names. Text is named by its words, an icon or a painted box by the text
  nearest it, as in `Remove › icon 1` and `Remove › surface 1`. Repeated text is numbered, as in
  `Remove (2)`. Names stay the same across versions while the mock data does, except that painting
  another box, such as a hover highlight, can renumber the surfaces.
- A text's `visible` rectangle runs from its cap height to its baseline, so descenders don't count.
- Cover the hard cases: text long enough to wrap under or run into every control, narrow and wide
  widths, hover on the first and last rows, and collapsed, empty, nested and finished states.
- To compare versions, copy the component's file into `.tmp/scratch`, turn its relative imports
  into absolute ones, edit the copy, and import it in place of the original. A style sheet can't
  declare a rule again, so a preview can't override one.
- Show the user the images, and the gaps that matter, with the `show_preview` tool when you have
  it. Images appear under the tool call, so don't describe what the user can already see; label real
  renders A, B, and so on. With `gaps` (up to 12), each image is followed by a marked-up copy with
  numbered measurements in points; keep the same gap list and order across versions so numbers stay
  consistent (`nearly_equal` reports pairs differing by > 0.5 and <= 2 pt). `measure` takes `gap`
  (space between non-overlapping elements), `top`/`bottom`/`left`/`right` (edge distance, or padding
  when nested), or `center-x`/`center-y` (visual centers). Measuring reads the adjacent `.json`
  layout file (`{"scale": px/pt, "elements": [{"name", "kind": "text"|"icon"|"surface", "box":
  [x, y, w, h], "visible"?, "inner"?}]}`).
- For multiple screens or states, or a proposal with options and controls the user can try,
  use `canvas_card` instead to create or update a board of up to 24 frames. Each frame tracks its
  own revisions, and updating a board records a change only for the frames whose rendered PNG bytes
  changed; group related states (such as `"Inbox"` and `"Inbox · Empty"`) into frames sharing a
  group. Keep each board's preview program in `.tmp/previews/<board-slug>/` and never delete it,
  so the user can refresh the board directly from current code, and keep mock data fixed with no
  clocks, randomness, or mid-flight animations.
- On `canvas_card` updates, pass the `board` ID (empty string for a new board), list only added,
  renamed, or regrouped frames in `frames` (each `{preview, name, group, previews, program}`, where
  empty `group`/`previews`/`program` inherit the board's defaults), and drop frames via `remove` (a
  call with no pixel changes, frame-list edits, or proposal fails). Put the returned
  `place_in_reply` block on lines of its own in your final reply. Use `scope` to name the frames a
  change targets (`changed_outside_scope` and `unchanged_in_scope` report mismatches). When the
  user presses Use This, update the code, re-render, and call `canvas_card` with `check_pick: true`
  (`compared_with_pick` checks the match).
- A proposal attaches up to 8 `options` (each `{name, previews, values: [{control, value}]}` with
  values as text such as `12`, `#1a2b3c`, or `true`) and 8 `controls` to a single change, scoped to
  the frames in `scope` (or every frame when omitted). Keep the first option as the code is now,
  with no values; other options give control `values` or point to their own `previews` folder with
  the same preview names. Agree on a version before changing the component, then re-render and
  update the board to confirm the change.
- Use `canvas_look` to inspect a board, change, frame, or note as the user sees it (and get a report
  of boards, revisions, notes, and box-enclosed elements/gaps); look before acting on user marks and
  after updating a board. Use `canvas_annotate` to add, edit, or remove your own notes (`text`
  beside `from`, `box` around `from` or `from`..`to`, `arrow` from `from` to `to`, `gap` measuring
  `from`..`to` with `measure`; empty `from` targets the whole frame, and `option` targets a proposal
  option). Unsent notes follow their elements across revisions while sent notes stay pinned. You
  cannot edit or remove the user's notes; answer one by passing its ID in `about`.
- Give mock data only states the app can reach. When the app works out what a component shows, run
  the app's own code on mock records rather than writing the result by hand.
- A preview has no window around it, so it can miss what the app's layout does to the component.

### Live previews

When the user wants to try values themselves, give the preview controls, as in
`(call Preview "short" (=> () (call account-row "Ada")) (:controls row-controls))`:

```brix
(prop _ row-controls (list PreviewControl)
  (=
    (list
      (call number-control "Name size" "account-row.bx: account-name-size" 10 24
        (block
          (arg (=> (root) (as (. (call (of preview-first Label) root) $font-size) F64)))
          (arg (=> (root value) :do (= (. (call (of preview-first Label) root) font-size) value)))
        )
      )
    )
  )
)
```

The same program then runs in two ways. Run by itself, it writes images as before. Started by a
`PreviewView` from `/gui/preview-view`, it draws one preview live inside another app, and sends its
size and elements each time they change. The view is for looking at, so clicks don't reach it.

- A control has a name, where its value is set in the code, a function that reads the value, and one
  that sets it. A `number-control` also has limits and a step. A `color-control` works on an `RGBA`,
  a `switch-control` on a `Bool`, and a `text-control` on text. A `choice-control` takes the list of
  texts to choose from. Add only the controls the user asked for, with short names.
- The JSON next to each image lists the controls with the values the code gives them, so an app can
  show them before the program runs. A version saved from a live preview keeps those values too.
- Read the starting value from a real element with `$`, so it is the one the code gives it.
- `(of preview-first Kind)` finds the first element of a type, and `(of preview-all Kind)` finds all
  of them. `preview-set-color` sets a theme color everywhere it is used.
- Make a control change everything its value changes in the code. If one constant sets all four
  sides of the padding, a control for it has to set all four. Otherwise the code won't match what
  the user saw.
- A value a control sets wins over every rule and state, so it also hides hover and pressed values.
  Setting a theme color doesn't.
- The JSON next to each image also says which program made it and which build of it. A rebuilt
  program doesn't match older images, so render them again before running them live.

## Batch Diagnostics

Keep diagnostic flags inside the shared batch. Split compilation only for unexpected compiler
failures. Runner coverage must assert batch phases and entry counts, not merely passing results
under an execution mode named `batch`.

## Computer Control

Controlling the user's mouse, keyboard, windows, or applications through Computer Use, shell, or
system APIs requires an explicit request for that exact action in the current turn. Tool or reviewer
approval does not count. This protects the user's live desktop from disruption; it does not apply
to isolated subprocesses such as PTYs. Otherwise ask the user to perform the desktop action.

## TUI Debugging

Check a TUI change as `docs/style/agent-brix-style-tui.md` says, by driving the built executable in
a real PTY.
