# McTrack 1.5.0 release candidate
- Shared RGB weights, exact normalization and shortest exposure fallback for all-clipped pixels.
- Optional high-confidence ARKit scene depth for reference exposure alignment and iterative panorama reprojection. Depth discontinuities and nonconvergent projections fall back to existing alignment. No separate mesh scan. Existing archives remain readable.
- Reduced broad lighting correction on high radiance pixels.
- Removed reconstruction ZIP exporter and unused duplicate HDRI library. Retained source data and solver modes.
- Standalone sun HDRI ZIP and combined take export support in Blender. Sun starts at zero energy; manually adjust yaw and strength. Existing HDR/EXR support retained.
- Future Cinema: Standard and Cinematic modes, framing guides, manual controls, native Log feasibility, depth video, LiDAR mesh, CG preview. Not implemented in this release.
Validation: Swift parser and Python compilation only; iOS SDK and Blender runtime unavailable. Depth reprojection is experimental; no captured depth dataset available for device validation. No full seam optimizer or GPU rewrite.
