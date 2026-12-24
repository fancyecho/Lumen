# Lumen · Design System

> Reference for Lumen's macOS 26 interface (T12, reworked in T30). Every colour, type size, spacing step, radius and shared component lives in [`Lumen/UI/Components/Theme.swift`](../Lumen/UI/Components/Theme.swift). Views use `Theme` tokens and the shared components below instead of raw opacities, radii or one-off layouts.

## 1. Direction: a gallery after dark

The wallpaper is the artwork; the app is the room it hangs in.

- **The room takes the artwork's colour.** The window backdrop is a blurred, brightness-normalised echo of the wallpaper on the desktop (or the one being inspected), so every page carries its tint without any part of it competing with text.
- **Chrome dissolves.** Navigation, transport and floating actions are Liquid Glass; content sits on quiet solid surfaces with hairline edges.
- **Type is quiet and wide.** Lumen's signature is the expanded display face for page and section titles and small tracked eyebrows. Wallpaper names use the standard width (see §4).
- **Colour comes from the artwork, not the chrome.** Buttons and chips are neutral: one off-white primary per area, neutral Liquid Glass for the rest, selection shown by luminance. The accent is a muted lavender, kept to switches, sliders, focus and small eyebrows. No saturated colour anywhere in the chrome.

What we take from Wallper: artwork-first layouts, generous spacing, few elements per screen, a list view for the library. What stays Lumen's: wide display type, violet, the stage/caption layout on Home, Smart pause, Studio.

## 2. Atmosphere backdrop

`AmbientBackdrop` draws `ThumbnailCache.atmosphere(for:)`:

1. Downscale the thumbnail to 240 px, Gaussian blur (σ 16), saturation ×1.4.
2. Measure average linear luminance with `CIAreaAverage` (one 1×1 render).
3. Apply an exposure gain that pulls the average to **0.022 linear (≈16 % grey)**, clamped to ×0.08…×2.2: bright art is pulled down, dark art lifted slightly.
4. Clamp every channel to **0.10 linear (≈35 % encoded)** so no hot spot can wash out text.

5. `BackdropPainter` enlarges it and adds the vignette and the two bands (black 34 % at the top under the toolbar, 38 % at the bottom under the Now Playing bar) **in floating point**, with smootherstep ramps, then rounds to 8 bits with a trace of triangular noise. Nothing may be drawn over the finished bitmap in SwiftUI: gradients this dark have only a few dozen levels, and every extra 8-bit pass brings back visible steps or a crease.

Result: white body text stays above 7:1 on any wallpaper, including pastel ones (checked against the Bloom preset).

Cost: computed once per wallpaper and cached; static bitmap, no per-frame work.

## 3. Colour

### Accent and status (`Theme`)

| Token | Value | Use |
|---|---|---|
| `accent` | `#8E85D6` dusty lavender (also the `AccentColor` asset) | Switches, sliders, focus rings. Never a button or chip fill |
| `accentInk` | `#C9C2F0` | Eyebrows and small marks on dark; selected Workshop card outline (picked playlist tiles use an off-white outline and disc instead) |
| `playing` | `rgb(0.42, 0.82, 0.62)` | Live dot, "On desktop" |
| `paused` | `rgb(0.94, 0.76, 0.42)` | Non-energy pause, warnings |
| `saving` | `rgb(0.50, 0.82, 0.58)` | Smart pause triggered, already-efficient video |
| `favorite` | `rgb(0.94, 0.47, 0.60)` | Hearts |
| `danger` | `rgb(0.93, 0.42, 0.42)` | Errors |

Status colours are softened versions of the system hues so nothing glows against the dark atmosphere.

### Text (`Theme.Ink`)

Fixed white alphas instead of `.secondary`, so hierarchy is identical over every tint and the secondary step stays readable on colour.

