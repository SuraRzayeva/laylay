# PLAN

Build order as vertical slices, ordered by risk, not by dependency — the original
risk-first shape from the planning research, re-cut for what exists on 2026-08-01. Every item traces to `SPEC.md` or `decisions.md`.
Each slice ends with the app building, running on both devices, and something new to see
or hear.

**Already verified on two physical devices — not re-planned:** Xcode project with LiveKit
SDK v2 (2.15.3); two-device A/V both directions; cross-network session (cellular ↔ Wi-Fi)
with self-recovery; locked-screen chime + siren after the baby device went to airplane
mode; Opus DTX keepalive floor (113 B/s).

**Repo reality the plan starts from:** the only app code is the spike
(`SpikeView.swift` / `SpikeModel.swift`, wired into `ContentView`). `server/` does not
exist — and the spike does **not** fetch tokens; URL and JWT are pasted by hand. So
slice 1 ports transport with pasted dev credentials still in place, and the token server
is greenfield in slice 2, deployed the same session it's written. No unit-test target
exists yet — added by hand in slice 4.

**Still open (⚠ in SPEC.md), each closed by an explicit on-device checkpoint inside the
slice that builds the behaviour:** none. _Closed 2026-08-02 (slice 5): alarm survival
when the parent loses its own network — the silence-keepalive loop carried the alarm
through a locked phone. Closed 2026-08-02 (slice 9): audio-level metering during a call
suspension — metering stops with playout, so the graphic is replaced by "Audio level
unavailable during call" (the transport detects the meter going silent and the view
swaps honestly; SPEC amended)._

**Budget reality, decided now while awake:** the slices sum to more than a weekend
holds. Slice 12 is a deliverable, not a feature — it is reserved off the top and it
happens regardless of where the build stops. Slices 1–7 carry all four gates
and are never cut. The flex zone is 8–10, and on slippage it cuts in this order:

1. slice 8's pinch-to-zoom and battery warnings (talk-back and night mode stay — demo texture),
2. slice 10's check screen and auto-dim (the zero-tap interruption recovery stays),
3. slice 9's route-change handling (the call path and its ⚠ checkpoint stay as long as
   possible; if the whole slice falls, the SPEC flag ships as an honest NOTES limitation,
   not silently).

Anything cut is flagged in NOTES, per the standing rule.

**Model tags:** each slice names the model to run it with. **Fable** where being subtly
wrong is expensive — SDK concurrency, audio-session survival, the tested contracts.
**Opus** for multi-piece but well-trodden work. **Sonnet** for simple UI and writing.
Tags assume the slice as scoped; if one grows past its description, upgrade the model,
not the scope.

**Closing protocol, every slice:** the session does not end at "it builds." Once the code
is done and compiling, the agent turns the slice's closes-with into a numbered on-device
checklist in plain language — for each item: which device, exactly what to do, what I
should see or hear, and what to report back if it differs. ⚠ checkpoints appear
explicitly in that list and are never marked closed without my reported result. Nothing
gets committed and no checkbox gets ticked until I've run the list and reported back.

---

## Slice 1 — Transport port, spike retired

**At the end I can** pick Baby or Parent on two fresh installs, paste the dev
credentials once, and get the spike's two-device A/V through the real `TransportService`
— with both spike files deleted.

- **Touches:** new `Transport/TransportService.swift` — all LiveKit contact lives here
  (connect/disconnect, publish camera+mic, remote tracks handed out as opaque views,
  stats polling, data-channel send/receive plumbing). Ports the spike's hard-won details
  verbatim: `reportRemoteTrackStatistics: true` (off by default — without it every byte
  counter is silently zero), `isSpeakerOutputPreferred`, the
  `.playbackAndRecording` session hold held for the whole session, the silence clock
  keyed off byte increases and kept ticking after the participant vanishes, poll-don't-
  subscribe. New: role select persisted + two minimal shells (`BabyLiveView`,
  `ParentLiveView`); `ContentView` rewired; temporary dev-credentials field (dies in
  slice 2). Delete `SpikeView.swift`, `SpikeModel.swift` (the alarm tone generator moves
  out first — slice 5 needs it). Git history is the spike's archive.
- **By hand in Xcode:** nothing.
- **Closes with (on device):** A/V both directions on two devices; parent screen locked
  → audio continues; views compile with no LiveKit import anywhere outside the service.
- **Model:** Fable — architecture-setting (every later slice builds on this service), and
  LiveKit v2 / Swift 6 concurrency is exactly where older training data misleads.

## Slice 2 — Token server live + QR pairing end-to-end

**At the end I can** pair two fresh installs by scanning the rotating QR against the
_deployed_ server and get a live session with no pasted credentials.

- **Touches:** new `server/` — Node + SQLite (`devices`, `pairings`, `pairing_tokens`),
  endpoints `POST /register`, `POST /pair` (replaces existing pairing),
  `POST /session-token` (24h LiveKit JWT, room = pairing id, 403 "unpaired"). Token
  rotation semantics: new token every 30s, 60s validity, only the newest valid,
  opening the pairing screen supersedes older ones. **Deployed to Railway the moment it
  exists** (decisions.md: two phones can't reach localhost; SQLite on a persistent
  volume, not ephemeral storage). iOS: `KeychainIdentity` (device_id + role — survives
  reinstall), `PairingService` API client, Baby pairing screen (full-screen QR encoding
  `{v, token}` — never the device ID; "Paired ✓" / replacement message), Parent scan
  screen (viewfinder; expired/invalid → "Code expired — scan the fresh one"; server
  unreachable → retry), unpaired Home empty state (single "Pair with baby device" CTA —
  the entry point to the scan screen), session-token fetch replacing the dev-credentials
  field. QR via CoreImage, scanning via AVFoundation — no new dependencies.
