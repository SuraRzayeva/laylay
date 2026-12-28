# SPEC

What gets built. Why lives in `decisions.md`. Every threshold here was confirmed in the
spec interviews (2026-08-01); the numbers started as research estimates and were tuned on
device — tests assert the values below until changed here.

**Two places the research notes were overruled, recorded because both were tempting:** an
early command set included a TORCH message, cut because a light in a sleeping baby's face
is not a feature. And interruption was planned against raw `getStats()` polling, which the
managed transport does not expose — the mechanism here is the SDK's own signals instead.
The states, the holds and the rules stand either way; only the source of the evidence
changed, and that cost is named in `decisions.md` under the transport decision.

## Roles & screens

One app, role chosen once at first launch, persisted in the Keychain — deliberately
surviving reinstall, same as the pairing (decisions.md, "Device ID in Keychain").
Changing it later: on a **paired** device, Settings → "Change this device's role", which
**unpairs both phones first** (confirmation required) and then returns to the role
picker; on an **unpaired** device, a quiet "Change this device's role" link at the foot
of its pairing screen — no confirmation, nothing exists to strand. A role change never
leaves a pairing record behind, so two devices can never both claim the same role while
a pairing says otherwise. Nothing ever changes the *other* phone's role remotely: after
an unpair the peer falls back to its unpaired screen (existing UNPAIRED/403 path) and
its role is changed there, by the person holding it. A full role swap between two
phones is therefore: change role on one (both unpair), change role on the other from
its unpaired screen, scan the QR again.