| Token | Alpha | Use |
|---|---|---|
| `primary` | 95 % | Titles, values, body |
| `secondary` | 68 % | Subtitles, captions, inactive chips |
| `tertiary` | 46 % | Labels in spec lists, column headers, hints |
| `quaternary` | 28 % | Placeholders, resting icons |
| `onLight` | `#141414` | Text on the off-white primary button and selected chips |

### Surfaces (`Theme.Surface`)

| Token | Value | Use |
|---|---|---|
| `canvas` | `#090A0B` | Under the atmosphere |
| `base` | white 5.5 % | Panels, tiles, row hover |
| `elevated` | white 8.5 % | Tags, nested wells |
| `hover` / `pressed` | white 12 % / 18 % | Interaction fills inside non-glass controls |
| `selected` | white 24 % | What is chosen: filters, segments, page numbers, an open panel's button. Never off-white, which is kept for the one primary action |
| `stroke` / `strokeHover` | white 8 % / 22 % | Panel hairline / hovered card |
| `divider` | white 8 % | `HairlineDivider` |
| `artworkEdge` | white 9 % | Inner edge on artwork so dark images keep a silhouette |
| `scrim` / `scrimStroke` | black 55 % / white 14 % | Badges over artwork |
| `recessed` | black 26 % | Cards on blurred art (menu bar quick settings) |

## 4. Typography (`Theme.TypeScale`)

**Two families on purpose.** The expanded display face (`Theme.display`) is for app structure — page titles, section titles, eyebrows, stats. **Wallpaper names use the standard width** (`artworkTitle`, `compactArtworkTitle`, `cardTitle`): most titles mix in Chinese or Japanese, which has no expanded cut, and wide Latin next to normal-width Han looks broken.

| Token | Spec | Use |
|---|---|---|
| `heroTitle` | Expanded Bold 40 | Home stage when nothing is playing |
| `pageTitle` | Expanded Semibold 32, tracking −0.3 | Library, Workshop, Studio, Playlists |
| `artworkTitle` | SF Bold 30, tracking −0.4 | Wallpaper name on the Home stage, detail page, Studio editor |
| `compactArtworkTitle` | SF Bold 22 | Menu bar panel |
| `panelTitle` | Expanded Semibold 20 | Empty states, sheet titles, drop overlay |
| `sectionTitle` | Expanded Semibold 17 | Section headers |
| `eyebrow` | Expanded Semibold 10.5, tracking 1.6, uppercase | Kicker above titles (`Eyebrow`) |
| `columnHeader` | SF Semibold 10.5, tracking 0.8, uppercase | List headers (`Eyebrow(isCompact: true)`) |
| `cardTitle` | SF Semibold 14 | Card and panel titles |
| `body` | SF 13.5 | Descriptions |
| `bodyMedium` | SF Medium 13 | Chips, buttons, status lines |
| `caption` | SF 12 | Subtitles, metadata |
| `label` | SF Medium 11.5 | Pills, tags, small captions |
| `micro` | SF Bold 10.5 | Badges on artwork |

Numbers (resolutions, durations, sizes, counts, rates) always use `.monospacedDigit()`.

## 5. Space and layout

4/8 pt grid: `xxs 4 · xs 8 · snug 10 (picture to caption, badge insets) · sm 12 · md 16 · lg 20 · xl 24 · xxl 32`, plus `page 40` (side margin) and `section 48` (between major sections).

| Constraint | Value |
|---|---|
| Gallery pages max width | 1560 |
| Detail page max width | 1180 |
| Inspector column (detail, Studio) | 320 |
| Shelf card width | 300 |
| Minimum window | 1020 × 680 |

`Theme.Layout.inset(for:)` returns the side inset that keeps content inside the max width; Home's shelves use it as `contentMargins` so rows start on the page margin and scroll out to the window edge.

Grids: adaptive 280–440 pt columns, 24 pt gutters, 32 pt row spacing.

## 6. Radii

