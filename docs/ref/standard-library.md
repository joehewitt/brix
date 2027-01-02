# The Standard Library

The standard library comes with the compiler. Its source is in the `stdlib` folder of the
toolchain, one folder for each library, and it is the reference for what each module declares:
a declaration marked `+` is public.

## Importing

A module's import path is its path under `stdlib`, without the file's extension: `/os/path` is the
module in `stdlib/os/path`. An import, `(import /os/path)`{.brix}, makes the module's public names
usable in the file that imports it. Modules covers imports in full.

A folder's module of the same name gathers its library: `/tui` is `stdlib/tui/tui`, which passes on
the public names of the library's modules. Importing it imports the whole library; importing one
module, such as `/tui/table`, imports only that module and what it passes on.

Some modules are imported into every module without being named:

- **Always**: `core` and the core modules for errors, numbers, strings, types, backing storage,
  arrays, function types, collections, lists, maps, ranges, streams, channels, events, tracked
  values, parsing and tasks.
- **In a module that writes grammars**: `core/tokenstream` and `core/patterns`.
- **In a module that writes markup**: `core/markup`.
- **In a module that declares or extends a style sheet**: `core/style`.
- **In a program's entry module, and in a module that writes probes, when probes are compiled
  in**: `core/probes`.

Modules whose names start with `_` are the libraries' own internals.

## Language support

### core

