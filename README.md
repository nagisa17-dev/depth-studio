# Depth Studio

Depth Studio turns video into a depth-map video on Apple Silicon Macs. A Swift engine runs Depth Anything V2 Small through Core ML. The Electron interface previews the input and output, with controls for depth colors, smoothing, and compute units. The app processes videos locally after the model is installed.

![Depth Studio on macOS with the original clip on the left, the Inferno depth map in the center, and conversion settings on the right](docs/samples/depth-studio.png)

## Try the sample

The two previews show the same instant in a five-second synthetic clip. Follow the white square in the input and the bright yellow square in the depth map.

1. Click **영상 선택…** and choose the [sample input](docs/samples/sample_input.mp4).
2. Click **찾아보기…** to choose an output file. Select **768** and **Inferno**, then click **Start**.
3. Enable **입력/출력 동시 재생** to play the previews together. Compare your result with the [sample depth video](docs/samples/sample_depth.mp4).

Both clips are 640 × 360. The input runs at 24 fps and the H.264 output runs at 30 fps.

## Build and run

You need an Apple Silicon Mac with macOS 15 or later, Xcode Command Line Tools with Swift 6, Python 3, and Node.js 22.13 or later in the Node.js 22 line with npm 10 or later. The first build downloads the Core ML model and npm dependencies.

From the repository root:

```sh
bash scripts/build-native.sh
cd app
npm ci
npm run dev
```

Select an input video and an output path, then start conversion. For a CLI example, run these commands from the repository root after building the engine:

```sh
native/DepthEngine/.build/release/DepthEngineCLI run \
  --input docs/samples/sample_input.mp4 --output sample-output.mp4 \
  --max-side 768 --style inferno
```

## Tests

After building the engine, generate the synthetic fixtures and run the Swift test executable from the repository root:

```sh
bash scripts/generate-fixtures.sh
native/DepthEngine/.build/release/DepthEngineTests
```

From `app/`, with the npm dependencies installed:

```sh
npm run build
npm run test:unit
DEPTH_TEST_BUILD=1 npm run build
npm run test:e2e
```

The Electron E2E suite includes mock and real-engine tests. Real-engine tests require the model, Swift executables, and generated fixtures. The packaged test also requires `PACKAGED_APP_PATH` pointing to the app built with `PACKAGE_TEST_BUILD=1 bash scripts/package-app.sh`.

## Package for local use

Run `bash scripts/package-app.sh` from the root. It builds and tests the native engine, runs the Electron build, and creates an ad-hoc-signed app and disk image in `app/release/`. The package includes the compiled Core ML model. The disk image is intended for local use on the Mac where it was built. Distribution to other Macs requires a separately signed and notarized build.

## Output and model

- The output contains the depth video. Audio, HDR inputs, and inputs with non-square pixels are unsupported.
- The native engine reads and writes video with AVFoundation, runs model predictions with Core ML, and applies temporal smoothing and a depth color palette. The desktop app sends commands and receives progress over local IPC.
- Model artifacts are fetched and checked against the [SHA-256 manifest](resources/models/model-manifest.json). Model attribution and license are in the [model notice](resources/licenses/NOTICE.md).

## License

Copyright © 2026 Depth Studio contributors. The desktop app and Swift engine are
licensed under the [GNU General Public License, version 3 only](LICENSE)
(`GPL-3.0-only`). The software comes without warranty.

If you distribute a build, provide its corresponding source under the GPL.
The Depth Anything V2 Small Core ML model is distributed under
[Apache 2.0](resources/licenses/LICENSE-Apache-2.0.txt).
