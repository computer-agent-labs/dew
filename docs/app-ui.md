# Dew's UI: AppKit and Core Animation

Dew's interface is AppKit, with every animation on Core Animation. There is no SwiftUI anywhere in the app. Its code:

- `Sources/DewCore`: compiled into the DewCore framework (project.yml), so the unit tests see it. The AppKit sides of
  shared design code sit beside their shared halves: colours (`DesignSystem/Palette.swift`, and the AppKit parts of
  `BrandColors`, `ColorMath` and `Contrast`), the glass (`DesignSystem/MaxGlass`), `Animation` and
  `withAppAnimation` (`DesignSystem/Animation.swift`).
- `Sources/DewApp`: compiled into the app. Every view, window and panel, in its feature's folder (`Sidebar`, `Shell`,
  `Settings`, `Onboarding`…); `UI` holds the pieces they share (labels, symbols, glass, layer motion, popovers, menus).
  `Sources/DewApp/Testing` is its part of the E2E harness (the DewHarness bundle in Debug).

The rest of the app's code (`Sources/DewApp`, `Sources/DewCore`) is the model, the engine and the controllers the
views drive.

## No SwiftUI

Two guards keep it out:

- `make lint` (scripts/lint.py rule 8): no Swift file under `Sources/` or `Tests/` imports SwiftUI, SwiftUICore or
  Charts (Swift Charts is SwiftUI), whatever the import's form. The iOS app has its own UI and isn't read.
- `make build` runs `scripts/check-no-swiftui.sh` on the app it built: no Mach-O in the bundle (Dew, its frameworks, the
  harness bundle, Sparkle, SQLCipher, CEF, the helpers, `dew`) links SwiftUI, SwiftUICore or AttributeGraph or imports a
  symbol from them. The release pipeline runs the same check on what it signs.

## The update loop

Views read the state they show inside a `StateObservation` (`Sources/DewApp/UI/StateObservation.swift`). A change
to what a view read runs its update once, in the same run-loop turn, before AppKit's layout and Core Animation's commit,
with the animation the change was made under. Views are told, not polled: nothing redraws on a timer.

## Motion

Every move goes through the shared curves at the app's length; this is how the pieces fit.

- **`Animation` keeps the curves' names and maths.** `interpolatingSpring` is a mass-1 spring with those constants;
  `spring(response:dampingFraction:)` is stiffness (2π/response)², damping 4π·fraction/response. Each becomes a
  `CASpringAnimation` or `CABasicAnimation` (`Sources/DewCore/DesignSystem/Animation.swift`), at the app's length
  (`Motion.factor`).
- **`withAppAnimation` is the gate and the transaction.** It sets `AnimationTransaction.current`, which views read in their change
  handler; with "Allow Animations" off the change is instant.
- **On a layer: `LayerMotion`.** It sets the model value at once and adds the move on top of one already running,
  held at its start until it begins, so no frame shows the end first. A view that comes or goes fades
  (`LayerMotion.fadeIn` / `fadeOut`); a card rebuilt for another mode crossfades its contents (`crossfadeContents`:
  a still of the old rows fading out over the new).
- **Guards.** `make lint` (rule 16) fails on an animation length in Sources that doesn't go through
  `AnimationPolicy` or a `Motion` helper and doesn't say why (`// motion: <why>`). In E2E,
  `expectMotion` (Testing/Core/E2EMotionFrames.swift) holds the window's animation clocks, runs the change and fails
  when the changed part shows its end state early in the motion (the move snapped), and with a `fade:` reads the
  arriving view's opacity, or the leaving view's `dew.fading` still, mid-fade. The `motion-length` suites measure the
  lengths on screen.
- **Known limits.** A change made in the same run-loop turn as an animated one takes the first one's curve
  (`StateObservation` keeps one per turn). Text inside a card that grows (the cheat sheet opening) is laid out at its end
  width at once rather than reflowed on every frame. The update icon's cubic keyframes are a Catmull-Rom spline.
  `interactiveSpring()` (response 0.15, damping 0.86) plays by the spring equation above.

## AppKit rules

Pixel checks of every surface left rules the views follow. Comments that give a measurement against "the reference" or
"the reference capture" mean the captures of the intended look those checks compared each surface with.

The rules:

- **Colours at an opacity multiply.** `NSColor.withAlphaComponent(_:)` replaces a colour's alpha; use `NSColor.opacity(_:)`
  (`ColorMath.swift`), which multiplies it, so translucent system colours (`labelColor`) keep their own alpha
  under it. Mix colours in sRGB (`flattened(over:)`), not with `blended(withFraction:of:)` (calibrated RGB).
