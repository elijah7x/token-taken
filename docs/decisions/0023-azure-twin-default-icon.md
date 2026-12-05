# ADR-0023: Azure twin default application icon

## Status

Accepted

## Date

2026-12-05

## Context

- Token Taken's default application icon should read as part of the same product family as its sibling product Tivano, whose approved Liquid Glass icon (v3.1) established the shared construction: an azure plate that is itself the liquid body, a white porcelain coin as the single centred subject, and a single upper-left key light.
- The previous default artwork (v18, a coin that had plunged into liquid) predated that family alignment.
- The `icon-v19` exploration produced six candidates: A1 azure twin (晴空同釉), A2 indigo re-key, B1 lens coin, B2 one waterline, C1 T as a water window, and C2 two glazes. Their sources and design notes stay outside the repository in the artifact root under `design-archive/icon-v19/`.
- The default bundle icon is what Finder and Launchpad always show, and it is also the Default choice behind the runtime Dock icon selector ([ADR-0019](0019-stable-application-icon.md), [ADR-0021](0021-settings-cards-app-icon-and-partial-data.md)), so this is a bundle-asset decision rather than a runtime-behaviour decision.

## Decision

- Adopt option A1 (晴空同釉, "azure twin") from the `icon-v19` exploration as the default application icon compiled into the app bundle, replacing the previous v18 artwork.
- Produce the ten `TokenTaken/Assets.xcassets/AppIcon.appiconset/` slots from the A1 source, which lives outside the repository at `design-archive/icon-v19/a1-azure-twin.html` and `design-archive/icon-v19/a1-azure-twin.md` (paths relative to the artifact root):
  - `design-archive/icon-v19/render.sh` renders the artwork with headless Chrome driving a WebGL2 fragment shader at 1024 px (`mask=1`, `ss=4`) into `out/a1-azure-twin.png` (full) and `out/a1-azure-twin-small.png` (small).
  - `design-archive/icon-v19/export-appicon.sh` exports both renders into the appiconset using `sips` downscaling plus an embedded sRGB profile.
  - The full render feeds the 1024, 512, 256, and 128 px slots; the separately tuned small render feeds the 64, 32, and 16 px slots. All ten files are RGBA with alpha and tagged sRGB, matching how the previous v18 artwork was shipped.
- Follow the family rules derived from Tivano's approved Liquid Glass icon (v3.1):
  - **Canvas and plate:** a 1024 px canvas with an 824×824 plate, corner radius 185, and a 100 px transparent margin.
  - **Luminance:** one four-stop top-to-bottom ramp that always darkens downward, with a hard floor at the bottom stop.
  - **Edge:** a wet specular rim about 3 px inside the plate edge plus a 20 px meniscus refraction band.
  - **Construction lines:** whisper-faint etched lines behind the subject, derived from the coin's own geometry, with no text labels.
  - **Subject:** white porcelain at about 0.9 frost with product-hue subsurface, a soft drop shadow offset (+5, +12), and a caustic pool beneath it.
  - **Light and composition:** a single upper-left key light, one centred subject with no lettering except the T emblem, and a coin silhouette centred near (512, 500) at 540–600 px diameter.
  - **Small sizes:** a separate small render for the 64, 32, and 16 px slots.
- A1's palette keys: glaze ramp `#77BAF5` / `#62AAF2` / `#4C97EB` / `#2F74DB`; rim cobalt `#2461CC`; subject shadow `#215EC8`; floor pool `#1D53BE`; porcelain `#FEFEFF` and `#E7F3FD`; subsurface `#77BEF4` and `#4E9DE8`.
- A1's subject: the plate itself is the water body, with no separate headspace layer. The white porcelain coin is tilted about 15 degrees with its milled edge wrapping the bottom and sits mostly submerged, with a thin waterline, four elliptical ripple rings, and ten porcelain-white beads. The T is a shallow intaglio channel filled with azure liquid glass.
- Rationale: A1 gives the closest family resemblance to Tivano's approved azure glaze. The other five candidates — A2 indigo re-key, B1 lens coin, B2 one waterline, C1 T as a water window, and C2 two glazes — were not selected and stay archived as candidates under `design-archive/icon-v19/`.
- This decision changes bundle artwork only. Explicitly unchanged:
  - Bundle-icon stability and the runtime Dock icon selector in Settings ([ADR-0019](0019-stable-application-icon.md), [ADR-0021](0021-settings-cards-app-icon-and-partial-data.md)).
  - The bundled `FieldAppIcon.icns` and `CosmosAppIcon.icns`.
  - The menu bar glyph.
  - Share-card brand imagery resolution.
  - The iOS icon, which is a separate full-bleed artwork that this change does not touch.

## Consequences

- Finder and Launchpad, and the Default choice in the runtime Dock icon selector, now show the azure A1 coin; the app reads as a member of the Tivano family on every surface that uses the bundle icon.
- The A1 source and its render and export scripts live outside the repository in the artifact root, so regenerating the icon depends on the `design-archive/icon-v19/` tooling rather than on anything in the source tree; the repository carries only the ten exported PNGs.
- The waterline is thin and the coin reads about 80 percent submerged.
- The etched construction lines sit at whisper level and are effectively invisible at Dock sizes.
- The five unselected candidates remain available in the archive as candidates.
