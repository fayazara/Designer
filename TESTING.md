# Rendering tests

Run from the project root on macOS with a logged-in desktop session for AppKit and WebKit.

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
```

The Swift package compiles the app’s model, rendering and export sources directly.
The previous standalone shadow checks now run with the suite. Use
`swift test --filter ShadowTests` to run just those checks.

To inspect the normalized PNG, PDF and SVG renders, set `DESIGNER_TEST_OUTPUT` to an
existing directory before running the tests. Each filename includes its source format
and comparison scale. PDF and SVG are rendered at both scales from vector exports.

The tests compare sRGB pixels on white at 1× and 2×. A mean channel difference of
3 or more fails. Fewer than 2% of pixels may differ by more than 48 levels in any
channel. Text allows 3% for font antialiasing and separately checks each line’s ink
position to within one point. Shadow tests also inspect transparent pixels directly.

PNG is the reference for cross-format comparisons. A defect shared by all three
renderers may pass. When adding a scene to `Tests/Scenes.swift`, include a specific
geometry or pixel assertion for any behavior that needs an independent check.

## Canvas preview

On a Metal-capable Mac the suite also compares GPU output against the reference
renderer across tile boundaries. It exercises the AppKit surface, incremental edits,
selection changes, camera motion, cache eviction, spatial queries and cancellation.

`SceneDiffTests` protects the part that decides what to redraw after an edit. It makes
random edits (moves, masks, booleans, blurs, reordering, reparenting, undo), draws the
whole page before and after, and fails if any pixel changed outside the reported area.
It also checks that the incrementally updated scene index matches one built from scratch.
Extend its list of edits when adding a layer property that can paint outside its own box.

`LifetimeTests` closes a window while idle, animating, typing and drawing tiles, and
fails if the editor, canvas or surface stays alive.

Set `DESIGNER_QUARTZ=1` when launching the app to compare the software fallback.
The Preview signpost appears in Instruments under Points of Interest.

Run the optional performance benchmark separately to avoid contention from WebKit.

```sh
DESIGNER_BENCHMARK=1 DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test -c release --filter PreviewBenchmark
```

Each scene uses a 2048 × 1536 offscreen target, five warmup frames and 30 measured
frames. The benchmark compares full Quartz redraws, small camera movements with
cached tiles, and rebuilding every visible tile with reusable masks and paths.
Metal timings include GPU completion. They exclude window presentation, interaction
overlays and input handling, so they do not measure the display refresh rate.

Use `--filter photoZoom` with the same release benchmark command to isolate
large images. It generates three 4800 × 3200 JPEGs and zooms around the middle
of the strip from 0.4 to about 2 pixels per point and back. The five warmup
frames include the initial image uploads. Check the median and p95 alongside
the tile counts. On the native Metal path the photo scene should report zero
Quartz rasterizations.

The photo benchmark also times first placement with JPEG bytes already in
memory. It reports the initial placeholder frame, then the elapsed time to
display previews and sharper versions at 0.8 pixels per point. Compare these
with the synchronous full-resolution frame. The placeholder timing measures
how soon the canvas can respond, independently of when the photos appear.
The navigation numbers still use the original full-resolution path.

To measure memory in isolation, run the optional benchmark with
`--filter exportMemory`. It places a generated 4096 × 3072 JPEG, encodes a
3× PNG, deletes the photo with undo enabled, then repeats undo, export and
redo six times. It reports process physical footprint at checkpoints, including
framework and allocator caches. These are samples, not peak values or the
footprint of a running app window. Check for sustained growth across cycles
and verify that an empty page holds zero tile bytes.

## Interaction

`InteractionBenchmark` drives the real canvas and editor over synthetic documents of
388 and 19,400 layers. It reports how long edits and snapshots hold the main thread,
how soon the first frame and the sharp picture after a zoom appear, and how often the
picture and the screen are renewed during a 120-step live resize. A frame has 8.3 ms
on a 120 Hz display.

```sh
DESIGNER_BENCHMARK=1 DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test -c release -Xswiftc -enable-testing --filter InteractionBenchmark
```

## Figma import

Run the importer tests with a real local Figma design using

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
DESIGNER_FIG="$HOME/Downloads/Mega Design Pack.fig" \
swift test --filter importsSampleFile
```

Run one sample per process to compare peak resident memory. The test times conversion
including text measurement, saving to a temporary package, matching the saved
bytes to the prepared document, and independently reopening the package. The
reported size sums the manifest, compressed scene and image payloads.
The last step deliberately retains both models and can use considerably
more memory than the initial import. These timings exclude window creation and
canvas rendering. Set `DESIGNER_TEST_OUTPUT` to an existing empty directory only
when you also want PNGs for every page and top-level layer.

Without `DESIGNER_FIG`, `swift test --filter FigmaImportTests` runs the self-contained
fixtures for compression, geometry, layer changes, component overrides and saving.

## Document storage

New designs and Figma imports use a macOS package with the same `.design`
extension as legacy JSON files. Finder presents the package as a single item.
Compress it in Finder before transferring through services that expect a regular file.
Opening and saving a legacy JSON document keeps it in that format.
**File → Save Package Copy…** creates a separate design with a new version-history
identity. Choose an unused name. Version 1 packages (a single compressed scene
with separate images) upgrade to version 2 on save. Older builds cannot read
version 2, so keep a copy before editing if you need to use both builds.

Package version 2 contains four entries.

- `manifest.json` records `formatVersion`, the uncompressed metadata length
  (`sceneBytes`), uncompressed layer file lengths (`chunks`) and image byte
  lengths (`assets`).
- `document.json.lz4` contains the document ID, pages, root order, styles and
  library metadata in DesignDocument JSON, with empty nodes and no inline images.
- `nodes/*.json.lz4` contains JSON arrays of layers. Scenes with up to 512 layers
  use one file. Larger scenes group by the first hexadecimal digit of the layer
  UUID, then use two digits for groups larger than 512. Root and child lists
  determine the stacking order. All compressed JSON uses Apple's LZ4 framing,
  readable with Foundation's `NSData.decompressed(using: .lz4)`.
- `assets/<UUID>` contains each referenced image in its original encoding.
  Both directories exist even when empty.

Each save walks reachable layers and compares their values against the cached
snapshot. It only encodes changed groups. AppKit can reuse unchanged files when
it provides a previous package and original contents URL. Version history has
its own checkpoint format and is independent of incremental document saves.

Run the storage tests with a real legacy file or package. The test writes a
temporary package, reopens it, renames one layer and saves atomically. It checks
layer IDs, image bytes, the saved edit and file numbers of unchanged layer files.
Run on a local volume supporting hard links. The source is read only.

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
DESIGNER_STORAGE_SAMPLE="$HOME/Documents/Designer/Mega Design Pack.design" \
swift test --filter DesignPackageTests
```

## Large document dragging

Run a drag on a temporary in-memory copy of a design. Choose a zero-based page
with a visible container. The benchmark moves a text layer when available and
then the container. It measures pointer handling and overlay drawing, including
the time until the preview first appears in the overlay. It excludes window
presentation. A drop into auto layout can return the item to its original slot.

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
DESIGNER_BENCHMARK=1 DESIGNER_BENCH_PAGE=7 \
DESIGNER_BENCH_DOC="$HOME/Documents/Designer/Mega Design Pack.design" \
swift test --filter heavyDocumentDrag
```