`xs 6 · sm 10 · md 12 · lg 14 (gallery cards) · xl 20 (panels) · xxl 24 (hero frames, stage, empty states)`. Nested shapes are concentric: inner = outer − padding. The Now Playing thumbnail is a capsule so its curve follows the bar.

## 7. Buttons

System `.glass` / `.glassProminent` buttons take the environment `.tint`, which turned every secondary action into a saturated violet pill. Content buttons therefore use Lumen's own styles (`LumenButtonStyle`, `ChromeLabel` in `Theme.swift`); only toolbar items keep the system glass.

| Style | Look | Use |
|---|---|---|
| `.lumenPrimary` | Off-white capsule (white 90 %, 100 % on hover), near-black text, soft shadow | The single most important action of an area: Set as Wallpaper, Customize, Download from Steam, New Playlist |
| `.lumenSecondary` | Neutral Liquid Glass capsule, white text, light wash on hover | Everything else |
| `.lumenIcon` | Neutral glass circle | Favourite, pause, refresh, more |
| `ChromeLabel { … }` | The same visual for `Menu` labels (with `.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)`) | Sort, category, interval, "more" menus — so menus and buttons in one row match |

Heights follow `controlSize`: small 24, regular 28, large 34. A row of controls uses one size; page action rows use `.large`. With several displays, Set as Wallpaper is the primary button plus a small glass display-picker menu beside it.

## 8. Components

| Component | What it is |
|---|---|
| `Eyebrow` | Tracked uppercase kicker; `isCompact` for table headers |
| `PageHeader` | Eyebrow + page title + subtitle + trailing accessory |
| `SectionTitle`, `SectionLink` | Section header; quiet "See all ›" link |
| `LumenPanel` | The one container for settings-like content: `IconWell`, title, optional subtitle and accessory, content. Used by Position & Zoom, Customize, About |
| `InfoRow`, `HairlineDivider` | Label/value spec rows and separators (About panel) |
| `FilterChip` | 28 pt tall. `.standard`: translucent capsule, selected = `Surface.selected`. `.quiet`: text-only until selected (white 18 %), for secondary rows (categories, displays) |
| `IconWell` | Neutral by default (white glyph on white 8 %); tinted only to report a state (Smart pause triggered → green) |
| `ThumbnailView` | Every still of a wallpaper. `crop: .subject` (default) keeps the subject in view in any frame shape (`ArtworkFocus`: face, else attention saliency); `crop: .desktop` places it like the desktop, with the wallpaper's position and zoom, for the Home stage and behind live previews |
| Toast | Glass capsule at the top. Anything that changes the desktop or deletes a wallpaper carries an **Undo** button and stays 8 s; plain messages stay 2.8 s |
| `artworkFrame()` | Clip + edge hairline + grounded shadow + 1.02× hover lift for every artwork card; optional highlight (on desktop, selected Workshop card, picked playlist tile) |
| `ArtBadge`, `DisplayStatusPill`, `StatusDot` | High-contrast labels over artwork |
| `EmptyStatePanel` | Icon well, title, message, optional action in a dashed drop zone |
| `WallpaperDescriptor` | One place that words a wallpaper: kind, subtitle ("Scene · Anime"), spec line, resolution, length, size, source |

## 9. Page patterns

