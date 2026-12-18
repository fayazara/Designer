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
