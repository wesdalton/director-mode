# Asset licenses and provenance

| Asset | Source | License | Files |
|---|---|---|---|
| Inter Regular/Medium/SemiBold/Bold | github.com/rsms/inter release v4.1 (`extras/ttf`) | SIL OFL 1.1 — `LICENSE-Inter-OFL.txt` | `Director Mode/Resources/Fonts/` |
| Lucide icons (43) | 22 from the hi-fi provenance record (`../../hifi-build/icon-provenance.json`), the rest from `lucide-static@0.555.0` | ISC — `LICENSE-lucide.txt` | `Assets.xcassets/Icons/`, manifest `lucide-icons.json` (SHA-256 per SVG) |
| Demo photographs | **Synthetic**, drawn at runtime by `Demo/DemoArt.swift` and labeled "SYNTHETIC DEMO SCENE" | n/a | none bundled |

All icons use stroke width 1.75 (per the hi-fi provenance) and template rendering. The uploaded Figma reference photos
(node 29:414) were **not** bundled: the Figma connection wasn't authenticated, and the spec (§17.3) requires
original files plus recorded usage rights. Add them to a demo asset catalog with a provenance row here once obtained.