**Baby:** 1 Role select → 2 Pairing (QR) → 3 Camera/mic check → 4 Standby → 5 Live.
- **2 Pairing:** full-screen QR encoding `{v, token}` — never the device ID. New token every
  30s, each valid 60s; only the most recently issued token is valid (opening this screen
  kills all older tokens). Scanning while a pairing exists **replaces** it — reaching this
  screen requires physical access to the nursery device, which is the trust boundary the QR
  already relies on. On success the baby shows "Paired ✓" (and "previous parent device
  disconnected" when it was a replacement). If the old parent had a live session it dies as
  Baby offline and alarms — accepted: replacement requires physical access to the nursery
  device. Loading: registering with server. Error: server
  unreachable → retry button. Paired → advances automatically.

  *Getting out of it — added 2026-08-03, found on TestFlight.* Reached from Settings on a
  **paired** device (Settings → Show pairing code), it carries a **Done** control at the top
  left that returns to Standby and changes nothing. Where it *is* the unpaired state there is
  nothing to return to, and the role link at the foot is the escape instead. It previously had
  neither: the screen only ever left when somebody scanned the code, so a person who opened it
  to look at the code had to force-quit the app — and the nursery phone does not monitor while
  it is up, which makes a dead end here monitoring stopped by a screen. If the pairing died
  while the code was showing, Standby discovers that on its own through the existing 403
  "unpaired" path; Done is not asked to know.
- **3 Camera/mic check:** local camera preview + live mic level; rear camera default.
  Also checks this device's media volume — talk-back plays through the baby speaker, so
  volume < 25% → "Volume too low to hear the parent" warning (same floor as parent-side).
  Error: camera/mic permission denied → explain + link to iOS Settings. Confirm → Standby.
  *Decided in slice 10, on the resilience rule rather than on taste:* the check runs
  **once per pairing** — the room id changes with every pairing, so re-pairing asks
  again — and is reachable any time from Standby. It cannot be a per-launch gate: a
  nursery phone that reboots at 3am has to come back monitoring without a tap, and a
  confirmation screen it waits behind forever is the quiet death this product exists to
  prevent. The screen owns the camera and the microphone outright, so the device leaves
  the room while it is open and says so on itself — the parent sees Baby offline, which
  is true.
  A denied **microphone** blocks Confirm (a nursery phone with no mic has nothing to
  offer); a denied **camera** does not — it continues as sound only, because audio is
  the product.

  *Added 2026-08-03 — Guided Access, explained here and reported on Standby.* iOS's own
  single-app lock (Settings → Accessibility → Guided Access, then triple-click the side
  button) is the only thing that stops a person swiping the nursery phone out of the app,
  and it already works on every app — **so the entire feature is telling the parent it
  exists and confirming it took.** The app cannot start it: the API that would,
  `requestGuidedAccessSession`, is Autonomous Single App Mode and needs a supervised
  device with an MDM profile naming this bundle. Screens may therefore report it and must
  never imply the app is enforcing it. This screen carries the **one-off** half — turn the
  feature on in iOS Settings — because the triple-click itself belongs on Standby: doing
  it here would trap the device on the one screen that holds the camera and the microphone,
  with the parent unable to watch. Never blocks Confirm; a nursery phone that refuses to
  monitor until an accessibility setting is right is a worse failure than an unlocked one.
  Scope, stated so the screens don't overclaim: this covers a *person* backgrounding the
  app. It does nothing about iOS doing it — memory, thermal, a crash, a reboot — which
  stays the capture-health policy's job, and a backgrounded nursery app still reports
  CAMERA_ERROR honestly.
- **4 Standby:** "Ready — waiting for parent", battery %, charging state. Idle timer disabled.
  One line at the battery's weight for the Guided Access state: "Locked to this app" in
  mint when on, "Triple-click the side button to lock this app" when off. This is the
  screen the phone rests on for months, so it is both where the triple-click happens and
  the only place that can honestly say whether it is still holding. Both states are one
  line, so it never moves the control below it.
- **5 Live:** publishing. "Someone is watching" indicator = a parent is **subscribed** to
  media (not merely in the room) — it cannot lie in either direction. Screen auto-dims to
  near-black after 30s untouched — faint status dot only; tap reveals status for 30s.
  STOP received → unpublish camera+mic at once, back to Standby ("No one watching"); a
  watcher that *vanishes* without a STOP holds the camera for 120s first, so a parent that
  is only reconnecting doesn't pay for a camera restart. **"Nobody is watching" is measured
  by lease, not by the SFU** (verified 2026-08-01: no publisher-side subscriber count
  exists, and a force-quit parent took ~20s to leave the participant list and sometimes
  never did). The parent renews START every 5s; the baby drops a watcher after 12s without
  a renewal — deliberately shorter than the 120s camera clock, so the indicator stops
  claiming a viewer well before the camera actually goes off. (Tightened from 20s/45s on
  device 2026-08-02: the indicator lagged a lost parent by most of a minute.) From Standby, publishing restarts on START over the data channel — the
  baby stays joined to the room so the channel is always live; a subscription can't be the
  trigger, since there is nothing to subscribe to until tracks exist again. Local status
  dot: green publishing / amber reconnecting / red no server. Capture failures: send
  CAMERA_ERROR / MIC_ERROR, retry capture with backoff, send CAMERA_RESTORED /
  MIC_RESTORED on success. Audio-session interruption on the baby device (call, Siri,
  alarm): on interruption-end, reactivate the session, resume capture, republish — all
  automatic; the device is unattended, recovery can never require a tap in the nursery.
  Until it recovers, the parent side reads it as Interrupted.

  *Slice 10 added the three rules that make the above real, all verified on device
  2026-08-02:*
  - **Health is measured from frames and PCM actually arriving**, never from what the
    SDK says it published. Every failure worth recovering from — a call taking the
    capture session, a trip through the background, a denied permission — leaves the
    publication looking perfectly healthy.
  - **No capture failure is declared while iOS holds the audio session.** During the
    call the parent reads Interrupted, exactly as the states table says. MIC_ERROR is
    reserved for the case that actually needs a person: the call ended and capture never
    came back (the Apple Watch call in slice 9's notes).
  - **Backgrounding the nursery app reports CAMERA_ERROR** — iOS stops the camera, so
    the picture really is gone and the parent is told "Camera problem on baby device —
    audio still live" rather than watching a black rectangle. The degradation ladder
    stands down while this is true: a missing camera is not a bandwidth problem, and
    running the ladder against one produced cycling "Reduced video quality" / "Video
    paused to protect audio" cards that explained nothing. Retries are suspended too —
    iOS hands a backgrounded app no camera however often it asks. A denied camera is
    reported the same way and the nursery screen reads "Camera access is off — sound
    only" with a Settings link.
  - **Every camera change is attempted once per intent; only the recovery ladder
    retries.** *Added 2026-08-03, found on TestFlight, verified same day (TESTS
    `LIVE-17`–`17b`).* The position/low-light reconciler used to retry at poll cadence
    with no limit — and every restart is itself a gap in frames, so the retry
    manufactured the very silence the health policy alarms on, and the recovery ladder
    and the position preference rebuilt the capture session in turns: the nursery
    label flip-flopped rear/front endlessly under a stuck camera-problem card. Same
    lesson as the publish path's slice-10 rule ("one attempt, then it is somebody
    else's job"), now applied to all capture changes. Fresh publishes and recovery
    republishes also start from the *wanted* position and frame rate rather than the
    room defaults, so recovery never brings up a camera the reconciler must
    immediately correct.

  The auto-dim hides the iOS status bar with everything else — the clock and the Wi-Fi
  bars are the brightest thing left on a "near-black" screen in a room with a sleeping
  baby in it.
  NIGHT_MODE_ON → low-light capture: max ISO, locked exposure, contrast lift, same
  640×480, at **5fps** *(amended on device 2026-08-02, slice 8: was 10fps)*.
  NIGHT_MODE_OFF → normal capture. Two findings behind the amendment, both invisible
  from a desk:
  - **The frame rate is what caps the exposure** — a frame cannot take longer to expose
    than the gap between frames, so 10fps meant 1/10s of light and a genuinely dark
    nursery stayed black. 5fps doubles the light per frame; motion is visibly choppy,
    which is the trade a sleeping baby makes cheaply.
  - **"Contrast lift" has to lift *first*.** Core Image pivots contrast around mid-grey,
    so raising contrast on a nearly black frame pushes every pixel down — the first
    implementation made the dark room darker than no mode at all. The order is now
    exposure (+1 stop), then gamma (shadows up far more than highlights), then a gentle
    contrast, with saturation cut because chroma at maximum ISO is noise.

  The mode stays honestly labelled "Low-light mode" on the nursery screen, read from the
  capture that is actually running rather than from the command that asked for it. It
  ends with the session: the parent has no telemetry confirming what mode the camera is
  in, so a mode outliving the session that asked for it would leave the toggle lying.
  Camera *position* does survive a Stop — a momentary flip with nothing on screen to
  contradict it.

**Parent:** 1 Role select → 2 Scan QR → 3 Home → 4 Live.
- **2 Scan:** camera viewfinder. Errors: permission denied → Settings link; token expired or
  invalid → "Code expired — scan the fresh one on the baby device"; server unreachable → retry.
- **3 Home:** joins the room **unsubscribed** — sees live baby presence, battery, charging;
  receives no media; never lights the watching indicator, never wakes the camera. Empty
  (unpaired): single "Pair with baby device" CTA, plus a quiet "Change this device's
  role" link (see Roles & screens intro) — the baby's pairing screen carries the same
  link, so the second phone of a role swap is never stranded. Loading: checking presence. Baby absent →
  Baby-offline state (table). Token issue fails with "unpaired" → "This device is no longer
  paired — scan to pair again" (its pairing was replaced). Server unreachable → error + retry.
  Primary action: **Start monitoring** — *slide to start*, the required user gesture,
  never auto-start; sends
  START (which wakes publishing) and subscribes to the tracks as they appear. First-ever
  Start also requests mic permission (talk-back) here — the parent is awake and looking;
  denied → talk-back control disabled with a Settings link, never a prompt at 3am. On
  start: volume check — media volume < 25% → **a full-screen moment that must be answered**
  ("Turn it up" or "Start anyway"), then a persistent pill on Live for as long as it stays
  true.
  *Amended on device 2026-08-03, two corrections.* **The moment now dismisses itself the
  instant the volume rises above the floor**, with a success haptic, and carries one button
  — "Start anyway". A literal "Turn it up" button was specced and cannot be built honestly:
  `outputVolume` is read-only, so it could only close the sheet while turning nothing up.
  The hardware buttons are the control; the sheet's only job is to notice them. As shipped
  it noticed for the pill and not for itself, so doing the thing the screen asked for
  changed nothing on screen, and "Start anyway" was the sole way out of a warning the
  parent had already fixed.
  **And the copy named the wrong loss.** It read "The alarm won't be heard", which invites
  "fine, I'll listen for the baby myself" — but the stream and the alarm come out of one
  media volume, so at this level neither arrives. It now reads **"You won't hear the baby —
  or the alarm"**; the Live pill reads "Volume too low to hear the baby or the alarm".
  *Amended 2026-08-02 (slice 11a):* it was a banner among up to six others, which is a
  scrollable-past warning about the one condition that silently disarms the alarm — the
  same class of failure as a monitor that dies quietly, and the reason the volume check
  exists at all. Deliberately **not** blocking: headphones, a partner asleep beside the
  phone, or watching rather than listening are all real reasons to proceed, and taking the
  decision away would be wrong more often than it would be right. Unmissable, then the
  parent's call.
- **4 Live:** full-bleed video. Overlaid visualization of received audio level, drawn over
  the video — audible or muted, in a noisy room, the parent can *see* whether the baby is
  crying. *Named "sound graphic" throughout this document while it was one component; as
  built (slice 11a) it is two, and the rows below use the shipped names:* the **Pulse**, a
  ring carrying level and connection state, and the **waveform band**, the last few seconds
  of sound scrolling right to left. The Pulse answers "is this working"; the band answers
  "what just happened". Controls: mute (stream audio
  only — never mutes the alarm), press-and-hold talk-back (parent mic live only while held —
  the mic track is published **muted at session start**, so every press including the
  first is an unmute; a release *mutes* it back, which stops capture — recording
  indicator out, audio session down to playback — with the mic equally dead between
  presses either way. One renegotiation per room connection, paid while nobody is
  talking; the publication survives Stop, so later sessions' first presses are instant
  too. Pre-publish only happens with the mic permission granted — a denied mic changes
  nothing — and if it fails it gives up quietly, leaving the press to publish as before.
  *Amended 2026-08-03, found on TestFlight: the publish used to happen on the first
  press, and its setup — track creation, renegotiation, the baby's subscribe — ate the
  first words; "the first press doesn't work, the second does". Verified on device
  2026-08-03 (TESTS `LIVE-10`): first press of a fresh launch transmits the first words,
  the start-moment mic blip clears, releases stay dead, and Stop → Start stays instant.*
  A release the gesture never delivers, because iOS took the app away, is covered by
  closing the mic on any move off Live),
  pinch-to-zoom **and drag-to-pan** (local, softens — compressed stream; clamped to the
  picture's edges, double-tap resets both. *Panning added on device 2026-08-02: a zoom fixed
  on the centre of the frame is half a control, since a baby is rarely in the middle of it*),
  switch camera, NIGHT_MODE toggle
  (= low-light camera mode on baby; the nursery screen is not remote-controlled), baby battery
  (warn 20%: banner + one soft ping, then a reminder every 20 min; **under 7%**: banner and
  the ping repeats / 5 min. *Amended on device 2026-08-02: critical was 10%, and low pinged
  once and never again.* At 20% a nursery phone has hours left and a ping every five minutes
  for hours is the nagging that trains a parent to ignore the app — the same failure the
  false-siren rule exists to prevent — while 7% is roughly the last twenty minutes and earns
  the faster cadence. Suppressed entirely while the baby device is charging: a phone climbing
  back up is not on its way to dying. Floor of one ping a minute regardless of levels),
  **keep screen on** —
  "cooking mode", off by default, applies only on Live and releases on Stop (the premise is
  a locked phone on a nightstand; a screen lit all night is a flat battery by 3am),
  status line per state table,
  diagnostics line (SDK connection state + server), **Stop monitoring** — *slide to end*,
  sharing one line with talk-back (ends the session:
  unsubscribe, send STOP, back to Home). Loading = Connecting state. All errors =
  state table. Works locked/backgrounded: audio session held for the whole session.

  *Amended 2026-08-02 (slice 11a) — the design pass, decided by interview before any code.
  Five changes to this screen, all of them triggers and presentation; no session, alarm or
  ladder behaviour moves:*
  - **Starting and ending a session are both slides.** Start monitoring is
    "Slide to start" on Home; Stop is "Slide to end" on Live, sharing one line with
    talk-back. Both commit at 75% of the track and land a haptic at the commit point,
    because the screen changes a beat later and the hand should know first.
    *Amended on device 2026-08-02, within the slice:* Stop was built first as a
    press-and-hold circle and **failed for a reason worth recording — the finger covers
    the thing giving the feedback.** A 52pt circle with a progress ring around it is
    entirely hidden under a thumb, so there was no way to see the hold registering and
    nothing to suggest holding was wanted at all. A slide moves the evidence out from
    under the hand and states its own instruction. It keeps everything the hold was for:
    a stray touch cannot end a night's monitoring, which is the failure this product
    exists to prevent. Rejected: a confirmation sheet, which is a dialog in the middle of
    the night; and an undo pill, which keeps the session half-alive for no gain over
    simply not stopping.
  - **Talk-back shrank and moved off centre**, and sits to the *right* of the end slide.
    It was a large centred circle and did not need to be — it is reached for
    occasionally, and the subject of the screen is the video. Right-hand side because
    that is where a thumb rests: the control you grab in a hurry should be nearer than
    the one that ends the session.
  - **One name for the other phone: "Baby device".** Never "nursery phone" in anything a
    parent reads. The state table already says "Baby device is offline — check it's
    plugged in" and that copy is a test contract; the role picker says "Baby device" too.
    Two names for one phone is how someone ends up wondering whether they are two things.
    Battery readouts say whose battery it is for the same reason — the parent's own is in
    the status bar centimetres away, and a bare percentage between the two is a coin toss.
  - **Every quality message names the audio.** The Reduced chip reads "Reduced video
    quality · sound unaffected". A parent who sees "reduced quality" on a *monitor* has
    no way to tell from those words whether the thing they actually rely on is still
    arriving — and at that rung it is, untouched. The rung below already said
    "protecting audio" and both video-gone cards say audio is live; this was the only
    quality message that left the question open, which made it the one most likely to
    send someone to the nursery to check.
  - **Nothing reflows when a message comes or goes.** Conditional text reserves its space
    and fades; the retiring controls on Live fade rather than unmount. Controls that slide
    around under a thumb already reaching for them are controls you have to look at, which
    is the opposite of what retiring them is for.
  - **The sound-graphic toggle is removed.** The graphic becomes the Pulse (decisions.md,
    "Quiet Design"), which now carries connection state as well as level — a control that
    switches off the proof of life should not exist. One fewer control, and the thing it
    used to hide is the thing the screen is for.
  - **Controls fade to the night set after 20s untouched**, any tap restores them: talk-back
    and Stop stay, the four utility glyphs go. Same language as the nursery screen's
    auto-dim, which already ships. The full set is present on arrival, so nothing has to be
    discovered and the demo shows every control without opening a menu. Rejected: hiding
    the utilities behind a "⋯" permanently, which undersells built features and adds a tap
    to a screen used one-handed.
  - **Resting readout:** with the controls faded, a large dim clock, `watching 3h 12m`, and
    `no loud sounds for 41m`. The success metric is a parent who does not come back to
    check, and nothing on this screen previously answered "has it been quiet?". The label
    is deliberately **"no loud sounds", never "quiet"** — it is a threshold on received
    audio level, so it can only honestly claim the absence of something loud; a conservative
    threshold that reports a whimper as noise is the correct failure direction. Pure
    function, unit-tested, for the same reason the ladder is.
  - **Volume floor becomes a moment, not a banner.** See Home, below.

## Parent audio session rules

- **Call arrives (phone/FaceTime), ring or in-call:** iOS takes the audio session; monitor
  playback stops. Persistent banner "Monitor audio paused by a call". ⚠ closed 2026-08-02
  on device: received-level metering **does** stop while a call holds the session — playout
  renders nothing, so the meter reads silent — and the graphic is replaced by "Audio level
  unavailable during call" rather than a flat bar pretending the nursery is quiet. The
  graphic resumes with playback. Call ends → reclaim the session and resume
  playback automatically, no tap. Reclaim fails → audio is silently dead: run the **Mic
  failed** alarm treatment with "Can't play audio on this device — restart the session."
  No alarm during the call itself: the parent is demonstrably awake and interacting.
- **Route changes** (AirPods die, headphones unplugged): playback always continues on the
  loudest available route, speaker included — never silently pauses.

## Data shapes

- **Keychain (device):** `device_id` UUID, `role`. Survives reinstall.
- **Server (SQLite):** `devices(id, role, created_at)` · `pairings(id, baby_id, parent_id,
  replaced_parent_id, created_at)` — one active pairing per baby; a new pair request
  replaces it, and **every successful pair mints a new `id`**, even when the same parent
  re-scans. That rotation is load-bearing twice over: room = pairing id, so a replaced
  parent's 24h token is stranded on a room that no longer exists; and it is the only way
  the baby's pairing screen can tell "a pairing exists" from "a pairing just happened",
  which it must, because re-pairing from the nursery starts from an already-paired device.
  `replaced_parent_id` carries the displaced parent to the baby's next poll and is cleared
  once read — it drives a one-off message, not a property of the pairing ·
  `pairing_tokens(token, baby_id, expires_at, superseded)`. **Those three tables are the
  whole schema as shipped** — `server/src/db.js` is the check.
  ~~*Optional, cuttable without touching anything else:* `sessions(id, pairing_id,
  started_at, ended_at)` · `session_events(session_id, ts, type)` — types: started, ended,
  degraded, critical, interrupted, recovered, baby_offline, parent_offline, mic_failed,
  camera_failed.~~ **Cut — never built.** Specced cuttable and cut on the budget rule in
  PLAN: history is not a mandatory item and the time went to the states and the alarm.
  Nothing depended on it, which is what "cuttable without touching anything else" was
  reserving. Recorded because the cut also **strengthens** the privacy position rather than
  weakening it — with no session rows the server holds no record that a night happened at
  all — and because the planning documents had it the other way round (see decisions.md,
  "Pairing persists; media never does"). Any claim anywhere that this app stores session
  events is wrong; NOTES Q2 carries the honest version.
- **API:** `POST /register {device_id, role}` · `POST /pairing-token {device_id}` — baby
  only, every 30s while the pairing screen is open; issuing supersedes every older token ·
  `POST /pairing-status {device_id}` — baby only, polled every 2s while that screen is
  open; returns `{paired, pairing_id, replaced_previous}` and is how the nursery phone
  learns it was scanned without the parent's phone ever talking to it directly ·
  `POST /pair {token, parent_id}` (replaces any existing pairing for that baby) ·
  `POST /session-token {device_id}` → LiveKit JWT, 24h TTL,
  room = pairing id; 403 "unpaired" when the device's pairing no longer exists ·
  `POST /unpair {device_id}` — either role, from Settings; deletes the pairing row outright.
  ~~`POST /events {device_id, session_id?, type, ts}`~~ **Cut with the tables above.** Those
  six, plus `GET /health` (liveness and row counts), are every route the server has.
- **Data channel (JSON, `{v:1, type, ...}`, ordered+reliable):**
  Parent→Baby: `START` (a **lease**, renewed every 5s while watching — not a one-off
  command) `STOP` `SWITCH_CAMERA` `NIGHT_MODE_ON` `NIGHT_MODE_OFF`.
  Baby→Parent: `BATTERY{pct,charging}` (on change) `CAMERA_ERROR` `CAMERA_RESTORED`
  `MIC_ERROR` `MIC_RESTORED` `VIDEO_PAUSED` `VIDEO_RESUMED` (baby unpublished/restored
  video on its own uplink signal).
  Either direction: `UNPAIRED` — sent once by whichever device the Settings tap
  happened on, after the row is deleted and before it disconnects. A hint, never the
  authority: the receiver re-asks the token server and acts on the 403, so the message
  can only ever cost a round trip.

## Connection states (parent-side machine — the test contract)

Inputs: SDK quality (excellent/good/poor/lost), SDK reconnect events, received-bytes flow
(Opus DTX floor measured 113 B/s — zero bytes is real absence), room participant list,
data-channel telemetry, NWPathMonitor (parent's own path). Hold = how long the condition
must persist.

| State | Enters when (hold) | Leaves when (hold) | Parent sees | Parent hears |
|---|---|---|---|---|
| Connecting | Start tapped / app returns | first media bytes → Connected; baby absent from room (10s) → Baby offline; own path down (0s) → Parent offline; no room connection (15s) → Service unreachable | spinner, "Connecting…" | nothing |
| Connected | first media bytes; or recovery: media flowing (10s) | quality ≤ poor (3s) → Degraded; SDK reconnect event (0s) → Reconnecting; 0 audio bytes (3s) → Interrupted | live video + the Pulse and waveform band, "Connected" | live audio |
| Degraded | quality ≤ poor (3s) | quality ≥ good (10s) → Connected; still poor (further 10s) → Critical; 0 bytes (3s) → Interrupted | video (SDK-lowered), "Reduced video quality · sound unaffected", haptic on entry | live audio; no sound cue (Silent Recovery) |
| Critical (audio-only) | poor 10s beyond Degraded | quality ≥ good (10s) → Connected (video restored) | "Video paused to protect audio" card + the Pulse and waveform band | live audio |
| Reconnecting | SDK reconnect event (0s), any active state | SDK reconnected + media flowing → prior state; 0 bytes (3s) → Interrupted | last frame dimmed, "Reconnecting…" | audio if still flowing, else silence |
| Interrupted | 0 received audio bytes (3s), any state | media flowing (10s) → Connected | last frame dimmed, "Connection lost" + elapsed time | alarm clock (below) |
| Baby offline | baby absent from participant list (10s) | baby participant joins → Connecting | "Baby device is offline — check it's plugged in" | at session start: nothing (parent is looking). Mid-session: alarm clock |
| Parent offline | NWPathMonitor: no route (0s) | path restored + media flowing (10s) → Connected | "Your device lost its connection — check your Wi-Fi" | at session start: nothing (parent is looking). Mid-session: alarm clock. ⚠ closed 2026-08-02: locked phone, own network killed — chimes and siren fired; the alarm's silence-keepalive loop keeps the app alive after the SDK tears its session down |
| Service unreachable | Connecting with no room connection (15s) — only reachable from Connecting | room connects → Connecting resumes | "Can't reach the service — check your internet; if it's fine, the service is down. Keep this open, it retries." Auto-retry backoff 5s/10s/20s, capped 30s | nothing (session start; parent is looking) |
| Mic failed | MIC_ERROR received; or audio-session reclaim fails after a call | MIC_RESTORED received / audio resumes (10s) → prior state | "Microphone failed on baby device" (or the reclaim text above) | alarm clock — connection may look healthy, but audio is dead, and audio is the product |

**Camera failed is not a state:** CAMERA_ERROR shows a "Camera problem on baby device —
audio still live" card over the video area (the Pulse and waveform band stay); CAMERA_RESTORED clears it.
Audio states above continue to apply throughout. Video failures are quiet, audio failures
are loud — same asymmetry as the ladder.

**Precedence:** Mic failed > Parent offline > Baby offline > Interrupted when several apply —
most specific cause wins the label.

*Amended on device 2026-08-01:* the 10s recovery holds are hysteresis, not news. While
Interrupted or Parent offline waits out its hold with media already flowing again, the
screen shows the live video with a "Connection restored — stabilizing…" chip — an outage
label over a moving picture reads as broken. The state itself still recovers on the 10s
clock. Also: quality evidence persists until contradicted — the SDK's score refreshes
sparsely and reads `unknown` around reconnects, and a recovery hold that reset on every
gap could never complete.

## The alarm

One clock, shared by every alarm source; a relabel (Interrupted → Baby offline) never
resets it.

- **Sources:** Interrupted, Baby offline (mid-session), Parent offline, Mic failed.
- **Clock:** starts at first media loss (or MIC_ERROR) in a live session. Three escalating
  chimes — 30s, 45s, 55s, the gaps shrinking — then the siren at 60s. *(Amended on device
  2026-08-02: was one chime at 30s then straight to the siren; the shrinking gaps make the
  escalation audible before it gets loud.)* Bypasses local mute and the silent switch —
  the parent session category is `.playAndRecord` (talk-back), which ignores the switch
  just as `.playback` would.
- **Never at session start:** starting against an absent baby, a down service, or with the
  parent's own connection out shows the instruction, no alarm — the parent is present and
  looking at the screen.
- **Siren opt-out (Settings → "Escalate to siren", default on):** off → the 60s siren is
  replaced by the chime repeating every 60s for as long as the outage lasts. The chime has
  no off switch — a fully silent death is the failure mode the product exists to prevent.
  Everything else (clock, sources, silence, stop, re-arm) behaves identically.
- **Silence (tap the circle):** the low-attention path. Silences for 5 minutes; the circle
  becomes a countdown so the parent can see it is coming back, under "Alarm silenced —
  still disconnected". If the same outage persists, the siren returns directly (no chime —
  the situation is already known-bad); with the siren opted out, the repeating chime
  returns instead. A half-asleep tap costs at most 5 quiet minutes.
- **Stop (hold the same circle, 3s):** the high-attention path — for the parent already
  walking to the nursery or phoning the nanny. The ring fills as it is held, with haptic
  ticks and a success tap on completion. Silences for the remainder of this outage; the
  screen keeps showing the disconnected state.
  *Amended 2026-08-02 (slice 11a), one control replacing two:* the target was previously
  **the whole screen** for silence plus a separate "Hold to stop alarm" pill. Two problems,
  one found on device and one by reading it back. The screen-wide tap was undiscoverable —
  only the pill looked interactive, and the slice-5 tester never learned a plain tap
  silences — and it was simultaneously a footgun, because a thumb landing anywhere while
  picking the phone up bought five minutes of silence nobody asked for. One ~200pt circle
  is aim-free in practice (the reason the whole screen was the target) while still
  requiring intent, and it puts both depths of the same decision in one place: press for
  five minutes, hold for the outage. **Behaviour is unchanged** — same clock, same 5
  minutes, same re-arm, same siren-opt-out interaction; only what triggers them moved.
- **Re-arm:** recovery (media flowing 10s / MIC_RESTORED) cancels silences and stops; the
  next outage starts a fresh clock.

## Degradation ladder (test contract)

Each side guards its own network leg: baby acts on its publish-side quality (unpublish),
parent on its subscribe-side quality (unsubscribe — no command crosses the failing link).

| Rung | Trigger | Action | Parent is told |
|---|---|---|---|
| Healthy | quality ≥ good | publish 640×480@15fps, ~600 kbps cap, Opus DTX+FEC | "Connected" |
| Reduced | quality ≤ poor, 3s | none of ours — SDK simulcast lowers the layer; UI reports it | "Reduced video quality · sound unaffected" |
| Audio-only | poor a further 10s | bad uplink: baby stops its video, sends VIDEO_PAUSED · bad downlink: parent stops video on its own leg. Audio untouched — never disabled | "Video paused to protect audio" |
| Interrupted | 0 received bytes, 3s | SDK auto-reconnect; keep last frame dimmed; alarm clock | "Connection lost" |

Recovery from Audio-only: quality ≥ good held 10s → video returns with no gap in audio,
no renegotiated session.

*Amended on device 2026-08-02 (slice 7), three findings:*

- **"Stops video" is a mute / a forwarding setting, never an unpublish or unsubscribe.**
  The baby *mutes* its camera publication (the SDK stops the capturer — hardware light
  off — but keeps the track); the parent tells the SFU to *stop forwarding* video down
  its leg (`set(enabled:)`). Both were "unpublish/unsubscribe" here originally;
  unsubscribing removes the transceiver, which renegotiates the connection — and that
  renegotiation killed audio playout permanently on device. The no-renegotiation
  mechanisms deliver the same bandwidth relief.
- **The Reduced chip is a report, not a state.** The SFU's quality score rates the
  *adapted* stream, so it reads good again the moment simulcast lowers a layer — and a
  first attempt to synthesize "poor" from the lowered layer built a feedback loop
  (cutting video starves the bandwidth estimator; the estimate never recovers; the card
  cycled forever on healthy Wi-Fi). Final shape: the ladder acts on the score alone —
  if the score is good, the adapted stream flows and audio is not threatened — and the
  chip additionally shows whenever arriving video is below 640×480, for exactly as long
  as that is true. After an outage the chip honestly lingers (~2 min observed) while
  the SFU's bandwidth estimate ramps back up.
- **Audio-engine watchdog.** Three distinct triggers killed WebRTC's playout engine with
  audio bytes still arriving — always silently. The transport now restarts the engine
  (availability off→on) whenever bytes flow on a live track with the engine stopped 3s,
  retrying every 10s. Audio is the product; this failure is not allowed to persist.

## Settings

Per-device, stored in UserDefaults — preferences, not identity; losing them on reinstall
is harmless because every default is the safe value.

- ~~**Appearance** (both roles): Dark / System / Light.~~ **Removed 2026-08-02 (slice
  11b): there is no appearance setting.** The app is dark everywhere, forced rather than
  inherited, with nothing to change it. Building the design pass showed the light values
  were a mechanical inversion nobody had checked on a phone, kept alive only to give the
  toggle a third option. Light mode is now a thing to build deliberately — see
  decisions.md, "Dark only", for what that costs.
- **Escalate to siren** (parent role only): on (default) / off. Off → chime repeats instead
  of escalating; see The alarm. The chime cannot be disabled.
- **Show diagnostics** (both roles): off (default) / on. *Added 2026-08-02, slice 11a.*
  Hides the connection readouts and event log at the foot of Home, Standby and both Live
  screens. It earned its place across ten slices — it found three defects during slice 10
  alone, and its one-line form is the cross-network proof the demo points a camera at —
  but it is developer furniture on a screen a parent looks at in the dark. A flag rather
  than a deletion, because the first real bug will want it back.
  **The escape hatches moved with it, into this same Settings section rather than out of
  the app:** Re-check pairing, Show pairing code (baby only — the only route back to the
  code that doesn't go through unpairing first, and it returns with **Done**; see
  "2 Pairing") and Change this device's role (below).
  Hiding the readouts is a presentation decision; losing those would have been a
  silent feature deletion. The footer's raw "Switch role" button is gone — it bypassed
  the unpair that role change now requires. The "Break LiveKit (dev)" control lives
  *only* in the diagnostics footer, behind this toggle, never in Settings: a button
  that severs the transport doesn't belong one accidental tap from the siren switch.
- **Change this device's role** (both roles, paired): behind a confirmation, it runs the
  full unpair first — server row deleted, `UNPAIRED` sent, session stopped — and only
  then clears the stored role and returns to the role picker. If the unpair fails
  (server unreachable), the role does not change: a role change may never leave the
  other phone paired to a device that no longer answers to its role. On an *unpaired*
  device the same action is a link on the pairing screen with no confirmation — there
  is no pairing to protect.
  *Verified on device 2026-08-03, two phones (TESTS `SETT-05`–`05c`, `SETT-10`): both
  unpair directions with the ~1s peer fallback, a full role swap ending paired in
  swapped roles, and the offline case correctly refusing to change the role.*
- **Unpair this device** (both roles): `POST /unpair {device_id}` deletes the pairing
  record outright — not a soft flag, the row goes. Both devices then fall back to their
  unpaired states through paths that already exist: the parent to the "Pair with baby
  device" empty state, the baby to its QR screen, each on its next token request (403
  "unpaired"), exactly as a replacement already does. The initiating device disconnects
  and refreshes immediately; the other is told over the data channel (`UNPAIRED`) and
  verifies with the server, so both screens move within about a second.
  *Amended on device 2026-08-02: was "the other finds out when it next asks", which in
  practice meant its 20s alone-timer — a nursery phone still offering a live session half
  a minute after it was unpaired reads as broken. The timer stays as the backstop for a
  peer that is offline or misses the message.*
  **Always behind a confirmation** — an unpair is the one control in this app that can
  silently end monitoring, which is the failure mode the product exists to prevent, so it
  is never a single tap and never sits on a screen used at night.
  Note: this also gives a TestFlight tester a way to exercise pairing repeatedly without
  a second parent device.

## Open questions (asked, unresolved — not specced)

- ~~Deliberate unpair, and what it does to the pairing record?~~ **Closed 2026-08-01:
  deletes the row, confirmation required, Settings.** See above.
- ~~Role change (baby ↔ parent) after first launch?~~ **Closed 2026-08-03: role change
  unpairs first.** See "Roles & screens" intro and Settings → "Change this device's
  role". Surfaced by TestFlight testing: the old Settings action switched the role
  locally and left the pairing record alive, so the other phone stayed paired to a
  device now claiming a different role — two babies, one pairing. Also decided at the
  same time: Keychain persistence across reinstall *stands* (it is the pairing-survives-
  reinstall feature working as designed), no remote role flip of the peer, and no
  separate "reset this device" button — the paired role-change flow (unpair → role
  picker → safe-default settings) already is the reset.
- **"Can't reach the service" seen after the baby app was force-quit and relaunched**
  (slice-5 device run, 2026-08-02): the parent showed Service unreachable and only a
  rebuild of the app cleared it. Not reproduced or diagnosed; the state means "room
  won't connect", so if it recurs, read the diagnostics line (SDK state + server) before
  assuming either side. Watch for recurrence.
- **Parent stuck on "Connecting…" once, after the microphone permission was switched off**
  (slice-8 device run, 2026-08-02). Not reproduced: the same test run again started
  monitoring normally with the permission still denied, talk-back correctly disabled.
  Changing a permission in iOS Settings also force-restarts the app, so two things happened
  at once and only one of them is suspicious. Nothing on the parent's own microphone path
  should be able to stop *received* audio arriving. If it recurs, the diagnostics footer now
  carries a `mic` row on both roles and the baby logs a failed mic publish loudly — read
  those before assuming the permission is the cause.
- **Keep screen on: parent screen did not auto-lock after the control was switched off**
  (observed 2026-08-01, Auto-Lock 30s). Not reproducible from inside the app: the on-screen
  `screen hold` readout showed `want off · iOS free` at the time, meaning nothing in this app
  was holding the idle timer, and both writes logged correctly. Two untested external causes:
  Face ID **Attention Aware Features** (the display will not dim while it is being looked at —
  and the test is performed by looking at it), and an attached Xcode debugger. **Retest:**
  device unplugged, launched from the home screen, Attention Aware off, phone face down.
  Does not affect a gate; the control itself works by every signal the app can see.

**Resolved out (2026-08-01):** local stop on the baby device — the parent side owns the
session; a stray tap in the nursery ending monitoring silently is the failure mode the
product exists to prevent. Closing the app remains the physical escape hatch. Recorded in
NOTES as a conscious cut.
