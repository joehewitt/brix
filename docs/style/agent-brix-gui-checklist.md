# Brix GUI Checklist For Agents

Check GUI markup against these nine rules as you write it. [GUI style](agent-brix-style-gui.md)
gives each rule with its examples. Read a rule there when the line here does not settle a case, and
read the whole guide to review GUI code.

1. [YG-01](agent-brix-style-gui.md#yg-01-keep-gui-structure-declarative): Build the GUI from
   `(<> App …)`, `(<> Window …)`, controls, markup, styles, tracked reads and reactive streams,
   not native windows or children managed by hand. An `App` runs where `main` ends, so open what its
   windows read with `use` in `main`.
2. [YG-02](agent-brix-style-gui.md#yg-02-express-visual-states-in-style-rules): Hover, press, focus
   and selection are `when-style` rules, not handlers that copy state into paint. Animate with
   `motion` and the theme's `gui-motion-quick`, `gui-motion-smooth` and `gui-motion-bouncy`, a
   computed value with `animated`, arrivals and removals with `#is-entering` and `#is-leaving`,
   layout changes with `motion.layout`, drag reordering with `event.carry`, and scroll-linked
   motion with a `timeline`, not with a `Timer` or code that steps values. State that changes every
   frame loops `(for (on tick frames) …)` only while it moves.
3. [YG-03](agent-brix-style-gui.md#yg-03-use-semantic-controls-for-ordinary-interaction): Use
   `Button`, `Slider`, `TextInput` and other controls, and handle their semantic events. Raw pointer
   and key events are for custom direct manipulation.
4. [YG-04](agent-brix-style-gui.md#yg-04-preserve-component-ownership): The component that owns
   selection, activation, focus or propagation handles it. Rows render their inputs and delegate
   actions instead of reaching up to change a window or the app.
5. [YG-05](agent-brix-style-gui.md#yg-05-keep-layout-and-scrolling-in-the-box-system): Size, flow,
   place, clip and scroll with box properties and shorthands, not bounds arranged by hand or
   translated painting.
6. [YG-06](agent-brix-style-gui.md#yg-06-keep-custom-painting-behind-the-paint-boundary): Standard
   visuals are nodes and styles. Custom drawing goes in `paint-self`, works in content bounds and
   restores the canvas state. Event handlers never draw.
7. [YG-07](agent-brix-style-gui.md#yg-07-preserve-renderer-and-native-peer-boundaries):
   Display-scene state, native peers, invalidation and frame phases stay in the renderer and
   window, and native submission stays in bulk.
8. [YG-08](agent-brix-style-gui.md#yg-08-let-icons-and-text-keep-their-defaults): Write icons bare.
   Their slot sizes them and the text color colors them, in light and dark alike, so never set
   `stroke` or `fill` to make one follow the text. A `Label` ends in "…" on its own: give it
   `text-wrap` to wrap and `shorthand` for a shorter text, never `shrink`, `min-w` or
   `text-overflow` to truncate it. Chips and buttons that wrap go in a `flow-row`.
9. [YG-09](agent-brix-style-gui.md#yg-09-give-views-that-fill-a-slot-their-size-from-the-layout):
   A stage, a canvas, a video view or a box whose children are all `absolute` has no size of its
   own, so give it `(• flex 1)` or a `w` and an `h`. Show a picture with `ImageTile`, sized by its
   slot, and choose its `fit`.

Before handing off a view, preview it with `/gui/preview`, with text long enough to overflow, in
both `(. WindowAppearance light)` and the default dark appearance.