- **By hand (not Xcode — Railway):** create the project, set LiveKit API key/secret env
  vars, attach the persistent volume. Nothing in Xcode.
- **Closes with (on device):** fresh installs pair by QR over the deployed server; a
  stale code shows the expiry error; scanning from a second phone replaces the pairing
  and the old parent gets "no longer paired" on its next token request;
  delete-and-reinstall keeps identity; cross-network session re-verified with fetched
  tokens.
- **Model:** Opus — many pieces, all well-trodden (CRUD server, Keychain, CoreImage QR,
  AVFoundation scan); the one subtle part, token-rotation semantics, is specced precisely.

## Slice 3 — Session lifecycle: Home, Start/Stop, Standby ↔ Live

**At the end I can** start and stop monitoring from the parent; the baby device shows
when someone is watching and returns to Standby when nobody is.

- **Touches:** data channel JSON `{v:1, type}` — `START`/`STOP` one way,
  `BATTERY{pct,charging}` on change the other. Parent Home: joins the room
  **unsubscribed** (presence + battery, no media, never lights the indicator); **Start
  monitoring** tap (never auto-start) sends START and subscribes; first-ever Start
  requests mic permission; volume < 25% → "too low to hear an alarm" banner; Stop →
  unsubscribe, STOP, Home. Parent Live: full-bleed video, sound graphic (received audio
  level, toggleable), mute (stream only — never the alarm). Baby: Standby screen
  (battery, charging, idle timer off), Live on START, "someone is watching" =
  subscription present, no subscriber 120s → unpublish → Standby, local status dot.
- **Shaped for a second parent at zero cost** (decisions.md, "Not building"): the baby
  counts subscribers rather than tracking _the_ parent, and `STOP` means "this parent
  stopped watching", not "end the session". Identical work either way; it just keeps the
  one-parent assumption out of the wire protocol, which is the expensive place to find it
  later.
  _Amended in slice 11a:_ two things specced above did not survive the design pass. The
  volume floor became a **full-screen moment that must be answered**, not a banner, and
  its copy became "You won't hear the baby — or the alarm" (the stream and the alarm
  share one media volume, so naming only the alarm invited "I'll listen myself"). And the
  sound graphic lost its **toggle** — a control that switches off the proof of life
  should not exist. SPEC carries both.
  _Amended on device 2026-08-01:_ `STOP` unpublishes **immediately when it empties the
  ledger** — restarting costs one button press, and a hot camera with nobody watching is
  what the rule exists to prevent. The 120s grace survives for watchers that _vanish_,
  where stopping at once would fight a parent that is merely reconnecting. `START` also
  became a renewed lease rather than a one-off — see decisions.md.
- **By hand in Xcode:** nothing.
- **Closes with (on device):** Start/Stop round trip works; after Stop the baby drops to
  Standby within ~2 min and the camera indicator goes off; watching indicator lights
  only while subscribed.
- **Model:** Opus — conventional lifecycle wiring against an explicit spec; the
  subscribe/unsubscribe semantics are the only SDK-touching part, and slice 1's service
  already owns that boundary.

## Slice 4 — Connection state machine: pure, tested, wired

**At the end I can** kill the baby's network, kill the baby's app, and kill the parent's
network, and get three different, correct, non-flickering states on the parent screen.

- **Touches:** `ConnectionStateMachine` — pure module, quality/reconnect/byte-flow/
  participant/telemetry/NWPathMonitor events in, state out. The SPEC states table **is
  the test contract**: every hold (3s/10s/15s), every transition, the precedence rule
  (Mic failed > Parent offline > Baby offline > Interrupted), DTX floor treated as
  flowing, zero bytes as absence. Unit tests assert SPEC's numbers. Adapter in
  `TransportService` feeds it; views render per state — status line, last frame dimmed,
  Baby offline / Parent offline / Service unreachable (backoff 5/10/20/30s) /
  Mic failed treatments, diagnostics line (SDK connection state + server).
- **By hand in Xcode:** add a unit-test target (none exists) and pull the two pure
  modules into it.
- **Closes with (on device):** tests green, then — baby to airplane mode → Interrupted
  at 3s, last frame dimmed; baby app killed → Baby offline; parent to airplane mode →
  Parent offline; token server stopped before a session → Home's server-unreachable
  error + retry (an error, not a machine state); LiveKit unreachable with the token
  server _up_ (dev-build override pointing transport at a dead LiveKit URL) → Service
  unreachable at 15s with 5/10/20/30s backoff — the state means "room won't connect",
  not "token fetch failed", and the two must be seen separately; a Wi-Fi roam causes no
  state flicker.
- **Model:** Fable — the test contract itself: precedence, hysteresis, ten states of
  holds. Expensive to get subtly wrong and impossible to eyeball; exactly the
  Fable-shaped work.

## Slice 5 — The alarm

**At the end I can** lock the parent phone, kill the connection either side, and be
woken: chime at 30s, siren at 60s — and silence it with one half-asleep tap.

