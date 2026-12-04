# McTrack 1.6.2 — Final
Recording wordmark vertical bracket padding reduced from 7 to 2 points per side; horizontal spacing and glow unchanged.
Shared rename tint, recording wordmark glow and bracket spacing, home accent glow and library pressed-state outlines. No engine changes.
Clean-replace repository contents, preserving .git and personal Git settings.
GitHub Actions fetches pinned OpenCV 4.10.0 iOS framework and AprilTag. No manual dependency installation intended.
Depth-assisted path ports Test E: SIFT 2200 features, ratio 0.7, depth validation 18 pixels, 16x16 Gaussian midpoint field, smoothing and continuous linear HDR blending. Production uses all accepted matches. Within brackets smoothly filtered inverse depth predicts translation. Older captures and depth-off mode retain photographic alignment and overlap gain compensation. No hard seams or direct panorama depth projection. Blender 1.5.0 unchanged.
Swift syntax and ZIP integrity checked. Native type checking, C++ framework compilation, dependency download, Xcode linking, device performance and visual parity unverified. Offline Test E is the reference, not native execution.

## UI polish
Separate libraries, shared glass controls, Teko SemiBold small-cap wordmark, portrait/landscape HDRI controls, simplified reprocessing. Stitcher remains 1.5.3. CI prepares the font and license before XcodeGen. Swift syntax and archive integrity checked; Xcode build, font download and device layout not verified locally.
