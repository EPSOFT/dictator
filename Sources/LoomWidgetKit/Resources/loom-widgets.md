# Loom widgets

For a table or list of existing data, use `show_table`. For a custom widget, call `widget_docs` with one query such as `{"query":"example calculator"}`. The tool returns the bundled example source directly. Query `examples` for the names, a symbol such as `withAnimation`, a section such as `animation Size changes`, or `search <text>`.

Adapt the example in a single file with `write_file` at `~/widgets/<name>/widget.loom` (lowercase letters, digits, hyphens and underscores, starting with a letter or digit). The main agent handles widgets with `write_file` and the widget tools. Call `send_widget` with `{"name":"calculator"}` to compile, validate, render in both themes and send. Edit the saved file on a diagnostic. For a resend, call it again by name with the same state and size. If delivery fails, report the failed step and what would resolve it. On success reply `NO_REPLY` unless the user needs a separate answer.

Simple things are one file. Games and complex tools are add-on projects with several documents: `addon_new` with kind `bubble`, `addon_write` the modules under `documents/` (`import hud from "./parts/hud.loom"`), `addon_check`, `addon_test` and `addon_preview`, then `send_widget` with `{"name":"assistant.<name>"}`. Sending the same project again updates its message; the user can install it from there. Everything is sent by name or id, never by pasting source.

Use `check_widget(name)` for compile-only diagnostics. For a custom layout or interaction, `preview_widget` accepts `actions` such as `[{"tap":"plus"}]` and returns the PNG path, tree, events and final state. Inspect the PNG when the appearance needs judgment.

## Widget essentials

- For a 3D game call `widget_docs` with `{"query":"example beacon"}` to get procedural Scene3D source. For 2D games query `example platformer` (Physics, Sprite, platformer controller) or `example arcade` (collisions and particles). Use the fixed-step engine. Mix scenes and a 2D HUD. Click to focus. Every game handles the keyboard with `on key(code, down)` (codes such as `left`, `right`, `up`, `down`, `a`, `d`, `w`, `s`, `space`) mapped to the same actions as its tap/press controls. For a first-person or orbit camera put `.onLook { yaw = yaw + dx * 0.2; pitch = pitch - dy * 0.2 }` on the game view: the click that focuses the game also locks the pointer (mouse look with a hidden cursor, `locked` tells whether it is captured), Esc releases it and still runs `on key("escape")`, and Telegram shows "Press Esc to exit" by itself. Let physics handle contacts. Query `game`, `physics`, `scene3d` or `input` for details.
- Imports: format, text, time, motion, p2d, g3d. Use inline pixel art, shapes or SF Symbols. Limit source to 64 KiB, initial JSON to 16 KiB and loops to the visible game board.
- `emit("ask", text)` posts the user's next message (1–60 bytes, first character other than `/`).
- `emit("request", data)` runs the executable `~/widgets/<name>/handler` with one argument (1–64 bytes, 30 s timeout). Declare `state response = ""` and `state responseError = ""`. Show initial data until the handler returns display-ready text (up to 1024 bytes).

## Motion

For interface transitions outside the game loop:

- Make every state change inside `withAnimation(0.25) { … }`.
- Give views that appear or leave (in an `if` or a keyed `for`) a `.transition(.fade)` or `.transition("grow@0.9|shrink@0.9")`. The other views slide to their new places.
- For a section that opens and closes (details, a forecast, more rows), put `.clip().animation(0.25)` on the container and `.transition(.fade)` on its contents. The widget's height then animates instead of jumping.
- For text whose value changes (a number, a score, a time, a label), put `.contentTransition("push")` or `.contentTransition("textMorph")` on the `Text`.
- For swapping one view for another (tabs, pages, steps), put `.contentTransition("fade")` on the container, or use `matchedGeometry("id")` for an element that moves between places.
- For bars, progress and chart values, put `.animation(duration: 0.35, curve: "easeInOut")` on the bar so new values glide.
- Keep motion calm: 0.2–0.35 s, `easeOut`, `.smooth` or `.snappy`. No looping or bouncing on content that isn't changing.
- Look up a specific effect with `widget_docs`, e.g. `{"query":"animation Size changes"}`.