- **Touches:** `AlarmController` on top of the state machine: one clock shared by every
  source (Interrupted, Baby offline mid-session, Parent offline, Mic failed); a relabel
  never resets it; chime 30s / siren 60s _(amended on device 2026-08-02: **three**
  escalating chimes at 30/45/55s, the gaps shrinking, then the siren at 60 — one chime
  then straight to a siren gave no audible warning that it was about to get loud)_;
  bypasses mute and the silent switch
  (`.playAndRecord`); **never at session start** — absent baby / down service / own
  connection out while the parent is looking shows the instruction, no alarm.
  Tap-to-silence (5 min; same outage → siren returns directly), hold-3s stop (rest of
  outage), re-arm on recovery (media 10s / MIC*RESTORED). Siren opt-out \_logic* lands
  here (default on; off → chime repeats every 60s; chime has no off switch) — the
  Settings toggle arrives in slice 6. Tone generator reused from the spike.
- **By hand in Xcode:** nothing.
- **Closes with (on device):** ⚠ **checkpoint — closes the SPEC flag:** parent phone
  locked, _parent's own_ network killed. SPEC says the SDK tears its session down here
  and alarm survival is untested; the held audio-session requirement is the mechanism
  expected to keep the app alive. If the alarm doesn't fire, the fix is designed and
  verified **inside this slice** — it doesn't ship as a note. Also: baby-side kill with
  parent locked re-verified through the real controller; tap-silence and hold-stop from
  the lock-screen-wake path.
- **Model:** Fable — audio-session survival under a locked screen is the highest-risk
  behaviour in the build, and the ⚠ checkpoint may require designing a fix, not just
  implementing one.

## Slice 6 — Settings

**At the end I can** switch appearance (dark default / system / light), turn the siren
escalation off — the alarm then chimes repeatedly instead — and unpair this device.