- **Home — the stage.** The focused display's wallpaper framed like a print (16:10, radius 24, live preview on hover after 350 ms; the picture is placed as on the desktop) with a caption column bottom-aligned beside it, laid out like a wall label: the greeting at the picture's top edge; title, subtitle, status and actions (Customize · Surprise Me · look · pause · more) and the display switcher at its foot. The stage is the Now Playing bar at full size, so that bar only appears once the stage has scrolled away. Below: Recently added, Favorites (every picture appears once on the page) and Rendered live shelves, and Smart pause: exactly four equal tiles (icon + switch on top, rule and live status below, fixed 112 pt height, single-line text) so the row always lines up.
- **Library.** Header, type chips (`.standard`), sort menu, grid/list switch (`@AppStorage("libraryLayout")`, a glass capsule with an off-white selected segment), category chips (`.quiet`); every control in the row is 28 pt. The list shows #, artwork, title + source, type, category, resolution, length, size, favourite; Title, Length and Size headers sort (click again for newest first).
- **Detail.** Live preview spanning the content column so its edges align with everything below; height follows the window (cinematic crop on short windows, never taller than 16:9) so actions stay above the fold; the artwork's glow behind it; eyebrow (kind · category), editable title with the pencil right after the text, spec line, glass action group and display status. Already on every display, the primary button gives way to a quiet "In Use" (except while a playlist rotates: setting it then keeps it). The status pill says what the Now Playing bar says: green only while really playing, otherwise the display and the pause reason. Below: adjustments (Position & Zoom, Customize) on the left, About and Optimization in a 320 pt column on the right; About takes the full width when nothing is adjustable (web pages).
- **Studio editor.** Unsaved edits are kept as a draft when you leave, across launches; "Edited · Revert" sits at the end of the eyebrow row, whose height never changes. Preview left with a "More to try" strip of the other shaders under it (code editor replaces it when open); inspector panels right.
- **Now Playing bar.** Glass capsule: pill thumbnail, title, status, then previous/pause/next, Surprise Me, sound, speed. Hidden on the Workshop tab, where the pager and the preview panel run to the bottom edge.
- **Playlists.** Header, then — while a rotation runs — a stage like Home's: the wallpaper on screen (16:10, radius 24, title over a bottom gradient, "Rotating now" badge) beside a caption column that reaches the page's right edge: eyebrow, playlist name, summary, a 4 pt bar filling towards the next change, previous / next / Stop, and an Up Next strip (four fixed slots, click to show one now). Below, "All Playlists": each playlist is a **deck** — its first wallpaper as a 16:10 front card with the next two peeking above it (scaled 94 % / 88 %, darkened, fanning out on hover; blank prints when there are fewer). Every deck reserves the same 20 pt headroom, so front cards and the dashed "+" tile share one top edge. Play/Stop appears on hover; the context menu has Start, Edit and Delete.
- **Playlist editor.** Album-style header: a 300 pt deck, then eyebrow, editable name, summary and one row of controls (Start Rotation or Stop, interval menu, Shuffle switch, delete at the far right), plus the next-change bar while it rotates. "In This Rotation" is a track list in fixed columns (#, artwork, title + kind, resolution, length, remove on hover, drag handle); drag a row onto another to reorder, or use Move Up / Move Down / Remove in its context menu. The wallpaper on screen shows a green dot instead of its number. "Add from Library" below is the whole library; picked tiles carry an off-white numbered disc.
- **Workshop.** Two modes in a `GlassSegmentedControl`: *Steam Workshop* (default) and *On This Mac*.
  - *Steam Workshop* browses the live Workshop in Lumen's layout. The first pictures start 250 pt from the top: eyebrow and title share a line with the mode switch and account; one row holds type chips, the sort menu (Trending with a period from Today to All Time, Top Rated, Most Subscribed, Newest, Recently Updated; "Best Match" while searching), a Filters menu (resolution, features, content rating — Everyone by default, Mature never shown) with a count badge, refresh and the preview-sidebar toggle; the next holds all 25 genres as quiet chips, fading out before the compact pager. Search is the toolbar's field, whose prompt says what it searches.
  - Results come **a page at a time** (30 per page, Steam caps browsing at 1000 pages): a compact ‹ 3 / 1000 › at the end of the genre row and a full pager below (first, last, two either side of the current page, a "Go to" field). A new page scrolls back to the top; recently viewed pages are cached so going back is instant.
  - Cards show the first frame and play the animated preview on hover (350 ms), with a white Download pill on hover and a status badge (Queued / % / Adding… / In Library) top-right.
  - **Preview sidebar** (on by default, `@AppStorage("workshopInspector")`): a 340 pt Liquid Glass panel floating at the right edge, independent of the grid's scrolling. It is inset 20 pt on the top, right and bottom; the top is the page header's top edge, and the grid's bottom padding is the same 20 pt so the pager meets the panel's bottom edge. It opens on the first result, never empty. A click or the arrow keys select a card (accent outline) and show it there: the preview whole over a blurred fill of itself, title, stars and votes, subscribers / favorited / size / resolution / updated, a full-width Download (or progress / Open) with View on Steam, tags and description. With the sidebar hidden, a click opens the same details in a sheet.
  - **Downloads in the toolbar**: a progress ring with the running count (a green check when all are done) appears while on the Workshop tab, and anywhere while something is still downloading; it opens a popover list with thumbnails, progress, Show, Clear Finished and the account sheet.
  - *On This Mac* is the earlier view of projects already downloaded: kind in the caption, "In Library" badge, Add / Open on hover.
- **Menu bar panel.** Forced dark (`.environment(\.colorScheme, .dark)`; the menu bar window otherwise follows the system appearance). 300 × 540: the artwork fills the whole panel and its lower half melts into the artwork's atmosphere (masked gradient), so text sits on calm colour. Top: wordmark + version, two glass icon buttons. Bottom: category eyebrow, title (two lines), spec line, transport (64 pt off-white pause disc between plain heart and shuffle/next icons), then a footer with the display chip (a menu only when several displays are connected) and a small glass "Open Lumen ↗". No settings in the panel — they live in the app.

## 10. Liquid Glass rules

- Glass for floating controls: toolbar, Now Playing bar, toasts, actions over artwork and page action rows (`.lumenSecondary` / `.lumenIcon` draw neutral `glassEffect(.regular)` themselves).
- No glass for content: cards, panels, tiles, chips, badges use solid `Surface` fills.
- No glass on glass: controls inside the Now Playing bar use `BarIconButtonStyle`.
- Over bright artwork, badges use `scrim` + `scrimStroke` with white text.

## 11. Motion and energy

- Micro-interactions `.snappy(0.22)` / `.easeOut(0.14)`; page switches `.smooth(0.24)`; backdrop cross-fade 0.65 s.
- Reduce Motion removes lifts, offsets and pulsing; only opacity changes remain.
- Live content never appears as a black box: it starts transparent over the wallpaper's still and fades in (0.35 s) with its first frame.
- A tab's page stays alive, invisible, under an open detail page, so Back returns to the same scroll position, filters and sort. Anything that moves or decodes checks `\.isPageCovered` and stops.
- Nothing animates continuously. Atmosphere, glow and thumbnails are cached static bitmaps decoded off the main thread. Live previews start only on hover (350 ms delay) or on the detail page, and stop when the view goes away.

### Signature moments

- **Card to page.** `ArtworkFlight`: the picture itself grows from where it was clicked (card, list row, stage, Now Playing pill) into the detail page's preview while the pages cross-fade, and flies back on Back. The two places stay empty while it travels. Interruptible; Reduce Motion falls back to the cross-fade.
- **Setting a wallpaper.** `Showcase.unveil`: the picture fills the whole screen, plays for 2.4 s (3.2 s for scenes and pages) and fades back to the window. Only from the window, only on its own display and Space; off in Settings › Playback.
- **Trying one on.** Space, or the eye button, shows a wallpaper full screen without setting it: tap to keep it up, hold for a look. It returns to where it came from. Switching to another app or Space puts it away at once: it sits above every app.
- **Pausing.** `MotionEase`: shaders and scenes glide to a stop and pick up speed over 0.7 s; videos step their rate over 0.3–0.5 s with the sound fading. Only for pauses somebody is watching (by hand, battery, Low Power, heat), never for lock, sleep or covered desktops.
- **Turning live.** A hovered card starts on the very frame its still shows: videos seek to it, scenes loop from their cover, shaders start their clock at `coverTime`.

### Keyboard

`onPageKey` hands arrows, Return, ⌘Return, Space and Escape to the page in front unless text is being edited. Library: arrows choose (accent outline, preview plays), Return opens, ⌘Return sets, Space looks. Workshop: arrows walk the results. Everywhere: Escape and ⌘[ go back, ⌘1–5 switch pages.

## 12. Localisation and resilience

- Display English (page titles, section titles, eyebrows, stats labels) stays English with `Text(verbatim:)`. Everything operational — buttons, menus, statuses, table headers, About labels — is localised (zh-Hans in `Localizable.xcstrings`).
- Filter rows scroll horizontally; titles truncate on one line in cards and rows; the detail title truncates but stays editable in full.
- Bottom padding on every scroll view clears the Now Playing bar (the bar is a `safeAreaBar`, so pages without it simply get the space back).
- The toolbar's section picker is `.fixedSize()`: its glass shell hugs the segments, with no empty margin at either end.
- **Toolbar.** Navigation on the leading edge: Back (a 36 pt glass circle of its own, dimmed rather than removed on top-level pages so the tabs never shift) and the section tabs. Everything else is one group on the trailing edge: Lumen's own 230 pt search field, Add Wallpaper, the downloads ring while it applies, then display and settings in the corner. Each control is its own glass shape with a gap around it, so none melt together. The system search item isn't used because it always claims its own region at the far right, which stranded the action buttons mid-bar. ⌘F focuses the search field and Escape clears it.
- Clicking anywhere outside the toolbar search field ends editing there (`SearchFieldFocus`), as in Safari and Finder.
- Captions sit flush with the artwork edge (no extra inset); rows of controls share one height; tiles have fixed heights so wrapping can't break a row.
- While a page is scrolled, two soft pools of shade sit behind the toolbar's control groups (`ToolbarShade`), so the window buttons and tabs stay readable over bright pictures without a band across the top.
- Content scrolls under the transparent toolbar without an edge effect (`.scrollEdgeEffectHidden(true, for: .top)`): on macOS 27 the system effect draws a solid band with a hairline across the top even at rest, which cut the room's colour off behind the buttons.
- The Workshop grid shows no scroller while the preview panel is open (it sat in the gutter between the two); the pager is the way through the results.

## 13. App icon and menu bar glyph

- **App icon** (`Lumen/Resources/AppIcon.icon`, an Icon Composer document): the icon is itself a wallpaper, edge to edge with no frame. A muted indigo sky that warms to a faint rose only at the horizon, and a sun rising behind three lavender dunes. The dunes are separate Liquid Glass layers so each crest catches the system highlight; the sky stays flat so the glass reads against it. The palette is the accent family (`#8E85D6` dunes, warm peach sun), muted like the chrome. Clear and tinted appearances come from the system.
- **Menu bar** (`MenuBarIcon`, `MenuBarIconPlaying`): the icon reduced to a mark, an 18 pt template glyph. The sun is a disc cut by two dune-shaped gaps; no rays, so it never reads as weather. While anything plays the whole disc is lit; when idle only the dunes stay solid under an open 1.5 pt ring, as if the sun went out.
- Both are drawn by `Tools/make-icon.py`; edit the script, not the generated files.

## 14. Known limits

- Large surfaces (Home stage, rotation stage, menu bar panel) use `ThumbnailView(resolution: .poster)`: up to 2560 px, taken from the video file (`poster.jpg` beside it) or rendered from the shader at 1920 × 1080, so the still is as sharp as the live preview. Cards keep 960 px thumbnails; a video thumbnail smaller than 640 px (an old Workshop preview) is rebuilt from the video once.
- Scenes draw their own cover (`CoverStore`, `SceneCoverRenderer`): a still that covers 1920 × 1080 and a 5 s silent loop starting on that frame, rendered offscreen once when the wallpaper is first looked at and again when its files or options change. Hovering a card plays the loop. Until it exists, and for web pages, the project's preview (usually a 160–960 px square) stands in, cropped around its subject.
