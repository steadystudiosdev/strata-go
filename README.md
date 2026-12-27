# Strata Go (Substrata iOS Client)

Strata Go is a native iPhone and iPad client (with Apple Vision Pro to follow) for the [Substrata](https://substrata.info/) metaverse. It is written from scratch in Swift, with SwiftUI for the interface and RealityKit for the 3D world. It is an independent client, not made by Glare Technologies, who make Substrata.

> **Before you build:** run `scripts/fetch-assets.sh` once after cloning. The default avatar, its animations, the trees and the motorbike sounds aren't ours to publish, so they aren't in this repository, and the build fails without them. The script downloads them from Substrata's public repositories. [THIRD_PARTY_ASSETS.md](THIRD_PARTY_ASSETS.md) says what they are and whose; read it before you ship a build of your own.

## What it does today

- Connects to a Substrata server over TLS, logs in or signs up, and keeps a saved login in the Keychain (with Face ID unlock).
- Shows the world map with parcels, the website's overhead image, and the parcels you own or can build on.
- Draws the world in 3D around you: objects with textures and lightmaps, terrain, water, trees, sky and clouds, snow and rain, and the far city as server LOD chunks.
- Other people's avatars, chat, a people list, and in-world bots marked apart from real people.
- Walking, flying, vehicles (including the bike) and the monorail.
- AR on a table or life size around you (iPhone and iPad with a camera).
- Settings for avatars, photo mode, hiding the buttons while filming the screen, and automatic heat management (baked lighting and a lower render resolution when the phone gets warm).

## Tech breakdown

| Area | Choice |
| --- | --- |
| Language | Swift 6 (strict concurrency) |
| UI | SwiftUI |
| 3D rendering | RealityKit (`RealityView`, `LowLevelMesh`, `LowLevelTexture`, `UnlitMaterial`, shader graph materials) |
| AR | RealityKit with ARKit (`SpatialTrackingSession`, plane anchors) |
| Networking | Network.framework TLS connection, Substrata binary protocol version 60, server port 7600 (default server `substrata.info`) |
| Minimum OS | iOS 18 (iPhone and iPad) and visionOS 2 (Vision Pro target, built in CI) |
| Project file | [XcodeGen](https://github.com/yonaskolb/XcodeGen): the project is defined in `project.yml`, and `SubstrataClient.xcodeproj` is generated and not committed |
| Shared code | A local Swift package, `Packages/SubstrataKit`, holds everything below the UI |
| Vendored C/C++ | zstd (decompression), meshoptimizer (mesh decoding), Basis Universal (texture transcoding), OpenEXR and libdeflate (EXR lightmaps) |
| CI | GitHub Actions, one "Build and test" job on `macos-26`: package tests, iPhone Simulator app tests, and a visionOS Simulator build. It runs on pull requests and on pushes to `main` |

How the renderer uses RealityKit, and the limits we hit along the way, is written up in [SubstrataDocs/RealityKitRendering.md](SubstrataDocs/RealityKitRendering.md).

### Targets and schemes

`project.yml` defines these targets:

- `SubstrataClient`: the iPhone and iPad app (`TARGETED_DEVICE_FAMILY = 1,2`). iPhone runs in landscape only.
- `SubstrataClientVision`: the Vision Pro app, built from the same sources.
- `SubstrataClientTests`: the app's unit tests.

And these schemes:

- `SubstrataClient`: runs the Debug build. Use it for everyday work and debugging.
- `SubstrataClient (Release)`: runs the Release build. Use it on a phone whenever you care about speed (see below).
- `SubstrataClientVision`: the Vision Pro app.

### Code layout

- `SubstrataClient/App`: app entry point and orientation lock
- `SubstrataClient/Networking`: `WorldSession`, the SwiftUI-facing wrapper around a connection and the logged-in account
- `SubstrataClient/Accounts`: saved logins (Keychain) and Face ID unlock
- `SubstrataClient/Views`: SwiftUI screens, including the 3D view (`World3DView`), AR (`ARWorldView`), map, chat and controls
- `SubstrataClient/Film`: scripted shots for promo videos (`-SubstrataFilm`), played with `scripts/film.sh`; the shots are in `scripts/film`
- `SubstrataClient/Benchmark`: the on-device benchmark mode used by `scripts/device-bench.sh`
- `SubstrataClientTests`: app tests
- `Packages/SubstrataKit`: everything below the UI, one library per layer:
  - `SubstrataProtocol`: binary reader and writer, message ids, handshake, messages, world settings, objects, materials, parcels
  - `SubstrataNet`: TLS connection, handshake, message loop and ping
  - `SubstrataWorld`: the client's copy of the world (`WorldState`), which areas to ask the server for, and vehicles
  - `SubstrataAssets`: resource download and disk cache, `.bmesh` meshes, `.basis` and KTX textures, jpg/png/gif/exr images, voxel meshes and LOD URLs
  - `SubstrataRender`: RealityKit scene building: meshes, textures, materials, sky and lighting, terrain chunks, avatars, precipitation, and `WorldRenderer`
  - `CZstd`, `CMeshopt`, `CBasisu`, `COpenEXR`: the vendored C and C++ libraries
  - `SubstrataTestFixtures`: golden fixtures written by the upstream C++ (tests only)
- `Tools/GoldenFixtures`: the small C++ tool that writes those fixtures (see its README)
- `Config/`: the bundle id, team and report address, with your own in `Local.xcconfig`
- `scripts/`: `fetch-assets.sh`, `device-bench.sh` and the Python helpers that summarise its reports and traces, and `testflight-upload.sh`
- `SubstrataDocs/`: design notes

## Run it in the iOS Simulator

This is the quickest way to see the app. You don't need an Apple ID or a phone.

1. **Install Xcode.** Get it from the Mac App Store. CI builds with the Xcode that ships on `macos-26` (Xcode 26), so that is the version to use. Open it once so it can install its extra components, and install an iOS 18 or later Simulator runtime if Xcode asks (Xcode > Settings > Components).
2. **Install the command line tools and XcodeGen.** With [Homebrew](https://brew.sh):

   ```sh
   xcode-select --install        # skip if already installed
   brew install xcodegen
   ```

3. **Clone the repository and download the art and sounds:**

   ```sh
   git clone https://github.com/steadystudiosdev/strata-go.git
   cd strata-go
   scripts/fetch-assets.sh
   ```

4. **Generate the Xcode project and open it:**

   ```sh
   xcodegen generate
   open SubstrataClient.xcodeproj
   ```

   Run `xcodegen generate` again whenever you pull changes to `project.yml` or add or remove source files. The generated project is ignored by git, so never edit it by hand: change `project.yml` instead.

5. **Pick the scheme and a Simulator.** In Xcode's toolbar choose the `SubstrataClient` scheme, then an iPhone Simulator (any iPhone on iOS 18 or later).
6. **Run** with the Play button or Cmd-R. The first build takes a few minutes, because it compiles the vendored C and C++ libraries.
7. **Log in.** The app connects to `substrata.info`. Log in with your Substrata account, or sign up from the login screen.

Things that look or behave differently in the Simulator:

- **Some visuals differ.** The Simulator's Metal allows fewer shader buffer bindings than a real device, so lightmaps are turned off there and lit scenes look flatter than on a phone. Judge the look on a real device.
- **Frame rate means nothing.** The Simulator renders on the Mac's GPU, so use a phone for any speed testing.
- **No AR.** The Simulator has no camera, so AR mode does not work there.

To run the tests from the command line, without opening Xcode:

```sh
# The protocol, assets and renderer layers, on the Mac itself (no Simulator needed)
swift test --package-path Packages/SubstrataKit

# The app tests, on a Simulator (use any iOS 18+ iPhone you have installed)
xcodebuild test -project SubstrataClient.xcodeproj -scheme SubstrataClient \
  -destination 'platform=iOS Simulator,name=iPhone 16' CODE_SIGNING_ALLOWED=NO
```

## Run it on your iPhone

You can install the app on your own iPhone (or iPad) with a free Apple ID. A paid Apple Developer account is not required.

### One-time setup

1. **Sign in to Xcode with your Apple ID.** In Xcode > Settings > Accounts, click **+**, choose Apple ID and sign in. This creates a free "Personal Team".
2. **Connect the phone with a cable** and unlock it. When the phone asks, tap **Trust This Computer**.
3. **Turn on Developer Mode on the phone.** It appears in Settings > Privacy & Security > Developer Mode once the phone has been connected to Xcode. Turn it on, let the phone restart, and confirm when it asks.
4. **Add your own settings.** Copy the example file, then put your bundle id and team in it:

   ```sh
   cp Config/Local.example.xcconfig Config/Local.xcconfig
   ```

   - `APP_BUNDLE_ID`: an id of your own, such as `com.yourname.stratago`. Apple gives each id to one team.
   - `DEVELOPMENT_TEAM`: your 10-character team id. If you don't know it, delete the line and pick your Personal Team in Xcode instead, under **Signing & Capabilities** for the `SubstrataClient` target. You'd have to pick it again after each `xcodegen generate`.
   - `REPORT_ADDRESS`: delete the line unless other people will use your build.

   Git ignores `Local.xcconfig`, so your settings stay on your Mac. Run `xcodegen generate` again if you change the project; changes to this file need only a new build.

### Install and run

1. **Pick the `SubstrataClient (Release)` scheme** and your phone as the destination in Xcode's toolbar.
   Use Release on a phone. Debug Swift runs mesh building and texture decoding many times slower, which starves the renderer and makes the world look slow and empty. Use the plain `SubstrataClient` (Debug) scheme only when you need the debugger.
2. **Run** with Cmd-R. Keep the Mac unlocked while it builds and signs: signing stalls when the Mac's screen is locked. The first time, macOS may ask to let `codesign` use the signing key from your keychain. Choose **Always Allow**.
3. **Trust the developer on the phone.** The first launch from a new team fails with "Untrusted Developer". On the phone, open Settings > General > VPN & Device Management, tap your Apple ID under Developer App, and tap **Trust**. Then run again.
4. Keep the phone unlocked while the app launches.

### Things to know

- **Free signing lasts 7 days.** With a Personal Team the app's provisioning profile expires after 7 days, and the app then won't open. Keep your Apple ID signed in under Xcode > Settings > Accounts, and run the app from Xcode again: Xcode renews the profile when it builds. If you signed out of Xcode, the build can't renew it.
- **Keep Xcode's device screen sharing off.** Viewing or sharing the phone's screen from Xcode (the Devices window's screen sharing) takes over the iPhone's camera system-wide. While it is on, the camera and AR show black in every app. Turn screen sharing off and the camera comes back, with no restart needed.
- **Allow the camera for AR.** The app asks for camera access the first time you open AR. If you said no, turn it on in Settings > SubstrataClient (the app's name on the phone).
- **Heat.** After long sessions the phone warms up and slows itself down. The app switches to baked lighting and then a lower resolution when that happens. Let the phone cool before you compare speeds.

### Benchmarks on the phone

`scripts/device-bench.sh` measures the 3D view on a cable-connected iPhone or iPad with nobody touching it. It runs `xcodegen generate`, builds the `SubstrataClient (Release)` scheme, installs it, and launches it with `-SubstrataBench YES`. In that mode the app connects, turns objects on, opens the 3D view, waits for loading to settle, measures 10 s with the camera still and 20 s orbiting, writes a JSON report and quits. The script pulls the report into `build/bench/<run id>/` and prints a summary, including the phone's thermal state.

```sh
scripts/device-bench.sh --team <your team id>     # first run; the team is remembered
scripts/device-bench.sh --profile                 # also record and summarise a Time Profiler trace
scripts/device-bench.sh --skip-build              # rerun what is installed
scripts/device-bench.sh -- -SubstrataBenchShadows NO -SubstrataBenchObjects 800
```

Your team id is the 10-character id shown next to your team in Xcode's Signing & Capabilities (or in the generated project after you have picked a team; the script reads it from there if you leave `--team` out). Arguments after `--` go to the app. The top of the script lists more of them, and `SubstrataClient/Benchmark/Benchmark.swift` has the full set (warmup, timings, camera, object budget, draw distance, shadows, sky light, flying, host). Keep the phone unlocked during a run.

## Relationship to Substrata

This client is a fresh Swift implementation. The upstream Substrata source at https://github.com/glaretechnologies/substrata (reference commit `636259d12407824a17fc760da1f88367911fa617`) and glare-core are used as the specification for the wire protocol and formats, not as code to port. The constants in `Packages/SubstrataKit/Sources/SubstrataProtocol` mirror `shared/Protocol.h` (protocol version 60, port 7600), and the golden fixtures check the bytes against the upstream C++.

Substrata is MIT licensed, copyright Glare Technologies Limited. A copy of its licence is in `THIRD_PARTY_LICENSES-substrata.txt`; keep it with any code ported from upstream. Upstream also depends on third-party code under other licences (see its `docs/licence.txt`, and the separate glare-core repository), so check those before porting any of it. The vendored zstd in `Packages/SubstrataKit/Sources/CZstd` is BSD licensed, and OpenEXR in `COpenEXR` is BSD licensed with MIT-licensed libdeflate; their licences are next to them. meshoptimizer and Basis Universal are MIT and Apache 2.0 licensed respectively, with their licences next to them.

## Licence

Our code is MIT licensed (see `LICENSE`). The upstream and vendored code keeps its own licences, described above. The files `scripts/fetch-assets.sh` downloads, and the sample models used in tests, are other people's and aren't covered by our licence: see [THIRD_PARTY_ASSETS.md](THIRD_PARTY_ASSETS.md).

## TestFlight

`scripts/testflight-upload.sh --team <id>` archives the iPhone/iPad app in Release, signs it for App Store distribution and uploads it to App Store Connect. The build number is the date and time (for example `20261207.1630`), so each upload is newer than the last; the version comes from `MARKETING_VERSION` in `project.yml`.

Before the first upload:

1. A paid Apple Developer Program membership (a free personal team can't upload). The team id is under Membership details at developer.apple.com/account.
2. Xcode signed in to that team's Apple ID (Xcode > Settings > Accounts).
3. An app record in App Store Connect (Apps > + > New App) for your bundle id (`APP_BUNDLE_ID` in `Config/Local.xcconfig`). The id is registered automatically the first time Xcode signs for the paid team; if it isn't listed yet, run the script with `--no-upload` once, then create the record.
4. The Mac unlocked while it runs (signing waits on the login keychain).
5. If other people will use the build, `REPORT_ADDRESS` in `Config/Local.xcconfig` set to an address someone reads every day. Until then the app offers Block but not Report, and the App Store asks for both.

`Info.plist` already answers export compliance (`ITSAppUsesNonExemptEncryption = NO`: only the system's TLS and SHA-256 cache names) and `SubstrataClient/Resources/PrivacyInfo.xcprivacy` lists the "required reason" APIs the app uses. Add to it when new code starts using another one.