> **Two things below were overtaken by later slices.** The **appearance setting was built
> here and deleted in 11b** — the light values were a mechanical inversion nobody had
> checked on a phone (decisions.md, "Dark only"). And **role change, left open here, was
> built on 2026-08-03** — TestFlight found that the old local-only role switch left the
> pairing record alive, so it now unpairs both phones first (decisions.md, "Role change
> unpairs first"). Everything else in this slice shipped as written.

- **Touches:** `SettingsView` + store (UserDefaults — preferences, not identity; every
  default is the safe value). Appearance: Dark **forced** by default, System, Light —
  applied app-wide; light gets a minimal real pass, not merely un-forced. "Escalate to
  siren" (parent role only) wired to slice 5's logic. Entry points on both roles.
  **Unpair this device** (both roles, SPEC — closed 2026-08-01, was an open question):
  new `POST /unpair {device_id}` on the server deletes the pairing row; the app
  disconnects and refreshes, landing on the empty state (parent) or the QR screen (baby)
  through the 403-"unpaired" path that already exists. Confirmation required — it is the
  one control that can silently end monitoring. Role change stays open and unplanned
  _(closed 2026-08-03 — see the note above)_.
- **By hand in Xcode:** nothing. **Server redeploys** (first slice since 2 to touch it).
- **Closes with (on device):** siren off → a real outage runs the repeating chime, no
  siren, otherwise identical (clock, silence, stop, re-arm); ~~appearance switches live
  on both roles~~; unpair from the parent → its own empty state immediately, and the baby
  shows its QR again on next launch; re-pairing by QR works straight after.
- **Model:** Sonnet — UserDefaults, two settings, and one endpoint whose failure modes
  the app already handles.

## Slice 7 — Degradation ladder: pure, tested, demonstrated

**At the end I can** throttle the network and watch video reduce, then stop "to protect
audio", then return — with audio unbroken throughout.

- **Touches:** `DegradationPolicy` — pure function, quality in, rung out
  (Healthy / Reduced / Audio-only / Interrupted per SPEC), each side guarding its own
  leg; unit tests assert the rungs and holds (poor 3s → Reduced, +10s → Audio-only,
  good 10s → recover). Transport: publish caps (640×480@15fps, ~600kbps, Opus DTX+FEC —
  confirm simulcast so "Reduced" is the SDK lowering a layer), baby unpublishes video +
  `VIDEO_PAUSED` on bad uplink, parent unsubscribes on bad downlink, republish +
  `VIDEO_RESUMED` / resubscribe on recovery — no renegotiated session, no audio gap. UI: "Reduced video
  quality" + haptic; "Video paused to protect audio" card with the sound graphic.
  _Amended on device 2026-08-02, and it is the most expensive correction in the build:_
  **"stops video" is a mute and a forwarding setting, never an unpublish or an
  unsubscribe.** Unsubscribing removes the transceiver, which renegotiates the connection
  — and that renegotiation killed audio playout permanently on device. The baby mutes its
  camera publication (capturer stops, hardware light off, track stays); the parent tells
  the SFU to stop forwarding video on its own leg. Same bandwidth relief, no
  renegotiation. SPEC's ladder carries the full finding, including why the Reduced chip is
  a report rather than a state.
- **By hand in Xcode:** nothing (test target exists).
- **Closes with (on device):** Network Link Conditioner walk down the ladder and back —
  audio never stops, video returns with no gap.
- **Model:** Fable — the pure policy alone would be Sonnet work; the tag is for the
  transport half (simulcast confirmation, unpublish/republish with no renegotiation and
  no audio gap), which is SDK-subtle and is the graded moment.

## Slice 8 — Talk-back + live controls + night mode

**At the end I can** hold a button and be heard in the nursery, switch cameras, zoom,
and flip the baby camera into honest low-light mode.

- **Touches:** press-and-hold talk-back (publishes parent mic only while held;
  `.defaultToSpeaker` so it doesn't whisper into the earpiece); `SWITCH_CAMERA`;
  pinch-to-zoom (local, softens — compressed stream); `NIGHT_MODE_ON/OFF` → baby
  low-light capture (10fps, max ISO, locked exposure, contrast lift, same 640×480 —
  labelled "Low-light mode", never "night vision"); battery warnings (20% banner + soft
  ping; 10% ping / 5 min).
  _Amended on device 2026-08-02, three numbers:_ low-light runs at **5fps**, not 10 — the
  frame rate is what caps the exposure, so 10fps meant 1/10s of light and a genuinely dark
  nursery stayed black. The contrast lift also had to be reordered to lift _first_ (Core
  Image pivots contrast around mid-grey, so raising it on a near-black frame made the room
  darker than no mode at all). And the battery tiers became **20% reminding every 20 min,
  under 7% every 5 min** — at 20% a phone has hours left, and a ping every five minutes for
  hours is the nagging that trains a parent to ignore the app.
- **By hand in Xcode:** nothing.
- **Closes with (on device):** a whisper reaches the baby speaker only while held and
  stops on release; night mode visibly changes capture in a genuinely dark room; camera
  switch round-trips.
- **Model:** Opus — capture configuration and controls: fiddly, but conventional
  AVFoundation territory with the risky audio-session decisions already made in 5.

## Slice 9 — Parent audio-session rules (calls, routes)

**At the end I can** take a phone call mid-session and the monitor pauses honestly,
resumes by itself, and never dies silently.

- **Touches:** interruption handling on the parent: call rings/answers → persistent
  "Monitor audio paused by a call" banner; call ends → reclaim the session and resume
  with no tap; reclaim fails → the **Mic failed** alarm treatment with "Can't play audio
  on this device — restart the session"; no alarm during the call (parent is
  demonstrably awake). Route changes: AirPods die / headphones unplugged → continue on
  the loudest route, speaker included, never a silent pause.
- **By hand in Xcode:** nothing.
- **Closes with (on device):** ⚠ **checkpoint — closes the second SPEC flag:** during a
  real call, does received-level metering keep updating while playback is suspended? If
  it freezes, ship "audio level unavailable during call" instead of a frozen graphic —
  decided by what the device shows, inside this slice. Also: call ends → auto-resume,
  locked and unlocked; AirPods pulled mid-session → audio continues on speaker.
- **Model:** Fable — coordinating manual audio-session reclaim with an SDK that thinks
  it owns the session is subtle, and the ⚠ checkpoint's outcome decides spec text.

## Slice 10 — Baby-side resilience + camera/mic check

**At the end I can** call the baby device mid-session and watch it recover on its own —
recovery in the nursery never requires a tap.

- **Touches:** Camera/mic check screen completing the baby flow (local preview + live
  mic level, rear default; baby-side volume floor warning; permission denied → explain +
  iOS Settings link); capture-failure retry with backoff + `CAMERA_ERROR/RESTORED`,
  `MIC_ERROR/RESTORED` telemetry (parent: "Camera problem on baby device — audio still
  live" card — video failures quiet, audio failures loud; MIC_ERROR feeds the slice-4
  Mic failed state); baby audio-session interruption (call/Siri/alarm) → on
  interruption-end reactivate, resume capture, republish, all automatic; screen auto-dim
  to near-black after 30s, tap reveals status for 30s.
- **By hand in Xcode:** nothing.
- **Closes with (on device):** ring the baby device mid-session → parent shows
  Interrupted (alarm clock running), call ends → recovery with zero nursery taps; deny
  camera permission → the explain-and-link path; dimmed screen wakes on tap.
- **Model:** Opus — mirrors interruption patterns slice 9 already established, plus
  simple screens; assembly more than invention.

## Slice 11a — Quiet Design: the system, the Pulse, the parent path

**At the end I can** open the parent app and find one designed thing rather than fourteen
screens — a breathing ring that says how the night is going without a sentence, icon-only
controls, and no text left on screen that isn't telling me what to do about something.

- **The rule the whole pass runs on: icons for controls, words for consequences.** Anything
  the parent _does_ loses its label (mic, camera flip, low-light, mute, keep-screen-on,
  stop) — ~14 labels gone. Anything that reports what _happened_ keeps its words and gets
  bigger, because SPEC's state table is a test contract and its copy is an instruction:
  no icon says "check it's plugged in". Net on the 3am screen: ~40 words down to about six.
- **The Pulse is the hero, and it is load-bearing rather than decorative.** One soft ring:
  breath period 4s at rest, amplitude riding the _real_ received audio level, colour from
  the slice-4 machine's state — and **completely still when nothing is arriving**. It is the
  only continuous animation in the app, which is what buys the rule that _stillness is the
  failure state_. Same object on Home, Live, Standby and the alarm, so the app reads as one
  thing. Honest by construction: it moves on the same byte flow the state machine reads, so
  it cannot claim a baby is fine while the connection is dead.
- **Touches:** new `Design/` — `DesignSystem.swift` (semantic colour tokens, one type scale
  on SF Pro Rounded, 4-based spacing, the one spring: response 0.42 / damping 0.78),
  `Pulse.swift` (`TimelineView` + `Canvas`), `Haptics.swift` (one service: talk-back,
  hold-progress ticks, state change, pair, selection), and restyled primitives — floating
  blurred pill, chip, glyph button, circular primary — replacing the hand-rolled
  `.black.opacity(0.55)` chrome that currently appears in four files at three different
  corner radii. `AccentColor.colorset` filled with lavender. Rewritten: `ParentHomeView`,
  `ParentLiveView` and its outage / alarm / video-paused / camera-problem treatments,
  `SoundGraphic` → waveform band, `ParentPairingHomeView`. `DiagnosticsFooter` collapses to
  three faint dots and expands unchanged — beautiful at rest, ugly on demand; it is the
  demo's evidence trail and does not get prettified away.
- **The banner stack becomes a pure function, and gets unit tests.** Seven banners can
  currently show at once and cover each other (slice-5 backlog). "Which of these does a
  half-asleep parent see, and in what order" is a ranked, bounded rule — expensive to get
  wrong, impossible to eyeball, so it joins the state machine and the ladder in the test
  target rather than living in a `VStack`.
- **Frozen, explicitly:** `TransportService`, `ConnectionStateMachine`, `DegradationPolicy`,
  `AlarmMachine`, `CaptureHealthPolicy`. Views and view-models only — slices 1–10 are
  device-verified and a design pass must not quietly un-verify them. No new dependencies:
  Canvas, SF Symbols, `TimelineView` and `CoreHaptics` cover all of it.
- **UX changes, decided by interview before any code — SPEC amended for each.** Every one
  of these moves a _trigger_, never a behaviour: `silence()`, `stopForOutage()` and
  `stopMonitoring()` keep identical signatures and semantics.
  1. **The alarm becomes one ~200pt circle, two depths** — tap silences 5 min and the
     circle turns into the countdown; hold 3s stops for the outage, ring filling with
     haptic ticks. Replaces the screen-wide tap, which was undiscoverable _and_ a footgun.
  2. **Stop monitoring becomes a hold.** One unconfirmed tap ended the session.
     _Amended on device inside this slice: it became a **slide**._ The hold was built
     first and failed for a reason worth keeping — a 52pt circle with a progress ring
     around it sits entirely under the thumb pressing it, so there was no way to see the
     hold registering and nothing to suggest holding was wanted. A slide moves the
     evidence out from under the hand and states its own instruction, while keeping the
     thing the hold was for: a stray touch cannot end a night's monitoring. Start became
     a slide too, so both ends of a session share one gesture contract.
  3. **Controls fade to the night set after 20s**, any tap restores; full set on arrival.
  4. **Resting readout** — large dim clock, `watching 3h 12m`, `no loud sounds for 41m`.
     The "no loud sounds" threshold is a pure function with tests: it may only ever claim
     the absence of something loud, never "quiet".
  5. **Volume floor becomes an unmissable moment at Start**, then a persistent pill.
  6. **The sound-graphic toggle is deleted** — the Pulse replaces it and now carries state
     too; a control that switches off the proof of life shouldn't exist.
- **Backlog absorbed here:** hold-to-stop feedback and tap-to-silence discoverability (both
  solved by the circle above); banner overlap; the mic-denied prose banner becomes a real
  control beside the disabled talk-back button; the camera-problem card; the per-role
  `video` diagnostics label.
- **By hand in Xcode:** nothing.
- **Closes with (on device):** the Pulse breathes on Home and Live, quickens on real noise
  in the nursery, warms on a throttled link, and **stops** when the baby device goes to
  airplane mode — with the alarm clock unchanged; every slice-4 state still renders its own
  correct treatment (walk the same kills as slice 4); talk-back, mute, camera switch,
  low-light and keep-screen-on all still work with their labels gone; hold-to-stop now feels
  like it is registering; Reduce Motion on → nothing becomes unreadable; ~~light appearance
  still legible~~ _(the appearance setting was deleted in 11b — see slice 6)_.
  ⚠ **the read that decides the direction:** lavender and the pastels judged
  on a real OLED panel in a dark room at low brightness — specifically whether peach and
  rose are separable at a glance. If they aren't, that is a palette fix inside this slice,
  not a note.
- **Model:** Opus — many pieces, all conventional SwiftUI, against an agreed design spec;
  the subtle parts (Canvas at 60fps over live video, Reduce Motion, haptic scheduling) are
  fiddly rather than uncertain.

## Slice 11b — Quiet Design: the baby path and the calm screens

**At the end I can** hand someone a cold phone and have the first thing they see — role
select, the QR, the scan — look like it belongs to the same app as the parent's Live screen.

- **Touches:** `RoleSelectView` (two large targets, one glyph each, no bordered buttons),
  `BabyPairingView` (the QR floating in space; copy fix — "Registering this device…" is
  wrong, registration already happened, it is fetching a code), `PairingScanView`,
  `BabyStandbyView` and `BabyLiveView` (the Pulse and the glyph language; the existing
  auto-dim already fits and stays), `BabyCheckView` (preview full-bleed, mic level as the
  waveform, one confirm control), `SettingsView` (off the grouped `Form` box look; it is not
  a night screen, so this is the cheapest screen in the pass), `ServerProblemView`.
- **Frozen:** same list as 11a.
- **By hand in Xcode:** nothing.
- **Closes with (on device):** a fresh pair from two clean installs, walked end to end,
  reads as one product; unpair from both directions still lands on the right screens; the
  camera/mic check still blocks on a denied mic and still continues sound-only on a denied
  camera; the nursery screen still dims to a single dot after 30s and wakes on a tap.
- **Model:** Opus — same shape as 11a with the risky screens already behind us.

**Produced alongside slice 11, not scheduled as a slice:** `docs/TESTS.md` — the manual
test plan. Every screen, state and rule with its expected behaviour, ids to report
against, and a known-issues table so the parked bugs aren't re-reported as findings. It
replaces the per-slice checklists as the thing to run against a TestFlight build. The app
icon also landed here (`design/app-icon.swift` renders it; the PNG is in the asset
catalog).

## Slice 12 — README / run guide

**At the end I can** hand the repo to someone cold and they can run it.

- **Touches:** root `README.md`: what it is, architecture sketch (app / token server /
  LiveKit), how to run the server locally in one command, note that the deployed server
  is live until the evaluation date (with the local fallback — a repo you can't run is not
  a submission, and free tiers sleep), Xcode run steps (physical devices, two-device instructions:
  Baby on one, Parent on the other, scan the QR), pointer to `docs/` for decisions and
  conscious simplifications, the Vaipo-account provenance line.
- **By hand in Xcode:** nothing.
- **Closes with:** a cold read-through against a fresh clone — every command actually
  runs. (TestFlight is deliberately unscheduled — the brief ranks it "would be cool", below
  the repo, the run guide and the video; revisit only if everything above is green.)
  _Outcome: it was revisited, and it earned its place three times over._ Testing on
  TestFlight rather than on a debug build found the first-press talk-back gap, the role
  change that left the old pairing alive, and the camera-recovery loop — all three fixed
  and device-verified on 2026-08-03, with TESTS extended so none can return unnoticed.
  Worth recording as a method note: the bugs were in the paths a debug build never walks
  cold.
- **Model:** Sonnet — writing against a checklist, verified by the cold clone, not by
  the model.

---

## ✂ Cut line

Everything below is ordered but **not scheduled**. Stretch starts only on an explicit
go (CLAUDE.md), and only when the core is green.

1. **Sessions / event log** (optional per SPEC, cuttable without touching anything
   else): server `sessions` + `session_events` tables, `POST /events`, parent-side
   writes (started/ended/degraded/critical/interrupted/recovered/baby_offline/
   parent_offline/mic_failed/camera_failed). Substrate for the night summary.
   **Never built — and the stated justification for it did not survive the cut.** It
   was here to make "we store events, never video" concrete; storing no session data at
   all turned out to be the stronger version of that claim, so this now costs something
   and buys only the night summary. See decisions.md, "Changed my mind".
2. **Stretch tier, exactly as ordered in decisions.md:**
   1. Live Activity + Dynamic Island
   2. Night summary (requires the event log above)
   3. Picture-in-picture (first to cut on slippage)
   4. E2EE (2h hard timebox, feature-flagged; timebox blows → write-up material)

Anything unbuilt is flagged honestly in NOTES (limitations / Q5), never half-shipped.

~~**Unplanned by decision:** role-change / unpair flow (open question in SPEC — stays
open).~~ **Both were built.** Unpair landed in slice 6 (2026-08-02) once SPEC closed it;
role change on 2026-08-03, forced by TestFlight finding that a local-only role switch left
the pairing record alive — two phones, one pairing, each claiming a different role. It now
unpairs both devices first, and refuses to change the role at all if that unpair fails.
See decisions.md, "Role change unpairs first".

**Design polish backlog** (noted during the slice-5 device run 2026-08-02 — deliberately
deferred, folded into the broader design pass, not lost).

_Scheduled 2026-08-02: the "broader design pass" is slices 11a and 11b above, and most of
the list below was absorbed there. **Three items were deliberately not done** and stay
open — named here so they read as choices rather than oversights:_

1. _The baby's QR screen still takes a few seconds after an unpair; the conditional
   `pairing-status` skip was never built._
2. _The `video` diagnostics row still means **inbound** on both roles, so it reads 0 fps
   forever on the baby. Demoted rather than fixed — the footer is off by default now, so
   it is developer furniture a developer can read around._
3. _Home's "Ready" is still the SFU's participant list rather than evidence. Excluded on
   purpose: it is behavioural, and slice 11 froze logic so that a design pass could not
   quietly un-verify slices 1–10. It stays the most product-relevant item in this list._

- **Tap-to-silence is not discoverable.** Only the "Hold to stop alarm" pill is visibly
  interactive; the tester didn't know a plain tap silences. The banner says it, but at
  3am nobody reads a banner — the affordance needs to be visual.
- **Hold-to-stop needs haptics** — feedback while pressing (progress) and on success;
  without it you can't tell whether the hold is registering.
- **Top-of-screen banners can overlap/cover each other** when several show at once
  (alarm + volume + mute etc.). Needs a stacking/priority design.

Noted during the slice-6 device run (2026-08-02), both cosmetic:

- **The baby's QR screen takes a few seconds to appear after being unpaired**, where the
  parent's empty state is instant. Inherent, not a glitch: the parent's screen is static,
  the baby's has to mint a live credential — four sequential server round trips
  (`register` + `session-token` discovering the 403, then `pairing-status` +
  `pairing-token` drawing the code), possibly against a cold container. One is skippable:
  arriving from a _just-unpaired_ state the baseline `pairing-status` call tells us
  nothing we don't know. It stays load-bearing for re-pairing from the nursery, so it
  needs a condition, not a deletion.
- **"Registering this device…" is the wrong copy** on that screen — registration already
  happened; it is fetching a code. Leftover from when the model did call `/register`.

Noted during the slice-7 device runs (2026-08-02):

- **"Video paused to protect audio" reproduces reliably by throttling the _baby_ device**
  (Network Link Conditioner, Edge profile). It fired on cue there; on the parent side the
  SFU's score wanders around the poor threshold and the card is hit-or-miss.
- **Backgrounding the baby app mid-session goes dark without explanation** — iOS stops
  the camera, the parent shows a black frame and cycling video-paused states. Honest but
  unexplained; slice 10 (baby resilience) owns this.

Noted during the slice-9 device runs (2026-08-02):

- **An Apple Watch call relays through its paired iPhone** — with the watch paired to
  the baby phone, "call the parent from the watch" interrupted _both_ ends: the parent's
  playback (slice 9, recovered) and the baby's capture (slice 10, not yet built — the
  nursery mic stayed dead after the call; parent-side readouts showed the tell: bytes
  flowing at the DTX floor, engine running, silence). This is slice 10's first test
  case. Until it lands, the manual recovery is force-quit and reopen the baby app.