- **Buttons take the first click.** Every view standing for a button returns true from `acceptsFirstMouse` (the bases
  `StandardButton`, `SetupButton`, `BasicButton`, and Settings', Dew Agent's, setup's and sign-in's tabs, rows,
  links, chips and ✕), so with Dew behind another app a click on one runs it. Taps and drags (the Settings sheet's dim,
  the report's catchers, Dew Agent's field box, key boxes, the theme picker's canvas) keep AppKit's no. A plain view inside
  a button answers for it (`FirstMouseFromSuperview`); a label already says yes and hands the press on, so it must
  not sit in a container that answers no but takes the press (the sidebar's New Page row).
- **The press that brings a window forward** drags page and folder rows; `ActivatingPress` keeps a paired row's
  side half's click and the divider rows', tiles' and applets' drags off it (`ui-sidebar-activation`).
- **At launch, hover waits for the pointer's first move** (`ModalHoverGate`); a window opened later under a resting
  pointer hovers at once.
- **VoiceOver.** Controls report enabled (`isAccessibilityEnabled`) from the start, name themselves by their words, or a
  lone symbol by its spoken name ("Gear Shape"), and can be pressed. A label's cell offers no text-field actions
  (`LabelCell`; `Label.keepsAccessibilityAction` keeps one where the label needs it).
- **Text and layout.** Field origins sit on whole pixels (a half point at 1x grows the editor). A wrapping field is
  measured at its text's column + 4 (the cell's 2 pt either side); the prompt card widens a centred field until its cell
  keeps the widest line on one line. AppKit's checkbox title sits a point further from the box: `Checkbox`. A
  symbol is placed from `SymbolImages`' own size, not `NSImage(systemSymbolName:)`'s, which varies per launch. App icons
  draw the image's best representation at the icon's pixel size.
- **Open.** Website settings' site list and editor are empty to VoiceOver through the accessibility API (the views'
  getters list every row). With Dew behind another app, a folder row doesn't drag from the press that brings the window
  forward (a page row does).

## Glass

Dew's glass is its own (MaxGlass): `MaxGlassSurfaceView` (`Sources/DewApp/UI/Glass.swift`)
over the layers in `Sources/DewCore/DesignSystem/MaxGlass`. Where it is clear over the desktop is listed and checked by
`make lint` (rule 15); the E2E `glass legibility:` table checks it on screen.

## Not built

A path no Mac reaches (macOS before 26) or no route knows yet calls `Stub`, which logs "not built in the app" and
shows nothing; it is never on a route a person can reach on a supported Mac. `App/SharedNames.swift` keeps the few
small names (switches, sizes, notifications) that shared code and the E2E suites call.

## Measuring and comparing

- Speed: `shell-perf`, Speedometer and the launch marks run on one app now; a change is measured against main on the
  same Mac (the launch line `DEW_ARM …` names the render route and whether the glass is on: `DEW_BARE=1` turns it
  off for a measurement).
- Looks: the `pixel-*` suites capture every surface's states; two runs (main and a change) diff pixel by pixel.

## Known test gaps

Unit tests reach only DewCore (`Sources/DewCore`), not `Sources/DewApp`, so where a view keeps its logic in the app
target, nothing unit-tests it.

**To move into DewCore, with a unit test each:** the keycap's text glyphs and spoken keys (`Keycap`); the link rules summary
(`LinkRulesCopy`); which tooltips wrap (`ToolTip.wraps`); the toast stack's depth frames
(`ToastStack.depthFrames`); the favicon's plate (`FaviconInk`); the Settings sheet's Esc and click-out policy
(`PreferencesView.sheetClickOut`); a prompt card's Return and Esc keys (`PromptCard.Button.triggerKeys`); the
member card's name, file name and free file name (`MemberCard`); the quiet buttons' words reading at 4.5:1 on
their fill at rest, hovered and pressed (`PromptCard.quietInk`); the menu list's rows and keyboard walk
(`DewMenuListRows`); the spring and clutter-box glyphs' maths (`SpringGlyphSegment`, `SpringGlyphWeave`, `GlyphShape`).
Some have E2E cover meanwhile (the sheet's policy and tooltip wrapping fully; prompt keys, the menu list and the member
card's size in part); the keycap text, the link rules summary and the favicon plate have none.

**Not unit-testable; E2E or captures only:** the card shadow's look (`CardShadow`, its single-card and split-screen
cuts included: placement and timing in E2E, the look in captures), the popover's placement and its show and close
behaviour (`DewPopover`, the tip kept off the edge's flat part included; in part in the `popover glass` specs),
symbol clipping (`SymbolImages`: emoji covered in E2E, wide SF Symbols not), and the theme picker's width (captures
only).

**Candidate E2E frame checks, for the same follow-up:** each Settings category 814 pt wide, the Account avatar's size,
and sheets never resizing Settings (once `PreferencesRenderTests`), and the theme picker's width.
