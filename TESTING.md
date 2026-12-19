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