- **Siri and a Clock-app timer are valid stand-ins for a phone call** when testing
  interruptions with no third device — same audio-session take/return mechanics. The
  full slice-9 list passed against them (banner, metering swap, locked auto-resume,
  no-alarm-during-interruption, AirPods-pull route recovery).
- **The baby-side diagnostics footer went unfound during the run** — it is the collapsed
  one-line monospaced row at the bottom of both baby screens, tap to expand. Worth a
  glance at whether it reads as tappable, alongside the existing banner/affordance items
  in the design-pass backlog.

Noted during the slice-10 device runs (2026-08-02):

- **⚠ Open bug — video stays on the smallest simulcast layer after a sustained bad
  uplink.** The parent keeps receiving 180×240 indefinitely; the "Reduced video quality"
  chip is honest. Four device rounds narrowed it rather than fixed it, and the trail is
  worth keeping because each round eliminated a real suspect:
  1. _Not the capturer._ Two forced restarts on ladder recovery (plain, then with a
     1.2s gap to mimic a background trip) changed nothing. **Both reverted** — the
     second flapped CAMERA_ERROR/CAMERA_RESTORED on every recovery, worse than the bug.
  2. _Not the encoder throttling._ `encoder limit: none`, and the nursery's own outbound
     stats show it sending 480×640 while 180×240 arrives.
  3. _Not layer pausing._ `dynacast` and `adaptiveStream` are both off.
  4. _Not the subscriber's quality request._ The SDK's `TrackSettings` default really is
     `videoQuality: .low`, and it really is pushed to the server the first time the
     ladder touches forwarding — a genuine latent bug, **fixed and kept**: the parent now
     asks for `.high` on every subscribed video track, retried until the SDK accepts it
     (it refuses on a track that is not subscribed _yet_). The log confirms the request
     succeeds. The picture stayed at 180×240 regardless.
     What is left: the publisher's layer set does not survive the starvation — the top `f`
     layer is missing from its outbound stats afterwards and `h` sits at the capture size —
     so only a **republish** rebuilds it. That matches the one reliable cure: reopening the
     nursery app. Next move is therefore to republish the video track when reduced video
     persists on a good link, which renegotiates, which is what slice 7 recorded killing
     audio playout for good. It needs its own device round with the audio-engine watchdog
     watched, not a fifth guess at the end of this one. `sending`, `encoder limit` and the
     `publishing …` log lines stay in the build as the evidence trail. In NOTES.
