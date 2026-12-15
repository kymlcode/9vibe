# Android design parity with the iPhone app

Phase 1 of making the Android app look exactly like the iPhone app (owner request, 2026-12-15): the name, the logos and the shared design system. Phase 2 goes screen by screen with the checklist in section 5.

The product is called **TAO** (`CFBundleDisplayName` in `ios/App/project.yml`). Internal ids stay: the package `cc.ninevibe.android`, the `ninevibe://` scheme, file and class names (`Theme.NineVibe`, `HubColors`, ...).

## 1. What phase 1 changed

- **Name.** `app_name` is `TAO` (not translatable, so every language and the launcher show it). Every user-visible Android string that said "9Vibe" now says "TAO" (`res/values*/strings.xml`, `assets/licenses/NOTICE.txt`). `shared/tools/gen-android-strings.mjs` no longer swaps "TAO" for "9Vibe": the catalog's brand is used as it is, so a run reproduces the files (`--check` is clean). The generator's header and `docs/android-app.md` said "iOS TAO read as 9Vibe"; that was the earlier stage's choice and is gone.
- **Launcher icon.** Adaptive icon from `docs/brand/tao-brand-assets-kit/01_app_icons`: `ic_launcher_foreground` (mark and TAO wordmark, from `android-adaptive-foreground.svg`), `ic_launcher_background` (the kit's gradient `#14151B` to `#0B0C10`), `ic_launcher_monochrome` (the same shapes in one colour, for Android 13 themed icons); `ic_launcher` and `ic_launcher_round` share them (`mipmap-anydpi-v26`; min SDK is 26, so there is no legacy PNG set). The foreground keeps the kit's own 0.76 scale: the artwork sits inside the 72 dp visible circle of the 108 dp icon (the wordmark's bottom corners come closest to its edge, 331 of 341 units on the kit's 1024 grid).
- **In-app logos.** `tao_mark_*`, `tao_horizontal_*`, `tao_vertical_*` (`_light_bg`, `_dark_bg`) are VectorDrawables made from the very SVG files of the iPhone's `Tao*.imageset` (`node shared/tools/gen-android-logos.mjs`, `--check` for drift). Composables: `TaoMark`, `TaoHorizontal`, `TaoVertical` (`design/Brand.kt`), picking light or dark by the look the logo sits on, like `theme.isLight ? "TaoVerticalLightBg" : ...`. Placed where the iPhone places them: hub top bar (horizontal, 22), welcome page top bar (horizontal, 30), account card signed out (horizontal, 24), About (vertical, 64), install-guide card (mark, 28), pairing screen (vertical, 80). `HeroLogos.png` (login animation) was already `res/drawable-nodpi/hero_logos.png`.
- **Launch screen.** The iPhone's launch screen is the colour `LaunchBackground` only (`UILaunchScreen: UIColorName`): `#FAF9F5` light, `#141413` dark. Android: `launch_background` in `values` and `values-night`, used as the window background (Android 8 to 11) and as the system splash screen's background on Android 12 and later with an empty icon (`values-v31/themes.xml`, `splash_empty.xml`), so there is no logo flash, as on the iPhone. No `core-splashscreen` library was added: the theme attributes do the same without a new dependency. Once the app draws, `VibeTheme` sets the window background to the app theme's own background.
- **Notification icon.** `ic_notification` is the mark of the tray kit (`tao-tray-mono-white.svg`) filled to the 24 dp glyph box; the alert colour is the brand purple `#A15FFC`.
- **Design system layer** (`app/src/main/kotlin/cc/ninevibe/android/design`, sections 2 to 4) and its theme wiring (`ui/Theme.kt`): Inter as the app font through `MaterialTheme.typography`, the iPhone's text styles, the Material shape slots at the iPhone's radii, and `ContinuousShape` (the iPhone's `style: .continuous` corner) in place of every `RoundedCornerShape(N.dp)` of the app (196 uses in 32 files, by script).
- **Tests.** `design/ContinuousCornerTest` (the corner geometry joins up, stays in the box, shrinks to fit) and `design/DesignTokensTest` (reads the iPhone's source: launch colours, radii used five times or more are tokens, no bundled font on the iPhone, every `systemName:` / `systemImage:` literal has an Android icon).

## 2. Tokens

The iPhone has no token file: its numbers are inline in the views. These were counted over `ios/App/Sources` on 2026-12-15 and put in `design/Tokens.kt` and `design/Typography.kt`; the counts say which are the real ones.

### 2.1 Colours

Already in `look/ThemeCatalog.kt` (generated from `TerminalSettings.swift`, parity-tested by `ThemeCatalogParityTest`): the 18 terminal themes with their 16 ANSI colours, the app's night and day palettes (`AppTheme.Night`: background `#0A0A0D`, surface `#111116`, elevated `#1A1A22`, border `#2C2C36`, foreground `#F2F2F7`, muted `#8E8E98`, accent `#3B82F6`; `Day`: `#F4F4F7`, `#EAEAEF`, `#FFFFFF`, `#D5D5DC`, `#1C1C1E`, `#6E6E73`, `#007AFF`) and the six presets (T3 Code, T3 Chat, Grove, Ocean, Ember, Iris), each with its light and dark look. `ui/HubTheme.kt` (`HubColors`, read as `Hub.colors`) hands them to the screens, and `VibeTheme` maps them to the Material colour scheme.

Added in `design/Tokens.kt`:
- `VibeSystemColors`: what SwiftUI's `.red .orange .yellow .green .cyan .blue .purple .pink .gray` resolve to in the light and dark look (`#FF3B30`/`#FF453A`, `#FF9500`/`#FF9F0A`, `#FFCC00`/`#FFD60A`, `#34C759`/`#30D158`, `#32ADE6`/`#64D2FF`, `#007AFF`/`#0A84FF`, `#AF52DE`/`#BF5AF2`, `#FF2D55`/`#FF375F`, `#8E8E93`). Counts in the iPhone source: white 144, black 81, secondary 57, orange 34, green 33, red 16, primary 11, purple 7, cyan 5.
- `VibeBrand`: the mark's purple (`#A15FFC` on dark, `#8B46F6` on light), the ink `#14151B`, the launch colours, the welcome page's spark `#D97757`, destructive `#FF3B30`.
- `VibeAlpha`: the alphas the iPhone puts on palette colours: card border 0.55 light / 0.72 dark (12 uses), separator 0.5 / 0.45, accent tint 0.12 to 0.14, subtle foreground 0.06, pressed row 0.05 black or 0.06 white.
- The welcome page palette (`WelcomeAuthPalette`) is `account/AccountParts.kt` `WelcomePalette`; the legacy sign-in sheet's `T3MobileAuthPalette` is not ported (the legacy sheet is not part of the Android app).

### 2.2 Typography

The iPhone app bundles **no font**: it uses SF Pro (text) and SF Mono (`.monospaced`, 52 uses; `.rounded` 2), through SwiftUI's text styles (`.caption` 86, `.subheadline` 43, `.caption2` 36, `.footnote` 29, `.body` 11, `.title2` 10, `.headline` 10) and explicit sizes `.font(.system(size:weight:))` (most used: 11, 13, 15, 16, 12, 11.5, 14, 13.5, 10.5, 10; weights `.semibold` and `.medium`). SF fonts are Apple-licensed and are not bundled.

Android uses **Inter 4.1** (variable, SIL OFL 1.1, `res/font/inter_variable.ttf`, 0.9 MB, licence in `NOTICE.txt` and `legal.md`): the open typeface drawn closest to SF Pro, with the weights 400, 500, 600 and 700 from one file. Monospace: the system's monospace font (Roboto Mono or Droid Sans Mono; SF Mono is Apple-licensed). Scripts Inter lacks fall back to the system font, as SF does on the iPhone. `VibeType` holds SwiftUI's styles at the default Dynamic Type size (large title 34/41, title 28/34, title2 22/28, title3 20/25, headline 17/22 semibold, body 17/22, callout 16/21, subheadline 15/20, footnote 13/18, caption 12/16, caption2 11/13), `VibeType.system(size, weight, mono)` for the explicit sizes, and `material()` assigns them to Material's slots so default text is the iPhone's body. Sizes are sp, so the Android font scale plays the part of Dynamic Type.

Differences that stay: Inter's glyph shapes and widths are not SF's (lines wrap at slightly different places), and SF's size-dependent tracking is not applied (Inter has its own spacing). Line spacing: the iPhone uses `.lineSpacing(2)` in 8 places (3 in 3), set per text.

### 2.3 Corner radii

`cornerRadius:` values by use: 10 (51), 8 (41), 24 (31), 14 (30), 7 (26), 12 (23), 6 (22), 16 (22), 22 (19), 9 (14), 11 (12), 3 (11), 4 (7), 20 (7), 5 (6), 2 (4); rare: 15, 1.5, 2.5, 11.5, 1.2. 324 of the rounded rectangles are `style: .continuous` (the iOS smooth corner). `VibeRadius` has them all (`r2` to `r24`, and the roles: chip 6, icon tile 7, control 8, field 10, row 12, tile 14, card 16, panel 20, hero 22, group 24 = the grouped settings card and big cards). `ContinuousShape(radius)` draws the continuous corner (60 percent smoothing, the figure that matches iOS; a radius that reaches half the short side is the plain pill or circle). Material's `Shapes` slots take the same radii as plain arcs (a bottom sheet takes its top corners only from an arc-based shape).

### 2.4 Spacing, sizes, lines

Stack spacing, by use: 8 (105), 6 (91), 0 (78), 10 (58), 4 (43), 12 (39), 3 (36), 2 (35), 5 (34), 14 (25), 16, 7, 9. Paddings: horizontal 12 (43), 8 (39), 14 (36), 10 (29), 16 (27), 20 (19), 6, 7; vertical 6 (25), 4 (22), 8 and 5 (19), 3 (16), 12 (13); all round 16 (17), 14, 18, 12, 10. `VibeSpace` has `s1` to `s24` and `screen` = 16. Control heights the iPhone uses: 46 (12), 44 (7), 52 (6), 40 (6), 50 (5), the 54 dp code boxes, 28/30/32/36 dp icon tiles and avatars. Line widths: 0.8 (56), 1 (42), 0.6 (29), 0.7 (27), 0.9 (10), 1.4 (3); `VibeStroke`: hairline 0.5 (dividers), thin 0.8, normal 1, active 1.5.

### 2.5 Shadows

22 distinct `.shadow` calls; the ones that repeat are in `VibeShadows`: card (day 3.5 percent black, none at night, blur 14, y 4; 13 uses), card soft (12, y 3), raised (8 percent, 10, y 4), floating (day 5 / night 28 percent, 22, y 10), popover (14 / 45 percent, 14, y 5), overlay, small, key cap (0.5, y 1). `Modifier.vibeShadow(spec, isLight, shape)` draws them as a blurred, offset copy of the shape (the iPhone's blur radius converted to Android's). Android 8.0 and 8.1 cannot draw this under non-text content in hardware: there the system elevation shadow stands in.

### 2.6 Materials and blur

The iPhone uses `.ultraThinMaterial` (3 places), `.thinMaterial` (6, mostly the pills on the remote desktop and in the workspace) and `.regularMaterial` (2, the desktop's panels), plus one `.blur(radius: 2.6)` (the theme gallery's orbs). `VibeMaterial` is the tint of each as a translucent fill. Compose has no backdrop blur, so what is behind shows through sharp: this cannot match (section 6).

### 2.7 Motion

Springs: `.spring(response: 0.30, dampingFraction: 0.88)` (8 uses with .86), 0.28/0.86, 0.34/0.88, the welcome pill's 0.20/0.78 and the dock tab's 0.25/0.54; eased: 0.16 s (8), 0.20 s (7), 0.18, 0.32, 0.45. `VibeMotion.spring(response, dampingFraction)` converts a SwiftUI spring to Compose's (stiffness (2π / response) squared); pressed pill: scale 0.98 and opacity 0.90, pressed dock tab: scale 0.88.

### 2.8 Sheets and navigation

Sheets: `presentationDragIndicator(.visible)` (10), detents large (4), medium and large (3), medium (1), `.height(260)`, `.fraction(0.64)`. Android: `ModalBottomSheet` with the drag handle, `skipPartiallyExpanded` for large, partial for medium; `VibeMenuSheet` (`ui/MenuSheet.kt`) is the one menu shape for the hub, the canvas and blocks. Navigation: `NavigationStack` with inline titles (13), `toolbarBackground` in the surface or the background colour, `scrollContentBackground(.hidden)` (12: lists on the app's own background). Android has no navigation bar widget; the back arrow and the title are drawn in a top bar of the screen (phase 2 checks the heights per screen). Back gesture, share sheet, keyboard and permission prompts stay the system's.

## 3. Logos and launch

See section 1. Sources: the six `Tao*.imageset` SVGs of the iPhone (identical to `02_in_app_ui` of the brand kit, where the kit also has 512 px and 1200 by 360 PNGs), `01_app_icons/android-adaptive-*.svg`, `04_windows_tray_and_ico/tao-tray-mono-white.svg`. The Play Store icon (512 px) is `app-icon-rounded-512.png` of the kit when the listing is made. Regenerate the vectors with `node shared/tools/gen-android-logos.mjs`.

## 4. SF Symbols to Android icons

SF Symbols are Apple-licensed and are not bundled. 178 symbols are named by the iPhone source (found by matching every string literal against the system's SF Symbols name list on 2026-12-15; the literal `systemName:`/`systemImage:` ones are also tested). Each maps to a Material icon (Apache-2.0, `material-icons-extended`, outlined for the plain symbol and filled for `.fill`) or to a drawing of our own (`design/CustomIcons.kt`). Ask by name: `VibeIcons.sf("folder.badge.plus")`. Quality: **exact** the same idea and shape, **close** the same idea with a different drawing, **approx** the nearest idea (a part of the symbol is missing), **custom** drawn here. 107 exact, 33 close, 20 approx, 18 custom.

Not icons (string literals that are also SF names): `a` (a key cap letter, not an icon), `left` (key label), `right` (key label), `clear` (key label), `space` (key label), `escape` (key label), `k` (key label), `pi` (key label), `swift` (Swift's logo is a brand glyph (an agent icon); see AgentIcons.kt), `fan` (found as a word, not drawn as a symbol), `environments` (found as a word, not drawn as a symbol).

| SF Symbol | Uses | Android | Match | Note |
|---|---|---|---|---|
| `xmark` | 28 | `Icons.Outlined.Close` | exact |  |
| `terminal` | 27 | `Icons.Outlined.Terminal` | close | SF terminal is a prompt in a rounded square; Material's is the same idea |
| `folder` | 21 | `Icons.Outlined.Folder` | exact |  |
| `desktopcomputer` | 20 | `Icons.Outlined.DesktopMac` | close | an all-in-one computer |
| `chevron.down` | 16 | `Icons.Outlined.ExpandMore` | exact |  |
| `checkmark` | 16 | `Icons.Outlined.Check` | exact |  |
| `chevron.right` | 14 | `Icons.Outlined.ChevronRight` | exact |  |
| `display` | 14 | `Icons.Outlined.Monitor` | close | a monitor on a stand |
| `arrow.clockwise` | 13 | `Icons.Outlined.Refresh` | exact |  |
| `plus` | 12 | `Icons.Outlined.Add` | exact |  |
| `arrow.triangle.branch` | 12 | `Icons.Outlined.CallSplit` | approx | a branching arrow; no triangle head |
| `checkmark.circle.fill` | 11 | `Icons.Filled.CheckCircle` | exact |  |
| `magnifyingglass` | 11 | `Icons.Outlined.Search` | exact |  |
| `doc.on.doc` | 11 | `Icons.Outlined.ContentCopy` | exact |  |
| `pencil` | 11 | `Icons.Outlined.Edit` | exact |  |
| `trash` | 11 | `Icons.Outlined.Delete` | exact |  |
| `arrow.up` | 10 | `Icons.Outlined.ArrowUpward` | exact |  |
| `lock.shield` | 9 | `Icons.Outlined.Security` | approx | a shield with a keyhole |
| `clock.arrow.circlepath` | 8 | `Icons.Outlined.History` | exact |  |
| `doc.text` | 8 | `Icons.Outlined.Description` | exact |  |
| `arrow.down` | 7 | `Icons.Outlined.ArrowDownward` | exact |  |
| `arrow.right` | 7 | `Icons.Outlined.ArrowForward` | exact |  |
| `xmark.circle.fill` | 7 | `Icons.Filled.Cancel` | exact |  |
| `exclamationmark.triangle.fill` | 7 | `Icons.Filled.Warning` | exact |  |
| `photo` | 7 | `Icons.Outlined.Image` | close |  |
| `sparkles` | 7 | `Icons.Outlined.AutoAwesome` | exact |  |
| `info.circle` | 7 | `Icons.Outlined.Info` | exact |  |
| `quote.opening` | 7 | `Icons.Outlined.FormatQuote` | close |  |
| `arrow.left` | 6 | `Icons.Outlined.ArrowBack` | exact |  |
| `keyboard.chevron.compact.down` | 6 | `Icons.Outlined.KeyboardHide` | close |  |
| `chevron.left` | 6 | `Icons.Outlined.ChevronLeft` | exact |  |
| `qrcode.viewfinder` | 6 | `Icons.Outlined.QrCodeScanner` | exact |  |
| `keyboard` | 6 | `Icons.Outlined.Keyboard` | exact |  |
| `ellipsis` | 6 | `Icons.Outlined.MoreHoriz` | exact |  |
| `exclamationmark.triangle` | 6 | `Icons.Outlined.Warning` | exact |  |
| `network` | 6 | `Icons.Outlined.Lan` | close |  |
| `globe` | 5 | `Icons.Outlined.Language` | exact |  |
| `wand.and.stars` | 5 | `Icons.Outlined.AutoFixHigh` | close |  |
| `ellipsis.circle` | 5 | `CustomIcons.ellipsisCircle` (own drawing) | custom | drawn: three dots in a circle |
| `arrow.triangle.2.circlepath` | 5 | `Icons.Outlined.Sync` | exact |  |
| `square.and.arrow.up` | 4 | `Icons.Outlined.IosShare` | exact | Material's own share-up glyph |
| `paperclip` | 4 | `Icons.Outlined.AttachFile` | exact |  |
| `laptopcomputer` | 4 | `Icons.Outlined.Laptop` | exact |  |
| `doc.text.magnifyingglass` | 4 | `Icons.Outlined.FindInPage` | close |  |
| `chevron.up` | 3 | `Icons.Outlined.ExpandLess` | exact |  |
| `return` | 3 | `Icons.Outlined.KeyboardReturn` | exact |  |
| `doc.on.clipboard` | 3 | `Icons.Outlined.ContentPaste` | exact |  |
| `clock` | 3 | `Icons.Outlined.Schedule` | exact |  |
| `bell.badge` | 3 | `Icons.Outlined.NotificationsActive` | approx | a bell with waves instead of a badge dot |
| `textformat.size` | 3 | `Icons.Outlined.FormatSize` | exact |  |
| `bolt.fill` | 3 | `Icons.Filled.Bolt` | exact |  |
| `macwindow.on.rectangle` | 3 | `CustomIcons.macwindowOnRectangle` (own drawing) | custom | drawn: a window in front of a second one |
| `arrow.up.left.and.arrow.down.right` | 3 | `Icons.Outlined.OpenInFull` | exact |  |
| `folder.badge.plus` | 3 | `Icons.Outlined.CreateNewFolder` | exact |  |
| `link` | 3 | `Icons.Outlined.Link` | exact |  |
| `arrow.up.and.down` | 3 | `Icons.Outlined.UnfoldMore` | close |  |
| `square.grid.2x2` | 3 | `Icons.Outlined.GridView` | exact |  |
| `rectangle.split.2x2` | 3 | `CustomIcons.splitTwoByTwo` (own drawing) | custom | drawn: a rectangle cut in four |
| `xmark.circle` | 3 | `Icons.Outlined.Cancel` | exact |  |
| `gearshape` | 3 | `Icons.Outlined.Settings` | close |  |
| `camera.fill` | 2 | `Icons.Filled.PhotoCamera` | exact |  |
| `text.magnifyingglass` | 2 | `Icons.Outlined.ManageSearch` | close |  |
| `exclamationmark.circle.fill` | 2 | `Icons.Filled.Error` | exact |  |
| `apple.terminal` | 2 | `Icons.Outlined.Terminal` | close | the Apple Terminal glyph is Apple artwork; the generic prompt is used |
| `checkmark.square.fill` | 2 | `Icons.Filled.CheckBox` | exact |  |
| `square` | 2 | `Icons.Outlined.CheckBoxOutlineBlank` | exact |  |
| `doc` | 2 | `Icons.Outlined.InsertDriveFile` | exact |  |
| `exclamationmark.bubble.fill` | 2 | `CustomIcons.exclamationBubbleFilled` (own drawing) | custom | drawn: a speech bubble with an exclamation mark cut out |
| `person.crop.circle` | 2 | `Icons.Outlined.AccountCircle` | exact |  |
| `clipboard` | 2 | `Icons.Outlined.Assignment` | close |  |
| `paintbrush` | 2 | `Icons.Outlined.Brush` | exact |  |
| `icloud.and.arrow.up` | 2 | `Icons.Outlined.CloudUpload` | exact |  |
| `sun.max` | 2 | `Icons.Outlined.LightMode` | exact |  |
| `moon` | 2 | `Icons.Outlined.DarkMode` | exact |  |
| `minus` | 2 | `Icons.Outlined.Remove` | exact |  |
| `hand.tap` | 2 | `Icons.Outlined.TouchApp` | exact |  |
| `gauge.with.dots.needle.67percent` | 2 | `Icons.Outlined.Speed` | exact |  |
| `display.2` | 2 | `CustomIcons.displayTwo` (own drawing) | custom | drawn: two monitors |
| `arrow.down.right.and.arrow.up.left` | 2 | `Icons.Outlined.CloseFullscreen` | exact |  |
| `house` | 2 | `Icons.Outlined.Home` | exact |  |
| `eye` | 2 | `Icons.Outlined.Visibility` | exact |  |
| `bubble.left.and.bubble.right` | 2 | `Icons.Outlined.Forum` | exact |  |
| `rectangle.3.group` | 2 | `CustomIcons.threeGroup` (own drawing) | custom | drawn: one tall and two short rectangles |
| `icloud.slash` | 2 | `Icons.Outlined.CloudOff` | exact |  |
| `note.text` | 2 | `Icons.Outlined.StickyNote2` | close |  |
| `plus.rectangle.on.rectangle` | 2 | `CustomIcons.plusRectangleOnRectangle` (own drawing) | custom | drawn: two overlapping rectangles and a plus |
| `key` | 2 | `Icons.Outlined.Key` | exact |  |
| `chart.xyaxis.line` | 2 | `Icons.Outlined.ShowChart` | close |  |
| `hand.raised.fill` | 2 | `Icons.Filled.PanTool` | exact |  |
| `wrench.and.screwdriver` | 2 | `Icons.Outlined.Build` | approx | a wrench; no screwdriver |
| `star.fill` | 2 | `Icons.Filled.Star` | exact |  |
| `star` | 2 | `Icons.Outlined.StarBorder` | exact |  |
| `checkmark.circle` | 2 | `Icons.Outlined.CheckCircle` | exact |  |
| `arrow.uturn.backward` | 2 | `Icons.Outlined.Undo` | exact |  |
| `plus.circle` | 2 | `Icons.Outlined.AddCircle` | exact |  |
| `wave.3.right` | 2 | `Icons.Outlined.Sensors` | close |  |
| `arrow.down.to.line` | 1 | `Icons.Outlined.Download` | close |  |
| `pin` | 1 | `Icons.Outlined.PushPin` | exact |  |
| `capslock.fill` | 1 | `Icons.Filled.KeyboardCapslock` | exact |  |
| `shift.fill` | 1 | `CustomIcons.shiftFilled` (own drawing) | custom | drawn: the shift arrow, filled |
| `shift` | 1 | `CustomIcons.shift` (own drawing) | custom | drawn: the shift arrow, hollow |
| `delete.left` | 1 | `Icons.Outlined.Backspace` | exact |  |
| `character.cursor.ibeam` | 1 | `Icons.Outlined.TextFields` | approx | text; no I-beam |
| `checkmark.shield` | 1 | `Icons.Outlined.GppGood` | close |  |
| `chevron.up.chevron.down` | 1 | `Icons.Outlined.UnfoldMore` | exact |  |
| `arrow.uturn.forward` | 1 | `Icons.Outlined.Redo` | exact |  |
| `circle.fill` | 1 | `Icons.Filled.Circle` | exact |  |
| `cloud` | 1 | `Icons.Outlined.Cloud` | exact |  |
| `app` | 1 | `CustomIcons.appSquare` (own drawing) | custom | drawn: a rounded square |
| `minus.circle.fill` | 1 | `Icons.Filled.RemoveCircle` | exact |  |
| `plus.circle.fill` | 1 | `Icons.Filled.AddCircle` | exact |  |
| `hand.raised` | 1 | `Icons.Outlined.PanTool` | exact |  |
| `arrow.down.right.and.arrow.up.left.rectangle` | 1 | `Icons.Outlined.CloseFullscreen` | approx | without the rectangle |
| `menubar.dock.rectangle` | 1 | `CustomIcons.menubarDock` (own drawing) | custom | drawn: a screen with a menu bar and a dock |
| `macwindow` | 1 | `CustomIcons.macwindow` (own drawing) | custom | drawn: a window with a title bar and two dots |
| `cursorarrow.motionlines` | 1 | `Icons.Outlined.NearMe` | approx | a pointer arrow; no motion lines |
| `sparkles.tv` | 1 | `Icons.Outlined.Tv` | approx | a television; no sparkles |
| `tv` | 1 | `Icons.Outlined.Tv` | exact |  |
| `rectangle.on.rectangle` | 1 | `CustomIcons.rectangleOnRectangle` (own drawing) | custom | drawn: two overlapping rectangles |
| `bolt` | 1 | `Icons.Outlined.Bolt` | exact |  |
| `viewfinder` | 1 | `Icons.Outlined.CropFree` | close |  |
| `plus.magnifyingglass` | 1 | `Icons.Outlined.ZoomIn` | exact |  |
| `lock.shield.fill` | 1 | `Icons.Filled.Security` | approx | a shield with a keyhole |
| `lock.display` | 1 | `Icons.Outlined.ScreenLockLandscape` | close |  |
| `doc.zipper` | 1 | `Icons.Outlined.FolderZip` | close |  |
| `folder.badge.gearshape` | 1 | `Icons.Outlined.FolderSpecial` | approx | a folder with a star; no gear |
| `doc.badge.plus` | 1 | `Icons.Outlined.NoteAdd` | exact |  |
| `hand.point.up.left` | 1 | `Icons.Outlined.TouchApp` | approx |  |
| `cursorarrow.click` | 1 | `Icons.Outlined.AdsClick` | close |  |
| `hand.pinch.fill` | 1 | `Icons.Outlined.Pinch` | approx | outline pinch gesture |
| `hand.draw` | 1 | `Icons.Outlined.Gesture` | approx |  |
| `cursorarrow.click.2` | 1 | `Icons.Outlined.AdsClick` | close |  |
| `minus.rectangle` | 1 | `Icons.Outlined.IndeterminateCheckBox` | close |  |
| `rectangle.portrait.and.arrow.right` | 1 | `Icons.Outlined.Logout` | exact |  |
| `exclamationmark.icloud` | 1 | `Icons.Outlined.ErrorOutline` | approx | an exclamation circle; no cloud |
| `checkmark.icloud` | 1 | `Icons.Outlined.CloudDone` | exact |  |
| `rectangle.topthird.inset.filled` | 1 | `CustomIcons.topThirdFilled` (own drawing) | custom | drawn: a rectangle with the top third filled |
| `square.dashed` | 1 | `CustomIcons.squareDashed` (own drawing) | custom | drawn: a dashed square |
| `arrow.counterclockwise` | 1 | `Icons.Outlined.Replay` | close |  |
| `list.bullet` | 1 | `Icons.Outlined.FormatListBulleted` | exact |  |
| `bolt.slash` | 1 | `Icons.Outlined.FlashOff` | close |  |
| `exclamationmark.circle` | 1 | `Icons.Outlined.ErrorOutline` | exact |  |
| `rectangle.inset.filled` | 1 | `CustomIcons.insetFilled` (own drawing) | custom | drawn: a rectangle with a filled inset |
| `lock.icloud` | 1 | `Icons.Outlined.Lock` | approx | a padlock; no cloud |
| `checkmark.seal` | 1 | `Icons.Outlined.Verified` | exact |  |
| `qrcode` | 1 | `Icons.Outlined.QrCode` | exact |  |
| `gearshape.fill` | 1 | `Icons.Filled.Settings` | close |  |
| `checklist` | 1 | `Icons.Outlined.Checklist` | exact |  |
| `icloud.and.arrow.down` | 1 | `Icons.Outlined.CloudDownload` | exact |  |
| `bolt.horizontal.circle` | 1 | `Icons.Outlined.OfflineBolt` | close |  |
| `slider.horizontal.3` | 1 | `Icons.Outlined.Tune` | exact |  |
| `iphone` | 1 | `Icons.Outlined.PhoneIphone` | exact |  |
| `server.rack` | 1 | `Icons.Outlined.Dns` | close |  |
| `envelope` | 1 | `Icons.Outlined.Mail` | exact |  |
| `arrow.up.circle` | 1 | `Icons.Outlined.ArrowCircleUp` | exact |  |
| `folder.fill` | 1 | `Icons.Filled.Folder` | exact |  |
| `doc.fill` | 1 | `Icons.Filled.InsertDriveFile` | exact |  |
| `command` | 1 | `Icons.Outlined.KeyboardCommandKey` | exact |  |
| `curlybraces` | 1 | `Icons.Outlined.DataObject` | exact |  |
| `doc.badge.gearshape` | 1 | `Icons.Outlined.SettingsApplications` | approx |  |
| `doc.richtext` | 1 | `Icons.Outlined.Article` | close |  |
| `arrow.right.circle` | 1 | `Icons.Outlined.ArrowCircleRight` | exact |  |
| `person.fill` | 1 | `Icons.Filled.Person` | exact |  |
| `brain` | 1 | `Icons.Outlined.Psychology` | close |  |
| `minus.circle` | 1 | `Icons.Outlined.RemoveCircle` | exact |  |
| `bell.badge.fill` | 1 | `Icons.Filled.NotificationsActive` | approx |  |
| `bell.slash.fill` | 1 | `Icons.Filled.NotificationsOff` | exact |  |
| `paperplane` | 1 | `Icons.Outlined.Send` | exact |  |
| `exclamationmark.bubble` | 1 | `CustomIcons.exclamationBubble` (own drawing) | custom | drawn: a speech bubble with an exclamation mark |
| `speaker.wave.2` | 1 | `Icons.Outlined.VolumeUp` | exact |  |
| `bell` | 1 | `Icons.Outlined.Notifications` | exact |  |
| `note` | 1 | `Icons.Outlined.StickyNote2` | close |  |
| `desktopcomputer.trianglebadge.exclamationmark` | 1 | `Icons.Outlined.DesktopAccessDisabled` | approx |  |
| `arrow.down.right` | 1 | `Icons.Outlined.SouthEast` | exact |  |
| `rectangle.split.2x1` | 1 | `CustomIcons.splitTwoByOne` (own drawing) | custom | drawn: a rectangle cut in two |
| `arrow.up.left.and.down.right.magnifyingglass` | 1 | `Icons.Outlined.ZoomOutMap` | approx |  |
| `arrow.up.doc.on.clipboard` | 1 | `Icons.Outlined.ContentPasteGo` | approx |  |
| `eye.slash` | 1 | `Icons.Outlined.VisibilityOff` | exact |  |

The agent icons (Claude, Codex, Gemini, Kimi and the others) are the iPhone's own vector drawings, already ported (`conversation/AgentIconPaths.kt`).

## 5. Screens: iPhone file to Android file

Status column: `[ ]` not yet checked side by side, `[~]` phase 1 touched it (logo, font, corners, name), `[x]` matches the iPhone (set in phase 2 with screenshots of both; `[x] from source` means the numbers were taken from the SwiftUI file line by line and no screenshot of both has been compared yet). Phase 1 moved the whole app onto the shared layer (font, corner shape, name, logos), so every row has the same base; what is left per screen is layout, sizes, icons and wording against the iPhone source.

| iPhone (`ios/App/Sources/...`) | What | Android (`android/app/src/main/kotlin/cc/ninevibe/android/...`) | Status | Phase 2 notes |
|---|---|---|---|---|
| `VibeApp.swift` (`RootView`) | root, launch, language | `MainActivity.kt`, `ui/AppRoot.kt` | [~] launch screen done | |
| `Views/HomeHubView.swift` (`HomeHubView`) | hub: top bar, sessions list and grid, desktop tab, settings tab, dock | `ui/HubScreen.kt`, `ui/HubTabs.kt`, `ui/HubParts.kt`, `ui/HubGroupKit.kt`, `ui/SwipeActionsRow.kt` | [x] from source, no screenshots | top bar (34 buttons, dot priority), floating dock (`T3FloatingTabButtonStyle`: material capsule, gradient border, selected pill, press scale 0.88), session list rows, grid cards, desktop tab states and sign-in gate ported from the SwiftUI numbers. The empty hub cards (`account/CloudHubCards.kt`) and the hub history row were restyled from the same file in the follow-up pass (6.1). `SwipeActionsRow` is the system's `swipeActions` on iOS and only differs by what Compose can draw. |
| `Views/HomeHubView.swift` (`HostLinkIllustrationView`, `PixelOnboardingStepGlyph`) | connect-computer illustration with the mark badge, two-step glyphs | `ui/HubParts.kt` (`HostLinkIllustration`, `PixelOnboardingStepGlyph`, `OnboardingProgressStrip`); used by the desktop tab gate | [x] from source, no screenshots | `CloudHubCards.kt` uses `OnboardingProgressStrip` now (follow-up pass) |
| `Views/HomeHubView.swift` (`DirectoryPickerSheet`) | folder picker | `files/DirectoryPicker.kt` | [x] from source, no screenshots | always dark, as on the iPhone; sheet detents are Material's |
| `Views/WorkspaceView.swift` (`WorkspaceView`, `LayoutPickerSheet`) | canvas, tabs, layouts, windows | `ui/CanvasScreen.kt`, `ui/CanvasLayouts.kt` | [x] from source, no screenshots | top bar (back, 112 wide tabs with the agent icons, 42 add), 32 high status bar (pills, mode switch, border mode, sync, layout, git, files, desktop, progress track), divider pills and the resize label, minimised dock, empty state, add menu, layout picker with the wireframes |
| `Views/BlockView.swift` (`BlockView`, `TerminalMenu`) | a block's chrome and menu | `ui/BlockView.kt`, `ui/MenuSheet.kt` | [x] from source, no screenshots | card, border, shadow, 32 high title bar, computer pill, mode switch, resize handle, progress track, loading / approval / failed / removed states, menu symbols |
| `Views/NoteBlockView.swift` | note block | `ui/BlockView.kt` (note) | [x] from source, no screenshots | tight and wide metrics, Done while editing, copy button, footer with the count |
| `Views/SessionView.swift` (`SessionView`, `StatusView`) | terminal session screen | `ui/BlockView.kt`, `ui/Common.kt` (`ExtraKeys`) | [~] | the whole-canvas `StatusView` has no Android counterpart; the block states (`BlockStateView`) are the same screens at block size |
| `Terminal/TerminalHost.swift`, `Views/TerminalCommandBar.swift` | terminal view, key bar | `term/TerminalController.kt` (no view code), `ui/BlockView.kt` (`TerminalWithEarlier`), `ui/Common.kt` | [~] | key strip and the Load earlier pill from source; terminal insets 12 / 6 / 4. Not on Android: the command composer, attachments and history above the strip, the Jump to bottom pill, pull-down to load, the keyboard toggle (the terminal library owns scrolling and the IME) |
| `Views/VibeMenuSheet.swift` | the menu sheet | `ui/MenuSheet.kt` | [x] from source, no screenshots | row, group and header numbers from the SwiftUI; detents estimated from the row count |
| `Views/PatientLoadingView.swift` | loaders (`TaoGeometricLoader`, `MinimalConnectionMark`) | `ui/Loading.kt` | [x] from source, no screenshots | compact and full `PatientLoading`, the shuttle `CalmProgressTrack` |
| `Views/HostsView.swift`, `T3SettingsComputersPane` (`T3SettingsViews.swift`) | computers list | `settings/ComputersPane.kt` | [x] pane matched from source | `HostsView` is the iPhone's old list and no screen shows it any more (Settings, Computers is `T3SettingsComputersPane`): row 62 dp, 24 dp icon with the 7 dp status dot at (2, 2), body name, footnote address, green caption "Connected", 32 dp ellipsis menu (the menu itself is Android's dropdown) |
| `Views/AddHostView.swift` (`AddHostView`) | pairing screen | `ui/PairScreen.kt` | [~] code page and install-guide page matched from source | Back button, 80 dp lock-up and sentence, 24 dp card (shadow, 0.7 border) with the 52 dp Scan capsule, hairline, "Or enter pairing code", 46 dp code field with paste, 46 dp Pair pill, name field, underlined install-guide link, red problem banner, spring slide between the two pages. The "Address and key" page (manual address and key) is not built: the Android model has no manual add (section 6) |
| `Views/AddHostView.swift` (`InstallTAOGuideCard`, `OnboardingDotMatrixBackdrop`) | install guide | `account/CloudHubCards.kt` (`InstallGuideCard`), `account/DotMatrixBackdrop.kt` | [x] matched from source | card, link capsule with copy, mono numbered steps, permission note, share and "I'm ready" capsules; the dot matrix is the same arithmetic as the Swift canvas. The share button opens Android's chooser (`ShareLink` there) |
| `Views/QRScannerView.swift` | QR scanner | `ui/PairScannerOverlay.kt` (used by `PairScreen.kt` and the Cloud Sync pane) | [~] built in-app | full-screen camera (ZXing `BarcodeView`, no viewfinder frame, as on the iPhone), prompt in a thin-material pill 32 dp from the bottom, inline title "Scan QR code", Cancel at the left, camera notices with the 40 dp camera glyph, loader while the permission is asked. Differences: the system's permission dialog, the preview's own aspect handling, no navigation-bar blur |
| `Views/IOSWelcomeAuthView.swift` | welcome and sign-in, legal sheets | `account/WelcomeAuthScreen.kt`, `account/EmailFlow.kt` | [~] numbers matched from source, hero pending | provider pills with the iPhone's shadow and press spring (scale 0.98, opacity 0.90), 14 dp OTP boxes, SF glyph icons, text styles, legal sheet headline and body styles. Not matched: the terms line's `minimumScaleFactor(0.85)`, the legal sheet is a Material bottom sheet (the iPhone's is a navigation sheet), Apple sign-in |
| `LoginHero/*` | login animation | `account/hero/*` | [ ] | ported line by line in an earlier stage; not compared again in this pass |
| `Views/AccountViews.swift` (`IOSAuthSheetView`, `IOSAccountSettingsPane`, `IOSUserAvatarView`, `AuthProviderGlyph`) | account pane, avatar, provider glyphs | `account/AccountSettings.kt`, `account/AccountParts.kt` | [~] matched from source except the items in section 6 | cards with the day shadow and 0.6 border at 0.55 / 0.72, footnote labels, 54 dp avatar, 34 dp provider tiles, Unlink / Connect / Primary / Revoke capsules at 30 / 30 / 26 / 28 dp, plan badge, device rows with SF glyphs, 50 dp Sign Out. The legacy sign-in sheet (`T3MobileAuthPalette`) is not ported; the avatar's initials are Inter (the iPhone's are SF Rounded); the confirmation dialogs are Material's |
| `Views/HomeHubView.swift` (`cloudSyncSettingsPane`; `AccountViews.swift` has no cloud sync section) | Cloud Sync pane | `account/CloudSyncSettings.kt` | [~] icons, type styles, radii and the QR scanner matched from source | the pane is in the hub file of the iPhone, which another group owns; only what is in `CloudSyncSettings.kt` was touched |
| `Views/T3SettingsViews.swift` (`T3SettingsRootView`, sections, rows) | settings root and rows | `settings/SettingsRoot.kt`, `settings/SettingsParts.kt` | [x] phone layout matched from source | 30 pt title, 40 dp capsule search, section card 24 dp, row 56 / 68 dp with body label, footnote description and value (max 160), chevron 13.5 at 0.45, pressed tint 0.05 / 0.06, the switch row with a white thumb. The wide two-pane layout and the selected-row tint are Android-only additions |
| `Views/T3SettingsViews.swift` (`T3SettingsFontPane`, `T3SettingsLanguagePane`, `T3SettingsAboutPane`) | font, language, about | `settings/SmallPanes.kt` | [x] matched from source | preview card 24 dp with the 3 line spacing, size row with the 26 dp circle buttons, presets 10 dp, language rows 52 dp with a pressed tint, about: 64 dp lock-up, rows with the iPhone's glyphs. Android adds a Licenses row |
| `Views/ThemeGalleryView.swift` | theme gallery | `settings/AppearancePane.kt`, `settings/PressScale.kt` | [~] matched from source except the orb blur | mode cards, preset cards and orbs with the press-scale spring (0.97 / 0.94), orb scaled 1.12 with the iPhone's gradient radii and shadow, terminal card, slot cards, filter pills, theme cards. The orb's `blur(radius: 2.6)` cannot be drawn (section 6) |
| `Views/AlertsSettingsPane.swift` | task alerts | `settings/AlertsPane.kt` | [x] matched from source | permission card (44 dp tile, 20 pt glyph), 40 dp action capsules, agent activity rows, recent alerts card |
| `Views/IOSConversationView.swift` (conversation, timeline entries, bubbles, tool groups, terminal block, model picker, citation sheet, skill preview, lightbox) | conversation | `conversation/ConversationScreen.kt`, `TimelineViews.kt`, `ConversationSheets.kt`, `Markdown.kt`, `ConversationDesign.kt` | [~] numbers matched from source | bubbles, assistant text, code cards, thinking and tool groups, terminal block, working row, load/empty/failed states, scroll-to-end pill, docked stack, composer, model picker, citation sheet, skill preview, lightbox; `BlockView.kt` passes `compact = mode != Tabs` to `ConversationScreen`, as `BlockView.swift` does; see section 6 for the parts that cannot match |
| `Views/AgentIconView.swift` | agent icons, status dot and badge | `conversation/AgentIcons.kt`, `AgentIconPaths.kt` | [x] | the badge, stack overlap, pulsing status dot as on the iPhone |
| `Views/NewTerminalSheet.swift` | new terminal | `conversation/NewTerminalSheet.kt` | [~] matched from source | the sheet is forced dark as on the iPhone; the tab, engine grid, task folder and history bodies follow `NewTerminalSheet.swift` |
| `Views/TranscriptViewerSheet.swift` | transcript | `conversation/TranscriptViewerSheet.kt` | [x] | custom header, search and filter bar, cards, large sheet (`LargeSheet`) |
| `Views/GlobalSessionSearchSheet.swift` | session search | `conversation/GlobalSessionSearchSheet.kt` | [~] matched from source | the inset-grouped list is drawn as a 24 pt card per section (the radius iOS uses for inset-grouped lists was not read from source) |
| `Views/QuotaDashboardSheet.swift` | Usage and Host | `conversation/UsageSheet.kt` | [~] matched from source | the restart confirmation is a Material dialog (the iPhone's is an action sheet); the toggle is Material's `Switch` |
| `Views/FilesView.swift` | files, viewer | `files/FilesScreen.kt`, `files/FileViewer.kt` | [x] from source | breadcrumb, search, recent folders, rows, loading and failure states, the viewer sheet (7). The rename/new-folder/delete dialogs are the system's (6) |
| `Views/GitView.swift`, `Views/WorkingFoldersSheet.swift` | Git, working folders | `git/GitSheet.kt`, `git/WorkingFolders.kt` | [x] from source | sheet, header, banner, branch toolbar, changes, history, diff, branches; working folders as an inset grouped list. The folder `Menu` is a `DropdownMenu` and the delete confirmation an `AlertDialog` (6) |
| `Views/PortPageView.swift` | port page | `browser/PortPage.kt` | [x] from source | top bar, banner, setup page. The web view itself is the system's |
| `Views/RemoteDesktopView.swift`, `DesktopSurface.swift`, `DesktopScrollView.swift`, `DesktopKeyInputView.swift` | remote desktop | `desktop/DesktopScreen.kt`, `TileCanvas.kt`, `DesktopVideoPlayer.kt` | [~] | the thin and regular material pills |
| `Views/LandscapeDesktopKeyboardView.swift` | landscape keyboard | `desktop/LandscapeKeyboard.kt` | [x] from source | follows the app's look (it was a fixed dark palette); layout, key sizes (35 high), fills and shadows as in the source. The draft box is drawn text with a caret glyph, not a `UITextView` (6) |
| `Views/DuoFlexComponents.swift`, `Model/DuoPostureManager.swift` | foldable layouts | `desktop/FlexLaptop.kt`, `look/FoldPolicy.kt`, `look/FoldTracker.kt` | [x] from source | hinge divider, shortcut row (arrow symbols), trackpad pad, button row with symbols. `FoldPolicy` constants checked against `DuoLayoutPolicy` (inner short side 560, hinge gutter 18, upper split 0.5): equal, no change. `FoldTracker` is not a view |

## 6. What cannot match the iPhone, and why

- **San Francisco.** Apple-licensed; Inter stands in. Glyph shapes, widths and the tracking differ slightly, so a few lines wrap differently.
- **SF Symbols.** Apple-licensed; Material icons and own drawings stand in (section 4; {approx} are only approximate, {custom} are drawn by hand and will differ in detail from Apple's).
- **Continuous corners on system parts.** Surfaces drawn by the app have the iPhone's continuous corner; the parts the system draws (the bottom sheet's top corners, dialogs, menus, the date picker) keep Material's circular corners and radii.
- **Materials.** There is no backdrop blur in Compose, so the thin and regular material pills are translucent fills over a sharp picture.
- **Shadows on Android 8.0 and 8.1** fall back to the system's elevation shadow.
- **Navigation bars, large titles and swipe-back.** The iPhone's `NavigationStack` has an edge swipe and a collapsing large title; Android has the back gesture and draws its own top bar.
- **Haptics, sheets' spring detents, keyboard and permission prompts, notification look, the share sheet** are the system's on each platform.
- **The Dynamic Island, safe areas and the home indicator** have Android counterparts (display cutout, gesture bar) that are not the same shape.
- **Launch screen.** Android 12 and later always show the system splash screen; its icon is empty and its background is the launch colour, so the two launches look alike, but the system chooses the exit animation.
- **Pairing, account and settings group (phase 2).**
  - The pairing page has no "Address and key" page: the Android model pairs only by code (`AppModel.pair`), a manual address and key needs a model change outside the screens.
  - The QR scanner uses ZXing's camera view: its preview scaling and focus are the library's, and the camera permission prompt is the system's.
  - The theme gallery's orbs are not blurred (`.blur(radius: 2.6)`): Compose has no cheap per-view blur on every supported Android version; the gradient is soft already.
  - Material switches, dropdown menus and alert dialogs stand in for `Toggle`, `Menu` and `confirmationDialog` / `alert`; the switch is coloured like the iPhone's, but its shape is Material's (52 by 32 dp against 51 by 31 pt).
  - The avatar's initials use Inter, not SF Rounded; the settings row glyphs are the Material icons of section 4 (their quality column applies).
  - The share button of the install guide opens the Android chooser, not `ShareLink`; a Chinese or other text may break at other places, as with all text.
  - The hero animation (`LoginHero/*`) was not compared with the Swift source again in this pass.
- **Conversation: the composer's material.** `ultraThinMaterial` has no Compose counterpart, so the composer card is a translucent fill (elevated at 0.86 light and 0.84 dark) over the sharp picture.
- **Conversation: bold text in selectable text.** The platform text view takes a variable-font weight (600) only from Android 9 (`Typeface.create(base, 600, false)`); older versions draw plain bold.
- **Conversation: the model picker** is fixed at 0.62 of the screen height; the iPhone's medium and large detents (drag to grow) are not reproduced.
- **Conversation: text selection** uses the system selection menu with an added "Cite" item, where the iPhone adds `UIMenu` items to `UITextView`; the menu's look is the system's.
- **Conversation: confirmation dialogs and toggles** (the Usage sheet's restart) are Material's `AlertDialog` and `Switch`, not an action sheet and `UISwitch`.
- **Apple sign-in** is left out on Android (`android-app.md`, A11).

## 7. The tools screens: remote desktop, files, Git, port page

`design/ToolsParts.kt` holds what these screens draw and the shared layer does not have yet (the shared files were not touched):

- `ToolsSystem`: the platform's semantic colours the screens use (`secondaryLabel`, `tertiaryLabel`, `separator`, `tertiarySystemFill`, the grouped list and sheet backgrounds). The tools screens open as sheets, and a sheet is the "elevated" level: at night `systemBackground` is `#1C1C1E` and the grouped cell `#2C2C2E`.
- `SfIcon(name, size, tint)`: an SF Symbol drawn at SwiftUI font size N as its Material icon. A Material glyph fills 20 of its 24 box and an SF Symbol about 0.95 of its font size, so the icon box is N x 1.15 dp (`ToolsIcons.box`). Weights (`.semibold`, `.medium`) have no effect: Material icons have one weight. `4k.tv` maps to `HighQuality` (the Material set has no 4K glyph).
- `plainClick`: `.buttonStyle(.plain)`: a hit area with no ripple and no highlight, as on the iPhone (the iPhone dims a pressed plain button only through its label).
- `ToolsNavSheet`: a sheet with a `NavigationStack` inside (grabber 36 by 5, a 44 high bar with a 17 semibold centred title, leading and trailing items), `ToolsBarText`, `ToolsBarIcon` (44 hit area), `ToolsProminentButton` (`.borderedProminent`: capsule, 34 high, small 28), `ToolsBorderedButton`, `ToolsUnavailable` (`ContentUnavailableView`), `ToolsSegmented` (the segmented picker), `ToolsInsetGroup` and `ToolsCellDivider` (an inset grouped list), `ToolsLoader` (`TaoGeometricLoader` at mini 10, small 13, regular 17, large 24), `Modifier.toolsBox` (fill and `strokeBorder`).
- Text uses `VibeType` (the iPhone's text styles and `VibeType.system(size, weight)` for the explicit sizes); the remote desktop's waiting bar is `CalmProgressTrack`, as on the iPhone.
- The remote desktop's three menus (Clarity, More actions, Windows) are `VibeMenuSheet`s, as on the iPhone; they close after a choice, also for the two toggles (frame rate and delay, enlarge small targets). The test tags of the sheet rows (`desktop-quality-*`, `desktop-stats`, ...) are the ids of the menu items now.

What does not match, in addition to section 6:

- **System alerts, confirmation dialogs and action sheets** (delete a file, discard changes, rename, new folder, delete a working folder): `AlertDialog`; the iPhone's are UIKit controls with their own look.
- **`Menu`** (the working folder's ellipsis menu, the files screen's menu): a `DropdownMenu` stands in for the system pop-up.
- **List corners** of the inset grouped lists: the iOS 26 radius is not published; `VibeRadius.group` (24) is the nearest.
- **Bordered and prominent buttons, the segmented control**: drawn by hand to the system's sizes (34 and 28 high, 32 high); the platform's own metrics move a little with Dynamic Type and the OS version.
- **The landscape keyboard's draft box** is a `UITextView` on the iPhone (caret, selection handles, the edit menu, scrolling): here it is drawn text with a caret glyph; paste and clear work, selection does not.
- **Press feedback**: the iPhone has none on plain buttons; Android shows none either (no ripple), but its sheets and dialogs keep the system's.
- **Pointer shadow** is a second, offset, translucent copy of the pointer without the iPhone's 2 point blur.
- `shared/tools/gen-android-strings.mjs` handles `values/strings_hub.xml`, `strings_account.xml`, `strings_conversation.xml` and `strings_tools.xml` as well as `strings.xml` (see 6.1): `fl_case_sensitive` has its 23 translations from the catalog.
### 6.1 Hub, canvas, blocks and terminal (the group of `HomeHubView`, `WorkspaceView`, `BlockView`)

- **Symbol weights.** SF Symbols are drawn at semibold and medium; the Material icons stand in at one weight, so a `.semibold` icon is a little thinner than on the iPhone. Symbol effects (bounce, replace transitions) are not drawn.
- **Dock slide.** The selected pill of the floating dock follows `matchedGeometryEffect` on the iPhone; on Android it moves with the same spring (response 0.34, damping 0.68) but is drawn per tab, not as one shared view. The backdrop blur of the ultra-thin material is a translucent fill (section 2.6).
- **Pull to refresh** of the sessions list, **context menus** on long press (tab menu with Rename / Switch computer / Remove / Delete, session rows) and the **drag-and-drop reorder** delegates are not ported. Tabs can be reordered with long press and drag; the tab menu is not there.
- **Sheet detents.** `presentationDetents` (`.fraction(0.64)`, `.large`, a height from the row count) become Material's partially expanded and expanded states, so the middle stop is half the screen; the menu sheet picks a height from the number of rows to come near.
- **Swipe actions** are the system's on the iPhone; `SwipeActionsRow` only has the same actions and colours.
- **Whole-canvas status screen** (`SessionView.StatusView`, 58 circle icon): the Android canvas shows the same states inside each block (`BlockStateView`) instead.
- **Edge swipe back** of the canvas (the accent capsule at the left edge) is the system back gesture on Android.
- **Terminal.** The iPhone's SwiftTerm container has a command composer with attachments and history, a Jump to bottom pill, a pull-down to load older output and a keyboard toggle; the Android terminal library keeps scrolling and the keyboard inside itself, so only the key strip and the Load earlier pill are drawn from the iPhone. **Show on computer** (the display button of the canvas status bar) has no counterpart yet.
- **Haptics** and the `UIImpactFeedbackGenerator` taps are not played.
- **Fonts.** Inter's metrics differ from San Francisco's; text that is 12 to 13 pt on the iPhone can wrap one character earlier or later.
- **Strings.** The hub, canvas and terminal strings are in `values/strings_hub.xml`. `shared/tools/gen-android-strings.mjs` translates every `values/strings*.xml` (`strings.xml`, `strings_hub.xml`, `strings_account.xml`, `strings_conversation.xml`, `strings_tools.xml`) into the 23 other languages, one `values-<qualifier>/<file>` each, from the iPhone catalog; all strings of these four files have a catalog twin, so none is English only (`docs/android-english-only-strings.md` lists the file of each string that has none). `hubp_show_on_computer` is not used until "Show on computer" exists.
- **Restyled afterwards (follow-up pass, from the SwiftUI source):** `SignInRequiredBanner`, `EmptyComputersView` (the dot matrix backdrop, `OnboardingProgressStrip` with `hubp_step_signin` / `hubp_step_connect`, the auto-connect, waiting and linked-computers cards, the Cloud Sync row) in `account/CloudHubCards.kt`; `UserAvatar` (border of the sign-in palette: `#E4E4E7` / `#1F1F23`); the hub's history row (`HubHistoryRow` in `ui/HubScreen.kt`: `workspaceHistoryRow`, the small card with mark, tool, Live capsule, age and Resume / Attach; the dark list row `HistoryRow` of `NewTerminalSheet.kt` stays for the New terminal sheet, where the iPhone has it); the status colours (`CalmStatus.color` offline = the system orange at 0.72). `BranchLabel`, `StackedAgentIcons`, `AgentStatusBadge` and `AgentStatusDot` were compared with `WorkingFoldersSheet.swift` and `AgentIconView.swift` and already matched (sizes, overlap, pulse, colours).
- **Hub and canvas behaviour compared with `HomeHubView.swift` / `WorkspaceView.swift` (follow-up pass):** the "New terminal" row at the end of each expanded list group, and the Canvas and Desktop dock tabs opening add-computer when there is no computer, were already as on the iPhone; the signed-out Canvas tab now says "Sign in and connect a computer to open the workspace canvas." and opens pairing when there is no computer (`canvasPill`); the canvas "+" menu's Terminal and the empty canvas's Terminal open the New terminal sheet (`presentNewTerminalSheet`) instead of creating a terminal at once; the terminal menu and the remove button sit in the status bar in Tabs mode (the X only with more than one block), as on the iPhone.
- **Verified:** the code compiles and the unit tests pass (see `android-app.md`); every number above is read from the SwiftUI source. **Not verified:** no screenshots were compared side by side, and nothing was run on a device.
