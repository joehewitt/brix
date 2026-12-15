# Drawing Architecture

How `/gui/drawing` works, and how it builds on the graphics, GUI, and command libraries in
`docs/agent`.

## Modules

`/gui/drawing/model` (`stdlib/gui/drawing/model.bx`) exports the headless half: the document,
editor, tools, commands, format, persistence, checkpoints, and images, which import nothing from
`/gui`. `/gui/drawing` (`stdlib/gui/drawing/drawing.bx`) exports `/gui/drawing/model` with the
canvas, layer types, panels, tool palette, key commands, theme, program layers, and clipboard and
drag intake (`stdlib/gui/drawing/image-transfer.bx`, `stdlib/gui/drawing/insert-source.bx`). A
module that does not draw the GUI imports `/gui/drawing/model`.

## Vector networks

The drawing editor owns document snapshots, painting assignments, selections, and gestures. It
renders round strokes directly through Canvas using cached centerline geometry, including branching
networks, in a single native stroke operation. It does not construct Brix stroke outlines for
display. Unpainted shapes defer region discovery until needed for a region query or painting;
existing paints and conflicts retain their correspondence updates. Pen starts a branch from an
existing vertex or splits a stroke before continuing. While drawing, clicking another vertex in the
selected shape connects to it and finishes the sequence. Point mode drags vertices, incident
handles, or the curve itself. Paint mode (`B`) toggles the current fill in a bounded region. A
conflicting merged fill is cleared and marked as a conflict until repainted. Document snapshots
preserve both topology and fill history.

## Edit transactions

`DrawingEditTransaction` (`stdlib/gui/drawing/edit-transaction.bx`) is an
`EditTransaction'Invocation'VectorDocumentSnapshot` that wraps a command and its record in a
`StoredInvocation` and tracks which parameter a drag updates live.

## Checkpoints

`CheckpointCache'State` (`stdlib/graphics/checkpoints.bx`, re-exported from `/gui/drawing/model`)
keeps document snapshots by step position for a `Snapshottable'State` document
(`stdlib/graphics/snapshottable.bx`: `snapshot`, `snapshot-into`, `restore`), capturing when the
execution cost since the last capture reaches the larger of `interval` (4 ms) and `cost-factor`
times that capture's cost, and always at pinned positions. `nearest(position)` is what a
`CommandLogTarget.restore` rewinds to. A shared `CheckpointBudget'State` bounds the bytes of every
cache and thins old unpinned snapshots past it. `VectorDocument` is `Snapshottable`.

## Commands and history

Each edit is a `ParameterizedCommand` over a record (`/ui/command-log`): `kind` names it, `title`
describes it, and `execute` applies it. A command that a drag updates live implements `replacing`
for the keys its tool tracks on `DrawingEditTransaction`. Commands act on a `DrawingCommandTarget`
(`stdlib/gui/drawing/command-target.bx`), which also holds the parameter helpers they share.
`DrawingHistoryLog.log` (`stdlib/gui/drawing/history-log.bx`), an `InvocationLog`, is the editor's
undo history, and `DrawingHistoryLog` is its `CommandLogTarget`, rewinding to checkpoints.

## Layer types

An embed layer is an `embed-group` node whose `layer.type` setting (`canvas-layer-type-key`) names
its type; `DrawingDocument.add-embed-layer` makes one, `is-embed-layer` and `layer-type` read it,
and the format writes it as an `embed` node that keeps every setting and value it holds. The model
sees a type only through `DrawingLayerBehavior` (`stdlib/gui/drawing/layer-behavior.bx`), set as
`DrawingDocument.layer-behavior`, which answers `DrawingLayerTraits` (resizable, keeps-aspect,
rotatable, enterable) and hit tests. The transform frame and the editor's frame handles honor those
traits.

At the graphics layer, `CanvasLayerType` and `CanvasLayerRegistry`
(`stdlib/graphics/canvas-layer.bx`) define the rendering contract (`type-id`, `paint`,
`paints-content`, `info`, `snapshot`, `set-live`) and implement `CanvasLayerProvider` with
placeholder rendering for unregistered types and optional fallback delegation.