- **The `video` diagnostics row means _inbound_ video on both roles**, so on the nursery
  phone it reports video from the parent — which never exists — and reads 0 fps forever.
  It was misread as a signal during this run. Label it per role in the design pass.
- **The camera-problem card and the backgrounded-baby treatment need a design pass** —
  the behaviour is right (audio stays, talk-back works, the card explains itself and
  clears on its own), the presentation isn't. Folded into the broader design pass with
  the banner/affordance items above.
- **Home's "Baby device is ready" is the SFU's participant list, not evidence.** A
  backgrounded, locked nursery phone is genuinely still there — the audio background
  mode keeps it in the room — so the readout is honest in that case. It can lag by ~20s,
  or not update at all, for a phone that is truly gone: the same reaping delay that made
  START a lease in slice 3. Unbuilt by decision, not oversight: the fix is the baby
  re-sending BATTERY every ~10s while a parent is in the room, with Home flipping to
  offline after ~25s of silence — one existing message, no new wire surface.

Noted during TestFlight testing (2026-08-03) — role change, fixed and verified same day:

- **A fresh install remembering its role read as a bug and wasn't** — the Keychain doing
  exactly what "pair once, never again" asks. What the surprise actually surfaced was the
  open question behind it: Settings' role switch changed the role locally and left the
  pairing record alive, so the other phone stayed paired to a device now claiming a
  different role. Role change now unpairs first (confirmation, server row first, role
  unchanged on failure), the unpaired screens carry a role link so the second phone of a
  swap isn't a dead end, and "Break LiveKit (dev)" moved out of Settings into the
  diagnostics footer. Decision record in decisions.md ("Role change unpairs first"),
  spec in SPEC ("Roles & screens" intro + Settings), tests SETT-05–05c and SETT-10.
