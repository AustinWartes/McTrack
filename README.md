# McTrack 1.5.2 — Advanced stitching candidate

Replace repository contents, preserving .git and personal Git configuration. Build using the existing GitHub Actions workflow and install the unsigned IPA with Sideloadly.

## HDRI
- Coarse spherical source-label optimization penalizes seams through conflicting image content and strong edges.
- Narrow interpolated seam transitions retain coherent source regions.
- Multiscale luminance balancing preserves RGB ratios and attenuates corrections to bright sources. Not a full per-source Laplacian pyramid compositor.
- Existing exposure merging, depth-assisted alignment toggle, original archives and gap filling retained.
- Blender 1.5.0 and tracking unchanged. Superseded panorama blending removed.

## Validation
Swift syntax parsing and standalone seam module type checking passed on Linux. Synthetic seam coverage, periodic interpolation, color-ratio and highlight preservation tests passed. Full Xcode build, actual panorama quality and runtime memory use remain unverified. Room Test 5 raw capture data was not available for offline comparison.
