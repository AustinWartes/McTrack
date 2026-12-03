# McTrack 1.5.1 — HDRI corrective release

Replace the repository contents with this distribution, preserving the hidden .git directory and any personal Git configuration. Commit and push using GitHub Desktop; download the unsigned IPA from GitHub Actions and install using Sideloadly.

## HDRI changes
- Removed direct per-pixel depth projection in both reconstruction stages. Depth now proposes bounded patch-match candidates; image correlation and smooth local warps determine the result.
- Reprocess dialog offers depth-assisted alignment on/off. New captures default to depth assistance. Existing depthless captures remain supported.
- Shortest-exposure clipping takes precedence over inconsistent longer exposures; broad lighting correction is attenuated further for high radiance.
- Original source archives remain intact. No reconstruction ZIP exporter.
- Blender 1.5.0 bundled unchanged; tracking and standard exports unchanged.

## Validation
Swift syntax parsed on Linux; no iOS SDK or device runtime available. Full panorama quality and build remain unverified. Room Test 5 should be reprocessed with depth assistance off and on before a new capture. The true radiance of fully clipped sources cannot be recovered.

Future Cinema work remains deferred: manual controls, native Log feasibility, framing guides, optional depth recording, LiDAR geometry and CG preview.