- **Verified on device 2026-08-03, two phones:** cancel path, both-phones unpair with
  ~1s peer fallback, the full role swap ending paired in swapped roles, the offline
  role change refusing to proceed, and both dev-button placements. All seven checks
  passed first run.

Noted during TestFlight testing (2026-08-03) — talk-back first press, fixed and verified
same day:

- **The first talk-back press transmitted nothing; the second worked.** By design, badly:
  "one renegotiation per session" was paid on the first press — track creation, publish
  renegotiation, the baby's subscribe — and a short first utterance fell entirely inside
  that setup. The mic now pre-publishes muted at session start (permission-gated,
  best-effort, publication survives Stop), so every press is an unmute. SPEC's talk-back
  paragraph amended, LIVE-10 rewritten to exercise the _first_ press specifically — the
  old test never distinguished it, which is how eleven slices missed this. decisions.md
  "Changed my mind" has the entry.

Noted during TestFlight testing (2026-08-03) — camera restart loop, fixed and verified
same day:

- **The nursery camera flip-flopped rear/front endlessly, with the camera-problem card
  up on the parent and "restarting" on the baby.** Two actors restarting the capture
  session in turns: a fresh publish came up at the room defaults (rear/15fps) and
  `reconcileCapture` rebuilt it to the wanted position — one guaranteed frame gap per
  publish — while the capture-health ladder, alarmed by the gap, rebuilt the session
  again; and `reconcileCapture` retried at poll cadence with no attempt limit, so each
  restart manufactured the silence the next one was curing. Self-sustaining once any
  first interruption stopped frames. The fix extends the publish path's own slice-10
  lesson ("one attempt, then it is somebody else's job") to capture changes: one
  attempt per intent, retries belong to the recovery ladder's backoff — and publishes
  now pass the wanted options, so there is no wrong-position camera to correct.
  Verified across flip, low-light, background-and-recover, and the force-quit-parent
  restart (TESTS `LIVE-17`, new `LIVE-17a`/`17b`); the original first trigger was
  never captured — if the card recurs, the baby's diagnostics log now names the
  failing step.