The types and runtime the language itself is built on. Most of it is imported into every module;
see [Importing](#importing). The Built-in types chapter covers what those modules declare: numbers,
`String`, `List`, `Map`, `Array`, ranges, errors, streams, channels, tasks and function types.
`core` also declares the `console` effect and its door `print`, which every print calls.

These core modules must be imported by name:

| Module | Holds |
| --- | --- |
| `/core/table` | `Table` and `ImmutableTable`: rows of a struct type stored as columns. See Collections. |
| `/core/bitmap` | `Bitmap` and `BitmapBuffer`: bits read and set by index. See Collections. |
| `/core/arena` | `Arena`: memory that is freed all at once, outside the collector. See Native code and memory. |
| `/core/array-builder` | `ArrayBuilder`: an array that grows as items are added. See Collections. |
| `/core/scratch` | A stack of scratch memory in an arena. |
| `/core/atom-pool` | Interning: one shared copy of each text. |
| `/core/gc` | `Weak`: a reference that does not keep its object alive. |
| `/core/animatable` | `Animatable`: the interface of values that motion can move between. |
| `/core/list-cursor` | `ListCursor`: a position in a list that steps and wraps. |
| `/core/keyed-list` | Immutable keyed-list helpers (`index-by-key`, `find-by-key`, `replace-by-key`, `update-by-key`, `insert-after-key`, `move-by-key`, `move-after-key`, `remove-by-key`). |
| `/core/dom` | `Node`: a generic tree of content nodes. |
| `/core/pattern-helpers` | Helpers for grammars that keep state while they match. |
| `/core/lanes` | `F32x4`, `F64x2`, `I32x4`, `U32x4`, `I64x2`, `U64x2`, `Mask32x4`, `Mask64x2`, `select`, `bits` and array-to-lane views. See [Lane types](lanes.md). |
| `/core/intrinsics` | Low-level operations, including leading-zero counts and scalar and lane float math (`sqrt`, `abs`, `min`, `max`, `floor`, `ceil`, `round`, `trunc`, `fma`). |

### stream

Operations on streams. `/stream` gathers all but one of its modules.

| Module | Holds |
| --- | --- |
| `/stream/aggregate` | `reduce`, `scan`, `sum`, `count`, `first`, `last`, `all`, `some`. |
| `/stream/filter` | `take`, `skip`, `distinct`, `every`. |
| `/stream/combine` | `zip`, `product`, `indexed`, `repeat`, and `or`, which merges two streams as their items arrive. |
| `/stream/coincidence` | `buffer`, `window`, `pairwise`, `partition`. |
| `/stream/inspect` | `any`, `contains`, `reversed`, `forever`. |
| `/stream/sort` | `sort` and `merge-sort`. |
| `/stream/router` | `Router` and `EventDispatcher`: sending each item to the handlers it matches. |
| `/stream/timing` | Streams of numbers driven by time. Not part of `/stream`. |

### gc

Control over the garbage collector. `/gc` passes on `Weak` from `/core/gc`, and adds `on-reclaim`,
which runs a cleanup after an object is collected, as well as `collect-garbage` and
`return-free-memory`. Modules that hold native resources, such as open files, use it to release
them. `gc-memory` reports the collector's memory: live bytes, the heap goal, committed bytes and how
much of them spans hold, free committed bytes and how scattered they are, peak demand, the retention
target, the free bytes not yet returned, footprint and the collection count. `set-minimum-heap-goal`
sets the smallest heap goal, the size the heap may reach before a collection starts, which is 32 MB
by default. A program that would rather spend memory than run more collections, such as the
compiler, sets a larger one.

## Values and data

### time

Durations, dates, clocks and timers. `/time` gathers every module except `/time/timer` and
`/time/fake-clock`.

- `/time/duration`: `Duration`, the units from `ns` to `weeks`, `wait` and `timeout`, and the
  calendar spans from `months` to `milleniums`.
- `/time/clock`: `ClockTime`, `measure`, and the `clock` effect, whose doors every read of the clock
  and every timed wait go through; see Functions.
- `/time/datetime`: `DateTime`, `Date`, `Time`, `Month`, `now` and `today`, and the positions
  `Hour`, `Minute` and `Second`. A `Date` or `DateTime` plus `months` is the same day months later.
  A `DateTime`'s `since-epoch` is shifted by its zone's offset. Its `utc-seconds` is the true Unix
  time, for native code and for comparing times in different zones. `from-utc-seconds` makes a
  `DateTime` from a true Unix time. Adding or subtracting seconds moves the instant, and the
  difference of two is the time elapsed between them.
- `/time/zone`: `TimeZone`, `utc` and `local`, and `local-offset-at`, the local offset at a given
  time, which follows past daylight saving rules. A `DateTime` in `local` takes the offset in force
  at its own time. A wall time that happens twice reads as the earlier one, and one that the clocks
  skip reads with the offset from before the change.
- `/time/timestamp`: reading and writing ISO 8601, RFC 2822 and RFC 3339 timestamps.
- `/time/deadline`: `Deadline`.
- `/time/debounced`: `debounced` and `throttled` streams.
- `/time/flicks`: `Flicks`, a unit of 1/705,600,000 of a second, chosen so that a frame at common
  video and audio rates lasts a whole number of flicks.
- `/time/timer`: `Timer`, `TimerLoop` and `AnimationLoop`.
- `/time/fake-clock`: `FakeClock`, a fake for `clock` whose clock moves only when `advance` moves it.

### math

- `/math`: `π`, angles in radians and degrees (`rad`, `deg`, `°`), `abs`, `round`, `floor`,
  `sqrt`, trigonometry, `random`, `min`, `max` and `clamp`. `Random` is a generator of its own:
  `(call Random 42u)` gives the same numbers on every run, `split` makes another from it, and
  `draw` gives its next raw `U64`. The `random` effect's doors are every draw from the system:
  `random-seed`, the draws `random` makes, and `random-bytes` in `/crypto`. `entropy-bytes`
  gives bytes drawn through `random-seed`, and `uuid-v4` a random UUID made from them.
- `/math/fake-random`: `FakeRandom`, a fake for `random` that draws what `Random` does from its
  seed, so the same seed gives the same draws.
- `/math/easing`: `Easing` and `CubicBezier`.
- `/math/motion`: motions that move a value over time: `spring`, `ease-in-out`, `linear`, `steps`,
  `decay` and `keyframes`.

### units

`/units` declares `Percent` (`%`) and `Ratio` (`%%`), pure numbers that scale what they multiply,
and `Scale`, which maps a ratio onto a range. It passes on `/units/distance`, the lengths from `nm`
to `miles`. `/units/temperature`, imported on its own, declares the temperatures `°c`, `°f` and
`kelvin` and the differences between them, `kelvins` and `rankines`. Pixels are declared in
`/graphics/primitives` and durations in `/time/duration`. Units explains how unit families are
declared, converted and combined.

### geo

`/geo` works with places on the Earth. `Coordinate` is a latitude and longitude in degrees, with
great-circle distance, bearing, destination and interpolation, and `GeoBounds` is a box of them
that can contain, intersect, join and pad others. Web Mercator projects coordinates to the unit
square as `MercatorPoint` and names map tiles as `TileId`, in the XYZ or TMS scheme, and
`tiles-covering` lists the tiles a turned view shows, nearest the center first. `LocalFrame` turns
coordinates into meters east and north of an origin and back. `read-geojson` and `geojson-of` read
and write GeoJSON points, lines, polygons, features and feature collections.

`/geo/location-session`, imported on its own, reads the device's location and compass on iOS. A
`LocationSession` keeps the latest `LocationFix` in `location` and the latest `HeadingReading` in
`heading`, and sends each one as a `fix-received` or `heading-received` event. `start-location` and
`start-heading` run apart, each with its own status and error, and `accuracy`, `distance-filter-m`
and the other settings may change while they run. The first fix may be an old one the system kept,
so check its `timestamp-ns`, which counts from the Unix epoch. A fix's altitude, speed and course
are null when the device can't tell them, and `true-heading-deg` is null unless location updates
run too. Headings follow the top of the app's window as it turns, and the iOS Simulator has none.
On macOS the module compiles, but `start-location` fails, as a `MacApp` can't yet give the reason
macOS shows when it asks for access.

`start-location` asks for access when the user hasn't been asked, and `request-authorization` asks
and waits for the answer. With `(:always true)` it then asks iOS for access at all times without
waiting: iOS asks once and never reports a refusal, so watch `authorization` for `always`.
`is-precise` is false when the user shares only an approximate location. To record in the
background, set `allows-background-updates`, start while the app is in use, and list `location` in
the `background-modes` of its `IOSApp`. Access while in use is enough for that.

### data

Data formats. `/data` itself declares only the interfaces of readable and writable data; each
format is its own module.

| Module | Holds |
| --- | --- |
| `/data/json` | `JSON`, `parse-json` and `to-json`, and records as JSON. |
| `/data/jsonl` | JSON Lines. |
| `/data/jsonrpc` | JSON-RPC requests and responses. |
| `/data/csv` | A grammar for CSV files. |
| `/data/markdown` | Parsing Markdown into a tree of nodes. |
| `/data/sexp` | S-expressions. |
| `/data/source-tree`, `/data/source-sexp` | An editable tree of source text. |
| `/data/plist` | Binary property lists. |
| `/data/protobuf` | Reading and writing protocol buffers. |
| `/data/binary` | `ByteReader` and `ByteWriter`. |
| `/data/deflate` | `deflate` and `inflate`, zlib compression of bytes. |
| `/data/stream` | `DataStream`. |
| `/data/sqlite` | `SQLite` databases, statements and rows. |
| `/data/diff` | Line diffs. |
| `/data/fuzzy` | Fuzzy matching and edit distance. |

`/data/json` writes and reads a value of any [Codable](types.md#codable) type, and lists, maps and
optionals of them. `(call encode-json value)`{.brix} gives `JSON` and
`(call decode-json Type json)`{.brix} gives the value, as `(as value JSON)`{.brix} and
`(as json Type)`{.brix} do, and `to-json` and `parse-json` go to and from text:

```brix
(import /data/json)

(main
  (let shot (call Shot "s1" (:start-frame 12) (:move (call (. Move pan) (call Pan 30)))))
  (print (call to-json (. shot move)))
  (print (call to-json (call Shot "s2") (. JSONKeys snake)))
  (let read (call parse-json Shot "{\"id\": \"s3\", \"start_frame\": 4}" (. JSONKeys snake)))
  (print (. read start-frame))
  (print (== (as (as shot JSON) Shot) shot))
  (call try-read "{\"shots\": [{\"id\": \"a\"}, {\"id\": \"b\", \"start-frame\": \"late\"}]}")
  (call try-read "{\"shots\": [{}]}")
  (call try-read "{\"shots\": [{\"id\": \"a\", \"move\": {\"type\": \"spin\"}}]}")
)

(fn-do _ try-read _
  (param text String)
  (let reel (catch (call parse-json Reel text)))
  (if (= (| (: failure Error)) reel)
    (print (. failure message))
  )
)

(type + Pan (is Tuple)
  (implements Codable)
  (prop + degrees Float)
)

(type + Move (is Union)
  (implements Codable)
  (variant hold)
  (variant pan Pan)
  (variant custom String)
)

(type + Shot (is Tuple)
  (implements Codable)
  (prop + id String)
  (prop + start-frame Int (= 0))
  (prop + move Move (= (. Move hold)))
  (prop + note (? String))
)

(type + Reel (is Tuple)
  (implements Codable)
  (prop + shots (list Shot))
)
```

```output
{"type": "pan", "degrees": 30}
{"id": "s2"}
4
true
shots[1].start-frame: expected Int, found String
shots[0].id: missing
shots[0].move.type: expected one of hold, pan, custom, found "spin"
```

- **Keys** are the fields' names. `(. JSONKeys snake)`{.brix}, given last, makes them `start_frame`,
  and `(. JSONKeys camel)`{.brix} `startFrame`. A map's own keys and the names of cases are never
  changed.
- **Left out.** A field that equals its default is not written, and neither is an optional that
  holds nothing.
- **Missing.** A key that is missing, or `null`, gives the field its default, and an optional
  without one `null`. Any other is an error. Keys that name no field are ignored.
- **Unions.** A union whose cases hold no values is the name of its case. Any other is an object
  with the name under `type`, beside the fields of the record the case holds, or with any other
  value under `value`. Such a record cannot have a field of its own written as `type`.
- **Errors.** A `JSONError` says what was wrong and where, and holds them apart in `path` and
  `reason`.

### regex

`/regex`: `Regex`, which matches, finds, replaces and splits text, and `RegexMatch`.

### crypto

`/crypto` gathers `ChaCha20Poly1305` encryption, SHA-1 and SHA-512 digests, HMAC and HKDF,
`random-bytes`, and an SRP client for password logins.

## The system

### os

Files, processes and the environment. There is no `/os` module; import each one.

- **Files and paths:** `/os/path` (`Path`, with joining by `/`, file information, directory
  listings and change notifications, `remove-tree`, and the doors of `files`), `/os/file` (`File`,
  standard input and output and the doors of `console` they go through, and reading and writing
  whole files; `sync` waits until a file is on the disk, `drop-cache` makes the next read come from
  it, and `try-lock` locks a file against other processes), `/os/volume` (`volume-info`: the name,
  identifier, mount, format, capacity and free space of the volume that holds a path), `/os/fake-console` (`FakeConsole`, a fake for `console` whose streams are pipes and whose `print` writes to its output), `/os/files` (the `files`
  effect, which every call that names a path on the disk goes through), `/os/fake-files`
  (`FakeFiles`, a fake for `files` that maps every path into a real folder), `/os/file-tree` and
  `/os/file-session` (watched trees of files).
- **The environment:** `/os/env` (environment variables and the working directory, and the
  `environment` effect, whose doors are `env`, `set-env`, `environment` and `/os/path`'s
  `executable-path`), `/os/fake-environment` (`FakeEnvironment`, a fake for `environment` that
  starts with no variables; a process started under it gets only the variables it holds, so
  `PATH` too must be set or passed), `/os/cli`
  (command lines: `CommandLine`, subcommands, flags, options and arguments), `/os/shell` (the
  login shell's environment), `/os/bundle` and `/os/app-support` (an app's bundle and its
  application support folder).
- **Processes:** `/os/process` (`Process`, pipes to and from processes, and the `process`
  effect), `/os/fake-process` (`FakeProcess`, a fake for `process` that runs a Brix script for each
  program started under it), `/os/pty`,
  `/os/signal`, `/os/memory-pressure` (`memory-pressure`, which sends a warning or critical level
  when macOS or iOS runs short of memory), `/os/power` (`is-on-battery`, true while a Mac runs on
  a battery or another limited power source), `/os/tty`, `/os/shared-memory`, `/os/message-channel`,
  `/os/outbox` and `/os/mach-port`. `/os/companion-app` (`CompanionApp`, an app that ships with this
  one: finds the bundle built in the same checkout or installed beside this app, compiles it in a
  checkout and opens it) and `/os/running-process` (`RunningProcess`: the processes that listen on a
  port or have a file open, and stopping one).
- **Terminals:** `/os/terminal` gathers a terminal emulator, a shell session in a pseudo-terminal,
  and terminal paths.

### net

Networking. There is no `/net` module; import each one.

| Module | Holds |
| --- | --- |
| `/net/url` | `URL` and query strings. |
| `/net/dns` | Addresses, ports and name resolution. |
| `/net/interfaces` | `network-interfaces`: the IPv4 addresses this machine has, and the interface each belongs to. |
| `/net/network-monitor` | `NetworkMonitor`, whose `path` says whether this device is online, on Wi-Fi or cellular, and on an expensive or constrained connection, and follows each change. |
| `/net/socket` | TCP and TLS connections and listeners. |
| `/net/http` | `http-get`, `http-post`, `http-fetch`, requests and responses. |
| `/net/http-server` | `HTTPServer` and its routes, which may answer WebSocket upgrades. |
| `/net/local-server` | `LocalServer`, a companion app that serves this Mac on a port: `bring-up` reuses the one that matches this app, or replaces it and waits for the new one. `running-program` identifies the server in its replies. |
| `/net/sse` | Server-sent events. |
| `/net/websocket` | `WebSocket`, either end of a WebSocket connection. |
| `/net/dns-sd` | Finding services on the local network. |
| `/net/network` | The `network` effect, whose doors are connecting, listening, accepting, resolving, finding services, listing interfaces and monitoring the network path. |
| `/net/fake-network` | `FakeNetwork`, a switchboard that is a fake for `network`: a listener and a client in one program meet through it with no port, and a secure connection is a plain one. |

A `NetworkMonitor` keeps the latest `NetworkPath` in `path`, and sends each one that differs as a
`changed` event. The first report arrives a moment after the monitor is made, and always sends
`changed`. Until then `path` is online and nothing else, so an app shows no offline notice as it
starts, and one that waits for `is-wifi` waits. `is-wifi` is true of a wired connection too,
`is-expensive` of cellular and personal hotspots, and `is-constrained` in Low Data Mode. An online
path has a route to a network, which doesn't promise that a server answers. Close a monitor when
done, as an open one keeps the program running. On Linux it reports one path, online and wired.

### git

`/git` reads and changes Git repositories by running the `git` command: status, logs, diffs,
commits, merges, fetching and pushing, worktrees, and watching a worktree for changes. It needs
`git` to be installed.

## Interfaces

### ui

What graphical and terminal interfaces share. `/ui` gathers commands and their history, undo, key
combinations and key maps, input, selection, modes, recent items and type-to-select. Import
`/ui/panes` for pane layouts, `/ui/virtual`, `/ui/virtual-layout` and `/ui/virtual-recycler` for
lists that create only the rows in view, and `/ui/app-state` for state saved between runs.

### gui

Native desktop and mobile apps, written as markup and styled with style sheets. `/gui` gathers 93
modules and `/ui`:

- **Apps and layout:** `App`, `Window`, `Box`, flex, flow and grid layouts, positions, themes and
  style shorthands.
- **Text and images:** `Text`, `Label`, `TextInput`, images, vector images and icons.
- **Controls:** buttons, check boxes, switches, toggles, sliders, number and color fields, color
  pickers, selects, combo boxes, segmented controls, progress bars and disclosures.
- **Collections:** list boxes, tree boxes, column trees, thumbnail grids, virtual lists, tab bars,
  sidebars, toolbars and timelines.
- **Overlays:** popups, popovers, menus, dialogs, tooltips, toasts, command palettes and a
  full-screen photo viewer.
- **Motion and gestures:** animation, keyframes, swiping, pinching, dragging, zooming and resizing.
- **The system:** the clipboard, file dialogs, the share menu and status items.

Other modules are imported by path: `/gui/desktop` (the trash and opening URLs),
`/gui/server-host` (`ServerHost`, a server that runs in a status item app, on a worker of its own),
`/gui/login-item` (opening the app at login),
`/gui/local-notifications` (notifications an iOS app schedules for itself),
`/gui/ios-widgets` (an iOS app's widgets, controls and Live Activities),
`/gui/web-view`, `/gui/terminal-view`, `/gui/workbench`, `/gui/preview` (rendering components to
images with their layout), `/gui/preview-view` (running those previews live in another app), and
views of UIs that another process renders. `/gui/markdown`, `/gui/code-editor`, `/gui/file-browsing`
and `/gui/chat` each gather a larger component. `/gui/map` gathers an interactive map: `MapView`
pans, zooms and turns a `MapCamera` over layers of map tiles, raster overlays, vector features and
markers, hit-tests them top down, and shows a scale bar, a compass and attribution; `SelectTool` and
`MeasureTool` handle pointer gestures on it. Icons from the Lucide set are each a module of their
own, such as `/gui/icons/lucide/star`, and so are the icons of AI providers, such as
`/gui/icons/ai/claude`.

An iOS app handles links of its own when its `IOSApp` lists their schemes in `url-schemes`, such as
`(list "notes")` for `notes://…`. Each URL reaches the `App` as text in an `open-url-requested`
event: after `main` ends when the link launched the app, and just before `foregrounded` when it
brought the app back. Any app can send one, so check the text before acting on it. A `MacApp` can't
declare schemes yet.

`open-url` opens a URL in the app that handles it, and is false when none did. On iOS it waits for
the answer, because iOS may first ask the user whether one app may open another.

`schedule-notification` shows a `LocalNotification` at once, or after its `delay`, once
`request-notification-authorization` is true. iOS asks the user the first time only. Scheduling an
`id` again replaces the notification that has it, and `cancel-notification` takes it away whether or
not it has been shown. Its `category` names the buttons that `register-notification-category` gave
it. On a Mac authorization is always false, and the other calls do nothing.

Pressing one of those buttons reaches the `App` as an `action-requested` event, whose `AppAction`
holds the button's `action` as its `name`, and the notification's `argument`, or its `id` when it
has none. A tap on the notification itself opens the app, and its name is
`notification-opened-action`. A button does not open the app: iOS may launch it in the background,
with about 20 seconds to finish. An action that arrives before the app runs waits until `main` ends.

An iOS app's widgets, controls and Live Activities are drawn by an app extension, which is written in
Swift and built into the app. An `IOSExtension` inside the `IOSApp` declares one. Its `sources` is a
folder of Swift files beside the program, its `point` the kind of extension, and its `id` the app's
`id` and a suffix. It takes the app's `version`:

```text
(<> IOSApp
  (= id "com.example.notes")
  (= name "Notes")
  (= app-groups (list "group.com.example.notes"))
  (= supports-live-activities true)
  (<> IOSExtension
    (= id "com.example.notes.widgets")
    (= name "Notes Widgets")
    (= point "com.apple.widgetkit-extension")
    (= sources "widgets")
  )
)
```

`app-groups` names the folders the app and its extensions share, and `supports-live-activities` lets
the app show Live Activities. On a device, the app and each extension need a provisioning profile of
their own that grants every group, and a build fails when one does not.

`/gui/ios-widgets` is the app's side. `write-app-group-file` writes a text file to a group's folder in
one step, so an extension never reads half of it, and is false when the app has no such group;
`app-group-path` is the folder. `reload-widgets` and `reload-controls` then ask iOS to draw them
again. `start-live-activity` takes a `kind`, an `id` of the app's own and a `payload`, a text such as
JSON, and gives the id iOS knows the activity by, or null when the user has turned Live Activities
off. iOS starts one only while the app is open, and the call raises an error otherwise.
`update-live-activity` and `end-live-activity` take that id, `update-live-activities` and
`end-live-activities` a kind, and `live-activity-ids` lists the ones still running, which outlive the
app. An ended activity goes away at once unless `lingers` is true. On a Mac these calls do nothing.

Every extension is compiled with three Swift types of Brix's own. `BrixActivityAttributes` is what
its `ActivityConfiguration` draws: it has the `kind` and `id`, and its state has the `payload`. The
other two are app intents for buttons, which take a `name` and an `argument` and reach the `App` as an
`action-requested` event, as a notification's button does. `BrixActionIntent` leaves the app in the
background, for a button in a widget or a Live Activity, and `BrixOpenActionIntent` opens the app, for
a control. They reach only an app that imports `/gui/ios-widgets`. iOS draws a widget again as soon as
its button is pressed, before the app has handled the action, so call `reload-widgets` once it has.

Every icon is an `Icon`: a vector image drawn in the current text color, 16 points square alone and
sized by the control it sits in, such as a button's slot. `(• text …)` colors it, and a component
sizes the icons inside it with a nested `(rule Icon …)`. An icon inside another icon fills it.

Text stays inside its box. A `Label` is one line that ends in "…" when it has no room: in a flex row
it shrinks before the boxes beside it, and in a column it keeps its height. Its `shorthand` takes
its place before the labels beside it shrink, and an empty one drops it with its margins and the gap
beside it. `text-wrap` set to `(. TextWrap word)` wraps it instead. A one-line `TextInput` ends in
"…" while it is not being edited. `flow-row` lays its children at their own widths and starts a new
line when the next one does not fit, unless it scrolls sideways, and both flow layouts put `gap`
between their children and lines.

`flex` gives a child the room its siblings leave in any flex or flow layout: the height left in a
column, or the rest of its line in a flow row. In a flex row or column it never gets less than its
minimum size and padding: when they do not fit, the children beside it shrink. A box whose children
are all `absolute` has no size of its own and needs `flex` or a size. `SurfaceWindow` lays out its
content as a flex column, as a `Window` does with `(• flex-col)`. `ImageTile` is as wide as its slot
and as tall as its picture's aspect, and its `fit` shows the picture whole (`contain`, the default),
fills the tile and crops it (`cover`) or stretches it (`fill`).

A toolbar gathers its controls in `ToolbarGroup`s, glass capsules whose `ToolbarButton`s,
`MenuButton`s, sliders and segmented controls take the toolbar's sizes. A button with no title is a
round icon button. A titled one leaves `gui-toolbar-icon-pad` beside an icon, a menu button's
chevron, or whatever fills its `leading` slot, and the larger `gui-toolbar-text-pad` beside its
title or its `trailing` slot. `gui-toolbar-icon-gap` separates them, so an icon or avatar sits
optically as far from the edge as a label does, and a button whose title is empty, as `has-title`
says, gives it no room. `GUIToolbarMetrics` holds these sizes with the item and group heights, and
`GUICompactToolbarMetrics`, applied under the `compact` theme tag, makes them smaller:
`(for: compact)` on an element sizes the toolbar parts beneath it.

`is-divided` on a `ToolbarGroup` draws a divider before each button that is one of its children,
after the first. A divider hides while the button on either side of it is lit, as its `is-lit`
says: hovered, pressed, on, or, for a menu button, open. `gui-toolbar-divider-space`,
`gui-toolbar-divider-width` and `gui-toolbar-divider-height` size it. `ButtonGroup`, its base, does
the tracking: it gives each of its buttons after the first `has-divider` and `is-beside-lit`, for a
style sheet to draw dividers from in other groups.
`ToolbarSplitButton` is a group of a primary button and a round chevron that opens a menu, with no
divider between them. Both fill the group's height, `gui-toolbar-split-height`, and the chevron's
circle overlaps the primary's end by `gui-toolbar-split-overlap`, so each lights its whole side when
hovered. It takes the primary's `title` and `action`, and slots for the primary's `leading` content,
`tip` and `actions` (its tooltip and context menu) and for the chevron's `menu` and `menu-tip`.

`PhotoView` shows photos as a phone's photo app does, in any box, and `PhotoViewer` is a popup that
holds one over its whole window. Their `present` takes a list of `Photo`s, the index to start at
and, optionally, a `PhotoOrigin` that gives the box each photo grows out of and shrinks back into.
On the way, the photo is cropped as that box shows it, with its frame, its rounded clip and an
`ImageView`'s `image-fit`, so it leaves and lands on the thumbnail exactly, and opens out to the
whole photo uncropped. A photo's `source` is an `Image`, a `Path` it loads at no more than
`max-pixel-size` pixels, or a `PhotoLoader` function. The viewer loads the photo shown and the ones
beside it off the main thread and lets the others go, its `preview` stands in until a photo loads,
and it holds each `Image` it is given until it closes. Once a photo is zoomed past its own pixels,
the viewer loads it in full, from its `full` loader or from its `Path` at up to `full-pixel-size`,
keeps the view in place when it arrives, and lets it go when the page turns. Until then the photo
is a stand-in, drawn smooth rather than as the crisp pixels and grid of a real image zoomed close.

`revise` replaces the photo at an index while the viewer is open, so a caller that loads its rows
on demand can fill in a photo's caption, detail and notes as they arrive without starting over.

A swipe or an arrow key turns the page and sends `paged`, with a black gap between the photos. On a
Mac, chevrons at the photo's sides turn it too, while the controls show; `has-step-buttons` turns
them off or, on iPhone, on. A
pinch zooms, and a double tap or double click zooms in around that point and glides back out to
fit. Zoomed in, a drag that reaches the photo's side carries on into the next or previous page,
which opens at fit. At fit, the photo follows a drag down, by finger or by two fingers on a
trackpad, and a pinch in, shrinking around the fingers as the backdrop fades, and the viewer closes
when the gesture would carry it far enough; otherwise the photo springs back. With Reduce Motion
on, it fades in and out instead. The `caption` and `detail` share a Liquid Glass pill at the top
that hides while the photo is zoomed in, and `notes` wrap in a pill above a bottom bar that holds
the `actions` slot. A close button, a back chevron on iPhone and × on a Mac, closes the viewer, as
do a click beside the photo, Escape and, on a still photo, Space. On iPhone a tap shows or hides
the controls and the status bar, and the bottom bar adds share and info buttons; on a Mac the
controls hide while the pointer rests, and share sits in the top toolbar. Share sends the photo's
`share` path, or its `Path` source, to `share-paths`. `PhotoViewerButton` gives buttons in the
`toolbar` and `actions` slots the viewer's own look. The `inspector` slot opens beside the photo,
or as a sheet from the bottom that a swipe up opens where the view is narrower than 640 points;
`has-info` offers it and `inspector-toggled` reports it. A video plays when it is shown, and swipes
and pinches pass through it; a Live Photo plays while it is pressed and fades back to its still.

Give `PhotoViewer` an `area` box and it covers only that box, as a page in place of what was there,
with the boxes around it, such as a sidebar, still in use. The photo opens from and closes into its
tile within the area, over the window's own background rather than black. One toolbar runs across
the top: a back chevron, the `caption` and `detail`, then the `toolbar` slot, share and, with
`has-info`, an info button that opens the `inspector` slot as a pane below it, beside the photo. At
fit the photo sits wholly below the toolbar; zoomed in, it runs under the glass. The bar leaves room
for the window's buttons when the area starts at the window's corner. Fill the slot with
`ToolbarButton`s in this mode. Arrow keys and Space go to the inspector, not the viewer, while it
holds focus.

A `PhotoView` with `is-inline` sits in a layout as one part of a screen rather than over it. Its
`present` shows the photo at once, with no backdrop, and nothing closes it: drags and pinches only
pan and zoom, and clicks beside the photo and keys pass to the boxes around it. It shows no step
buttons, and `present-tile` works as `present` does, hiding no tile. Hide its chrome with
`is-chrome-shown` and `has-close-button`, and zoom in or back to fit from a button with
`toggle-zoom`.

Swipes, pinches and zoomed pans follow the finger one to one and stretch past their ends by the
rubber band that `swipe-rubber-band` computes. A swipe turns the page when its position, carried on
by its speed, would pass halfway, and settles on a critically damped spring that starts at the
finger's speed; a touch catches it mid-flight. `ImageZoomView`'s `page-gap` sets the gap between its
pages, its `crop` clips what it paints to a rounded rect, and its `takes-scroll` function sees each
scroll first and returns true to take it, as `PhotoViewer` does for a drag down; `takes-magnify` does
the same for pinches. Its `is-stand-in` draws a low-resolution image smooth at any zoom, and
`keeps-view` holds the view in place when a larger copy of the image replaces it. `VelocityTracker`
estimates a finger's speed from its recent positions.

`ThumbnailGrid` lays out photos as a photo library does, filling its width with whole columns. Its
zoom buttons and pinches settle on a column count, with `can-zoom-in` and `can-zoom-out` saying
whether another is left. Section headers stick to the top, a date rail shows while it scrolls, and
it loads the thumbnails ahead of the scroll. Space or a click opens a photo, a secondary click or a
long press selects the photo under it before its menu opens, a drag from empty space draws a
marquee, and on iOS a tap opens, or toggles a check while `is-selecting` is on. It hands off to a
viewer in both directions: `origin-for` finds or scrolls to a photo's cell, `hidden-path`, bound to
the photo the viewer's `lifted` event names, hides the cell it grew out of, and with
`opens-by-pinch`, a pinch out at the largest size sends `pinch-opening` with the progress that
`PhotoViewer`'s `begin-open`, `track-open` and `end-open` follow. `PhotoViewer` shows the photos in
a filmstrip on iOS, its `has-filmstrip`.

Each time the page turns, the viewer scrolls the box the new photo would shrink back into on screen
behind it, so a close lands on the photo shown, not the one that opened. `present-tile` does the
same for a strip or grid of any `ThumbnailBox`es: given the tapped one and a box that holds the
rest, it finds the tile whose `path` is each photo's `thumbnail`, sets the tile's `is-lifted` to hide
it while its photo is out, and fades out only a photo with no tile.

`(• fill-anchor)` places a popup exactly over its anchor's rect, so a popup anchored to a box covers
that box and follows it as the window lays out.

`(• cover-window)` places any popup over its whole window. On iOS such a popup also covers the
screen's tab and navigation bars, and its `hides-status-bar` hides the status bar and the home
indicator, as `PhotoViewer` does while its controls are hidden. The window's `cover-frame` and
`cover-safe-area` give the area it covers and the insets that keep controls clear of the system's.

A `/gui/chat` workspace shows a chat in one of three ways, the `ChatPresentation` in its
`presentation`: `transcript` (the default document transcript with tool groups and prompt folds),
`bubbles` (conversational speech bubbles with sender heads, cards outside the bubbles and typing
presence), and `compact`, the transcript's turns with the thin lanes, header and composer that a
sidebar, a dock or a pane over a canvas has room for. `ChatCompactMetrics`, applied under the
`compact` theme tag that a compact pane turns on, holds those sizes. Changing `presentation` while
the chat is open keeps its draft, its live turn and the message at the top of the transcript in
place. Set the workspace's `is-floating` and put a canvas behind it: the transcript gives way to
bubbles above the composer, and clicks elsewhere reach the canvas. `ChatBubbles` shows the same
bubbles over any `ChatComposer`. An app that gives the workspace `ChatCards` can put its own cards
in replies, where an agent places one with a fenced `card` block that holds the card's ID. Its
`cards-in` shows cards for a reply's tool results too, and where `moves-cards` is true, such a card
shows only in the latest reply that has it.
`ChatWorkspace` also offers an `aside` slot beside the transcript that clears the composer dock and
hides while the chat floats or is compact.

`ChatServiceIcon` shows the icon of a chat service's `brand`: `antigravity`, `claude`, `codex`,
`fal` or `openai`. It shows nothing for any other brand, and its icon fills it at any size.

### tui

Terminal apps, written as markup with the same model as `gui`. `/tui` gathers apps, boxes, windows,
layouts, canvases, borders, styles, themes, colors, events and shortcuts, text and a text editor,
tables, buttons, dialogs, forms, panels, progress bars, spinners and status bars, as well as
`/ui/input`, `/ui/key-combo` and `/units`. Import `/tui/listbox`, `/tui/treebox`,
`/tui/columntree`, `/tui/virtual` and `/tui/terminal` separately. `/tui/code-editor` and
`/tui/file-browsing` each gather a larger component.

### code

The model behind code editors. `/code` gathers the text of a document, an editing session with
selections and undo, a document backed by a file, folding and comment toggling. Import
`/code/syntax` for syntax coloring, `/code/code-find` for find and replace, `/code/file-names` and
`/code/file-text` for finding files by name and by content, and `/code/structure` for editing Brix
source by its structure.

## Graphics and media

### graphics

Drawing, text, shaders and vector geometry. There is no `/graphics` module; import each one.

- **Values:** `/graphics/primitives` (`Coord` in `px`, `Rect`, `Dimensions`, `Insets` and drawing
  settings), `/graphics/point`, `/graphics/color` (`RGBA`, `HSVA` and named colors),
  `/graphics/matrix` and `/graphics/gradient`.
- **Drawing:** `/graphics/canvas` (`Canvas`, drawing to images, SVG and PNG), `/graphics/image`,
  `/graphics/text` (fonts and text layout), `/graphics/outline`, `/graphics/surface`,
  `/graphics/movie` and `/graphics/video-frame` (zero-copy BGRA and YCbCr frames with their color
  description, drawn with `Canvas.draw-frame`).
- **Shaders:** `/graphics/shader` and filters such as CRT, pixelate, wave, halftone and glitch.
  `/graphics/frame-shaders` grades video frames: focus peaking, zebras, false color, `.cube` LUTs
  and an Apple Log preview, set as a `FrameShader` on `Canvas.draw-frame` or `CameraView.look`.
  `/graphics/luma-histogram` counts the luma of video frames off the main thread.
- **Geometry:** `/graphics/path`, `/graphics/vector` (path commands and shapes), SVG paths, curves
  and curve fitting, intersections, polygons, offsets, strokes and boolean operations, and vector
  networks.
- **Documents:** a scene graph of graphic nodes, paint styles, and vector documents with their
  rendering.

### media

Sound. There is no `/media` module. `/media/synth` declares sound patches in `hz`,
`/media/mixer` mixes voices, `/media/audio-output` plays them, `/media/spectrum` analyzes them,
and `/media/wave-file` writes WAV files. `/media/camera` captures live video: camera access,
devices, their formats and a `CameraSession` that keeps its latest frame, takes zoom, focus,
exposure, white balance and torch settings, and reports a `CameraMeter` read with each frame and
the device's thermal `CameraPressure`. Its `start-recording` writes the session's video and
microphone to an HEVC, H.264 or ProRes movie as `MovieSettings` ask, pauses and resumes, and reports
the recording's duration, its dropped frames, the microphone's level in an `AudioMeter` and a failure
as a `MovieRecordingError` in `recording-error`.
`/gui/camera-view` shows the session and maps view points to device points for tap to focus.

A `CameraSession` also takes still photos. Its `PhotoConfiguration` prepares RAW, Live Photos,
depth, mattes and deferred delivery, and each `take-photo` with `PhotoSettings` ends in a
`PhotoCapture` of temporary files with metadata, a thumbnail, a metric `PhotoDepth` map and the
`CameraCalibration` that unprojects its pixels to meters. `hardware-shutter` turns the volume
buttons and Camera Control into `shutter-event`s. `/media/photo-library` asks for photo library
access and saves photos, RAW pairs, Live Photos and movies to the library.

Depth needs a camera that measures it. On an iPhone or iPad with a LiDAR scanner, `camera-devices`
lists a back camera of kind `lidar-depth`, whose depth is in absolute meters. A session asked for
depth, in photos or as a stream, picks a format that delivers it unless `format` names one.

On iOS 18, a session's `controls` put `CameraControl`s on the Camera Control button: the system zoom
and exposure bias sliders, and sliders and pickers of the app's own. Each control's `value` follows
the button and the app alike, and `is-overlay-active` is true while the button's overlay fills the
screen, for the app to hide its own. The session's `detects` asks for faces, bodies and codes, kept
as `Detection`s in `detections` with bounds in the upright frame from 0 to 1, and each new code
comes once as a `code-scanned` event; `camera-upright-rect-to-view` places a bound in a view.
Synthetic sessions simulate controls and detections.

Set a `CameraSession`'s `depth-stream` to a `DepthStreamConfiguration` to stream live depth,
filtered or not and paired with video frames by serial. `take-depth` fills a `DepthMap` with the
latest metric depth in meters, its confidence and the `CameraCalibration` that unprojects it.
`/media/ar` tracks the device through the world: a `WorldTrackingSession` streams camera frames
with a `CameraPose` per frame, tracking state, scene depth into a `DepthMap` and `SceneMeshAnchor`
meshes with optional classification. `/gui/world-tracking-view` shows its frames and maps world
points to view points. On macOS and the iOS Simulator both come from a synthetic scene.

`/media/audio-recorder` records the microphone to a file of its own. An `AudioRecorder` starts at a
path where no file exists yet, pauses, resumes and stops, and `stop` gives an `AudioRecording` with
its path, its duration and the `peaks` of its waveform; `cancel` deletes the file. While it records,
`level` and each `metered` event hold an `AudioLevel` whose `peak` and `average` run from 0 to 1.
`AudioRecorderSettings` choose the sample rate, channels, bit rate and `AudioFormat`. The `aac`
format writes an `.m4a` file that can be read only once the recording stops, and `aac-stream` an
`.aac` file that keeps what was recorded even if the program dies. `adts-duration` measures the
bytes of such a file by its complete frames, leaving out one cut short at the end. `start` asks for
microphone access when it is not yet settled, as `request-microphone-access` does. A failure comes
as an `AudioRecorderError` in `error` and a `failed` event. A phone call or another app that takes
the microphone makes the `state` `interrupted`, and the recording goes on when the system says it
may, unless `resumes-after-interruption` is off. On iOS an app records in the background when its
`IOSApp` lists `audio` in `background-modes`; without it, leaving the app interrupts the recording.
iOS silences haptics and system sounds while the microphone is on, unless `allows-haptics` is on.
An app bundle needs a `microphone-usage` text on either platform. `(call AudioRecorder true)`
records a synthetic tone, with no microphone.

An `AudioRecorder` can also keep only the sound in which people speak.
`(call (. recorder listen) folder settings gate)` leaves the microphone on, listens with the system's
sound classifier and records each stretch of speech as an `AudioClip`, a new file in the folder.
While it listens, `state` is `recording`.

- `clip` is the open clip, or null between clips, and `duration` and `peaks` describe it. `level` and
  `metered` go on between clips, and `speech` is the latest score, from 0 to 1.
- `clip-started` comes when a clip opens and `clip-finished` when it closes, with its `path`,
  `duration` and `peaks`. `clip-dropped` comes instead when nobody spoke in it, and its file is gone.
- `began-at` is the wall-clock time of a clip's first sample, in seconds since 1970. A clip starts
  `lead` before the speech that opened it, from sound kept in memory.
- `(call (. recorder keep-open) true)` opens a clip even in silence and holds it open until `keep-open`
  is called with `false`. The clip then closes `hang` after the last speech.
- `roll` finishes the open clip and starts another at the next sample, so a long clip can be split
  without losing sound.
- `stop` finishes the open clip, makes the `state` `idle` and gives null. `cancel` drops the open clip.
- An interruption, a change of microphone or a gap in the sound closes the open clip too, and a new
  one can open once the sound returns.
- If the classifier fails, or falls more than 3 seconds behind, a clip opens and stays open, so no
  speech is lost. A classifier that fails also gives an `error` and a `failed` event, but the `state`
  stays `recording`. One that falls 30 seconds behind counts as failed, and the clip then stays open
  until the sound next breaks.
- If a clip's file can't be written, the recorder gives a `file` error and its `state` is `failed`,
  even when that comes to light as `stop` finishes the clip.

An `aac-stream` file starts with 2112 samples of silence that the encoder adds and the format can't
mark, so a clip's first sample is that far into its file. The other formats start at the first sample.

`/media/speech-spans` finds where people speak in an audio file, on the device, with the system's
sound classifier. `(call speech-spans path)` gives a list of `SpeechSpan`s, each with its `start`
and `end`, and raises a `SpeechAnalysisError` when the file can't be read to its end.
`analyze-speech` gives a `SpeechAnalysis` with the `spans`, the file's `duration` and the `windows`
they were decided from, each with its `score` from 0 to 1. If the classifier fails, `problem` says
why, and all the sound it did not judge counts as speech.

Both take a `SpeechGate`, which decides what counts as speech, as `listen` does.
`/media/audio-recorder` exports it too.

- The classifier scores a `window` of sound every `hop`. Windows run from 0.5 to 15 seconds.
- A span opens at one window that scores `sure-onset`, or at two in a row that score `onset`. It
  starts `lead` before the first of them, so a span holds the start of the first word.
- A span closes once `hang` has passed since the last window that scored `release`.
- `lead` is at most 60 seconds and `hang` at most 3600. `hop` runs from a tenth of the window to all
  of it. Any other gate raises a `SpeechAnalysisError`, and makes `listen` fail with a `settings`
  error.

The defaults favor keeping speech. They pass over wind, birds, footsteps and engines, and miss mostly
single short words spoken alone. Windows from 0.7 to 0.975 seconds find the most speech.

`/media/media-metadata` reads what a photo or movie file says about itself, through ImageIO and
AVFoundation. `(call read-media-metadata path)` gives a `MediaMetadata` without decoding pixels or
reading the whole file, and a fact the file doesn't hold is null. It raises a `MediaMetadataError`
whose `kind` is `unreadable` when the file could not be read, so trying again may help, and
`unrecognized` when neither framework knows the format. Tasks may read many files at once.

- A `MediaTime` holds `wall-seconds`, the time on the camera's clock counted as if that clock showed
  UTC, and the `utc-offset` in seconds when the file records one. `epoch-seconds` is null without an
  offset, and `date-time` takes the zone to assume then. As text it is ISO 8601.
- `captured-at` is when the photo or movie was taken, and `digitized-at` is when the image became
  digital, which for a scanned print is the day of the scan. `modified-at` is when an image was last
  changed, `located-at` is the time of the GPS fix, and `header-time` is the creation time in a
  movie's header, given when the movie records no other date. Headers should be in UTC, but some
  cameras write local time.
- `coordinate`, `altitude-m`, which is negative below sea level, and `heading-deg` say where the
  camera was and where it pointed. `is-heading-magnetic` is true when the heading is from magnetic
  north.
- `make`, `model`, `body-serial` and `lens` describe the camera.
- `pixel-width` and `pixel-height` are the stored size, `orientation` is the EXIF orientation from 1
  to 8, for movies too, and `display-width` and `display-height` are the size once it is applied.
- `duration` is the length of a movie or sound. `content-identifier` is the same in a Live Photo's
  still and its movie.

`/media/content-type` gives the content type of an image, video or sound from its file extension
with `media-content-type`, and `media-bare-extension` lowercases an extension and drops its dot.
`/media/store` exports both, but importing `/media/content-type` alone brings in no storage or
network code.

## AI

### ai

Conversations with AI models. `/ai` gathers the model of a conversation (messages, tools and
events), branching chats, chat sessions and their storage in SQLite, API keys and sign-ins, and
image generation. Each provider is imported on its own: `/ai/claude`, `/ai/codex` and
`/ai/antigravity` drive those command-line tools on the runtime they share in `/ai/cli`, which also
declares the `CLIMCPServer` each is given, `/ai/openai/completions`, `/ai/openai/responses` and
`/ai/openai/images` call the OpenAI API, sharing `/ai/openai/client` for its address, requests and
errors, and `/ai/mcp` serves tools over MCP. Each provider lists the models it offers.
`AIToolLoop` runs toolkits over a provider that has no tools of its own, such as
`/ai/openai/responses`, and `/ai/imaging` adds a toolkit that draws. `/ai/services` connects the
default setup, gives each chat service a `brand` naming its provider, and finds any provider's model
by ID or name with `ai-model` and `ai-model-named`.

A tool's arguments can be a [Codable](types.md#codable) record. `ai-tool` makes a tool from the
record's type and a function that takes one, and a toolkit that lists such tools needs no `run` of
its own. `schema-for` gives the schema alone, and `ai-arguments` reads a call's arguments:

```brix
(import /ai/model)
(import /data/json)

(main
  (let kit (call NoteToolkit))
  (let request (call AIRequest "model" (call (of List AIMessage))))
  (let sent (call (of Map String JSON) (entry "note_text" "Buy tea")))
  (print (. (call (. kit run) request (call AIToolCallPart "p1" "c1" "add_note" sent)) output))
)

(type + NoteArguments (is Tuple)
  (implements Codable)
  (prop + note-text String)
  (prop + is-pinned Bool (= false))
)

(type + NoteToolkit
  (implements AIToolkit)
  (fn-expr + tools (list AITool)
    (list
      (call ai-tool NoteArguments "add_note" "Adds a note."
        (block
          (:handler (=> (request arguments) (call AIToolkitResult (str "Added " (. arguments note-text)))))
          (:descriptions (call (of Map String String) (entry "is-pinned" "Whether it stays on top")))
        )
      )
    )
  )
  (fn-expr + context (? String)
    (param request AIRequest)
    null
  )
)
```

```output
Added Buy tea
```

## Embedding

### script

`/script` is a small expression language for formulas that a program's users write: reading,
parsing, printing and evaluating them, rewriting them, and solving them for a value. Its values
include numbers, points, colors and ranges.

## Tools

These libraries serve the toolchain rather than programs.

- **lang** is the Brix compiler. Programs use one part of it: `/lang/product/mac-app` and
  `/lang/product/ios-app` declare the app bundle a program builds into, with its name, id, icon,
  document types and usage texts (such as `microphone-usage`, `location-usage` and
  `location-always-usage`), on `MacApp` its `automation-usage`, the text macOS shows before it lets
  the app control another, and on `IOSApp` its `background-modes`, such as
  `(list "audio" "location")`, the `url-schemes` of the links it handles, the `app-groups` it shares
  with its extensions, and each `IOSExtension` built into it.
- **probes** reads the records that probes write, for `brix probes`. Writing probes needs no
  import; see Probes.
- **test** is the library test modules use: `/test` declares test cases and how they report. See
  `brix test --help`.