`DrawingLayerType` (`stdlib/gui/drawing/layer-type.bx`) extends `CanvasLayerType` with what the
canvas and panels need: `title`, `icon`, `thumbnail`, `traits`, `hit`, `cursor`, `handles` and
their drags (`active-handle`, `press-handle`, `drag-handle`, `release-handle`), `paint-overlay`,
`enter` and `leave`, `sidebar`, and `apply-edit`. A host adds its types to a `DrawingLayerRegistry`,
which keeps them in a `(of CanvasLayerRegistry DrawingLayerType)` (`canvas-layers`), acts as both
the canvas's `CanvasLayerProvider` and the document's `DrawingLayerBehavior`, and is passed as
`DrawingCanvas.layer-types` and `DrawingLayerPanel.layer-types`. Types get a `DrawingLayerContext`
with the editor, camera, a document-space `DrawingOverlayHost` for inline widgets, a repaint
request, and `run` for undoable commands. `drawing.set-layer-values`
(`stdlib/gui/drawing/layer-value-commands.bx`) sets an embed layer's settings or values and
coalesces a gesture's began, changed, and ended phases into one step. See
`examples/gui/drawing-layer/drawing-layer-app.bx` for a minimal custom `DrawingLayerType` example.

Double-clicking an embed layer emits `DrawingEditor.layer-opened`; the canvas asks its type to
`enter`, and on success calls `DrawingEditor.enter-layer`. An enterable layer becomes
`DrawingDocument.entered-layer`, so the tools draw into it and hit-testing reaches its children;
Escape or a press outside a non-enterable layer calls `exit-layer`, which emits `layer-exited` and
the type's `leave`.

## Program layers

`DrawingProgramLayers` (`stdlib/gui/drawing/programs.bx`) is the built-in `"program"` layer type.
Its layers' `program` setting names a drawing program and their `parameter.<name>` settings hold its
values. It runs one `DrawingProgramSession` per layer over `/graphics/program-protocol` and paints
its frames. The host makes it with a `DrawingProgramCatalog`, which finds and builds programs, and
calls `sync` on each editor revision. Entering a program layer makes it `active`: its children paint
and its handles show, and their paths reach the program through `drawing-program-paths`
(`stdlib/gui/drawing/program-paths.bx`). A host can show a layer's handles without entering it
through `DrawingCanvas.focus-layer`. A handle drag's answers become one `drawing.set-layer-values`
step, and its `sidebar` and `apply-edit` show and apply its parameters.

## Canvas

`DrawingCanvas` (`stdlib/gui/drawing/canvas.bx`) is configured rather than subclassed. `extent`
(`boundless`, `artboard`, `content`) says whether it draws the artboard or clamps the camera to the
fit area; `fit-policy` (`manual`, `initial`, `always`), `fit-area`, `fit-insets`, `fit-frame`, and
`zoom-range` place the camera; `interaction` (`edit`, `read-only`, `view-only`) says what pointers
do; `tools` drives `DrawingEditorCommands` key modes and `DrawingToolPalette`; `insert-sources` take
paste and drop (`DrawingImageInsert` by default); `snapping` turns snapping on. `overlays` and
`underlays` are `DrawingOverlayPainter`s (`stdlib/gui/drawing/canvas-config.bx`) given a
`DrawingOverlayFrame`; `drawing-standard-overlays` (`stdlib/gui/drawing/canvas-overlays.bx`) adds
the pixel grid, layer overlays and handles, guides, selection, snap, and selection-box painters
around a host's own. Overlay colors are `DrawingCanvasTheme` style props.

## Cursors

The drawing canvas uses Option changes, which `Box.modifiers-changed` delivers, to update
Bézier-handle cursor feedback. See `stdlib/gui/drawing/cursors.bx` for cursor artwork and role
mapping, and `stdlib/gui/drawing/canvas.bx` for reactive canvas integration.