Noted during the slice-8 device runs (2026-08-02):

- **"Microphone off — tap to allow talk-back in Settings" is the wrong shape.** A
  sentence of instructions in a banner is not a control; the mic-denied state needs a
  real affordance next to the disabled talk-back button rather than prose at the top of
  the screen. Deferred into the broader design pass — the behaviour is right, the
  presentation isn't.

---

## Checklist

- [x] 1 — Transport port, spike deleted, A/V parity on two devices (verified on device 2026-08-01)
- [x] 2 — Token server deployed + QR pairing end-to-end (verified on device 2026-08-01)
- [x] 3 — Home / Start / Stop, Standby↔Live, watching indicator (verified on device 2026-08-01)
- [x] 4 — State machine pure + tested + wired, all states on device (verified on device 2026-08-02)
- [x] 5 — Alarm complete; ⚠ parent-own-network survival verified (verified on device 2026-08-02, incl. escalating-chime cadence)
- [x] 6 — Settings: appearance + siren opt-out + unpair verified on device (verified on device 2026-08-02, incl. both unpair directions and the offline fallback)
- [x] 7 — Degradation ladder pure + tested + demonstrated (verified on device 2026-08-02, both legs; audio survived or self-healed in every run — see SPEC's slice-7 amendments)
- [x] 8 — Talk-back, camera switch, zoom, night mode, battery warnings (verified on device 2026-08-02, after three rounds: low-light retuned to 5fps, zoom gained panning, battery cadence rebuilt and now unit-tested)
- [x] 9 — Call handling; ⚠ metering-during-suspension resolved (verified on device 2026-08-02: metering stops → honest "unavailable" swap; locked auto-resume, no-alarm-during-call, and speaker fallback all passed via Siri/timer interruptions)
- [x] 10 — Baby resilience + camera/mic check, zero-tap nursery recovery (verified on device 2026-08-02: call and Apple-Watch-call recovery with zero nursery taps, backgrounding explained rather than dark, denied camera degrades to sound only; three defects found and fixed in the run — a dead check meter, two five-second timers cancelling each other out, and a ladder treating a stopped camera as a bandwidth problem. One open bug parked, see above)
- [x] 11a — Quiet Design: system, the Pulse, parent path; ⚠ pastel separation judged on a dark-room panel (verified on device 2026-08-03 across the TestFlight rounds; the ⚠ pastel read closed 2026-08-02 — peach and rose separable at a glance)
- [x] 11b — Quiet Design: baby path, pairing, check screen, settings (verified on device 2026-08-03: cold pair walked end to end reads as one product, unpair both directions, check-screen permission behaviour, auto-dim)
- [x] 12 — README / run guide (rewritten 2026-08-03 against the brief's evaluation criteria: gates table, functionality tour, states/ladder/alarm, edge-case table, decisions summary; the cold-clone read-through happens separately and doesn't gate this)
