# Design system

Defined in [`theme.dart`](../flutter_app/lib/theme.dart). Dark is the default, and light has its own colors, not inverted ones.

| Role | Dark | Used for |
|---|---|---|
| Page | `#101418` | Background |
| Card | `#1B2229` | Panels |
| Raised | `#242D35` | Selected items, tooltips |
| Primary | `#267A65` | Filled buttons |
| Accent | `#FFB800` | Energy flow, simulated-data label |
| Good, warning, critical | `#34D399`, `#F59E0B`, `#EF4444` | Status only, never decoration |
| Satellite | `#22C3DC` | Anything carried by, or about, a satellite |
| Text, secondary text | `#F8FAFC`, `#94A3B8` | |

## Rules

- **Status is never color alone.** It always has an icon and a word.
- **Critical text uses `#F87171`.** `#EF4444` reaches only 4.27:1 on a card, below the 4.5:1 that WCAG AA asks for.
- **Blue is expected and orange is measured**, on every chart of a reading against its model.
- **Links are told apart by their row and name.** Color only separates satellite (cyan) from ground links (blue).
- **One vertical axis per chart.** Readings with different units get their own chart on a shared timeline.
- **Every number says where it comes from.** A chip marks simulated and real data.
- **Motion explains a change.** All of it stops when the system asks for reduced motion.
- **The 3D truck is never the only way in.** Every part also has a button.

## Layout

| Width | Navigation | Copilot |
|---|---|---|
| Under 800 px | Bottom bar with four pages and More | Sheet from the bottom |
| 800 to 1239 px | Sidebar, which can collapse from 1000 px | Sheet |
| 1240 px and up | Sidebar, which can collapse | Panel beside the page, which can close |

Spacing is mostly in steps of 4 and 8 px. Cards have 14 px corners.
