# GUI Panel Hosting

A surface host starts a Brix program and shows its GUI inside the host's own window. The program
draws into a `PanelWindow`, from `stdlib/gui/panel-window.bx`. An `App` with a `Window` still opens
a separate OS window when a host starts it, so choose between the two in `main`.

Import `/gui/panel-window`. `/gui` does not re-export it.

## A program that runs both ways

Put the whole interface in one `Box`, and give that box to whichever window fits:

```brix
(import /gui)
(import /gui/panel-window)
(import /os/cli)
(blank)

(main
  (let view (call studio-view-argument))
  (if (call is-surface-hosted)
    (call (. (call StudioPanel view) run))
    (else
      (<> App
        (<> Window (• flex-col)
          (= title "Studio")
          (= size (tuple 960 640))
          (<> Studio (• flex 1)
            (= view view)
          )
        )
      )
    )
  )
)

(type _ Studio (is Box)
  (prop + view _ (= "overview"))
  (content
    (<> This (• flex-col) (• items-center) (• justify-center)
      (<> Label
        (= text (str "Showing " #view))
      )
    )
  )
)

(type _ StudioPanel (is PanelWindow)
  (prop + view String)
  (fn-do + This _
    (param view _)
    (call super "Studio")
    (= views (call studio-views))
    (= switches-views true)
  )
  (content
    (<> This
      (<> Studio (• flex 1)
        (= view #view)
      )
    )
  )
  (fn-do + handle-view _
    (param request PanelViewRequest)
    (= view (. request view))
  )
)

(fn-expr _ studio-views (list PanelView)
  (item (call PanelView "overview" "Overview" (list "--view" "overview")))
  (item (call PanelView "detail" "Detail" (list "--view" "detail")))
)

(fn-do _ studio-view-argument String
  (let arguments (call cmdline-args))
  (let flag (call (. arguments find) "--view"))
  (return-if "overview" (if (or (== flag null) (>= (+ flag 1) (. arguments length)))))
  (return ([] arguments (+ flag 1)))
)
```

- `is-surface-hosted` is true when a host started the program.
- A `PanelWindow` needs no `App`. Its `run` returns when the host disconnects, and throws when no
  host is waiting, so call it only when hosted.
- The host sets the window's `size`. A `PanelWindow` already lays out as `flex-col`, so
  `(• flex 1)` on the content fills it.
- While hosted, prints and errors go to the host's output for the program, not to a terminal.

## Views

Declare the screens a program can show in `views`, rather than having the host run one copy of the
program per screen. A `PanelView` has an `id`, a `title`, the `args` that open the program on that
view, and an optional `icon` glyph, such as `(. (call LucideMap) glyph)`.

- With `switches-views` true, the host asks the running program to change view, so it keeps its
  process and its state. Handle the request in `handle-view`. `PanelViewRequest.view` is the view's
  `id`, and `focus`, when set, names an item to show in it.
- With `switches-views` false, the default, the host starts the program again with the view's
  `args`.
- Read `args` in both cases, since the host also starts or restarts the program with them.

`title`, `views` and `switches-views` are sent once, as `run` begins, so set them in the
constructor. To change the title later, pass `title` to `toolbar`.

## Host integration

All of this is optional. What is set before `run` is sent once the host connects.

| To | Call | Handle |
| --- | --- | --- |
| Put buttons, toggles, segments and labels in the host's toolbar | `toolbar` with `panel-button`, `panel-toggle`, `panel-segments` and `panel-label`, or `set-chrome` | `invoked` |
| Show property controls in the host's sidebar | `set-sidebar` with `PanelSection`s of `panel-slider-control` and the others in `panel-controls.bx` | `handle-edit` |
| Show a shelf of items | `set-assets` | `handle-asset` |
| Ask for docked panes | `set-panes` with `PanelPane`s of kind `sidebar`, `assets` or `surface` | `handle-slot`, for a `surface` pane, with `open-slot-window` |
| Keep state across restarts | `save-state` | `restore-state` |
| Report an error in the host | `set-problem`, then `clear-problem` | |

Each handler is a method to override. Each also has an event for code outside the type:
`action-invoked`, `edit-received`, `asset-received`, `slot-offered`, `state-restored` and
`view-requested`.

- The host shows the values it was last sent. After an edit, change the state and call
  `set-sidebar` again.
- `save-state` takes a string of at most 64 KB and returns false for a longer one. It waits for a
  pause in the changes, so call it on every change. Pass `(:immediate true)` to send it at once.
- `restore-state` runs before the first frame when the host has saved state, and again whenever the
  host restores one. Data may come from an older build, so check it.

These members of a `PanelWindow` with a `radius` property show one slider and save its value:

```text
(fn-do + handle-edit _
  (param edit PanelEdit)
  (let value (call parse-property-number (. edit value)))
  (if (and (== (. edit target) "radius") (!= value null))
    (= radius value)
    (let ignored (call save-state (str value)))
    (call show-controls)
  )
)
(fn-do + restore-state _
  (param data String)
  (let value (call parse-property-number data))
  (if (== value null)
    (call set-problem "The saved radius is not a number.")
    (return)
  )
  (call clear-problem)
  (= radius value)
  (call show-controls)
)
(fn-do _ show-controls _
  (let slider (call panel-slider-control "radius" "Radius" radius (:default 12) (:maximum 64)))
  (call set-sidebar (call PanelSidebar "Inspector" (list (call PanelSection "shape" "Shape" (list slider)))))
)
```

Call `show-controls` in the constructor too, so the slider is there from the start.

## Checking it

Preview the shared `Box` with `/gui/preview`. To run the hosted path without a host application,
show the program in a `ProcessView`, from `stdlib/gui/process-view.bx`. It starts the program at
`path` as a host does, and its `app-message` event carries what the program sends, which
`parse-panel-message` reads. Give the view a size: until it has one, the program draws nothing and
does not send saved state.
