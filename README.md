# Laylay

*laylay* — lullaby, in Azerbaijani.

A two-role iOS baby monitor. One phone stays in the room and sends real camera and
microphone; the other watches, listens, talks back — and **wakes you if the connection
dies**.

Built as a case study over one weekend. Real pairing, real media, no mocks — on the same
Wi-Fi and across separate networks.

The product decision underneath it: *a monitor exists so a parent can stop listening.*
That only works if the app is honest — once someone has delegated listening, silent
failure is worse than no monitor at all. So the build spends its effort on state,
degradation and recovery rather than on features.

> **Running it today:** the hosted token server and the TestFlight build from the case
> study are no longer running. To see it live, start the server and build the app onto two
> iPhones. Both steps are under [Run it](#run-it).

**Contents:**
[The gates](#the-gates) ·
[What the app does](#what-the-app-does) ·
[When things go wrong](#when-things-go-wrong--the-graded-part) ·
[Edge cases](#edge-cases-covered) ·
[How it fits together](#how-it-fits-together) ·
[Run it](#run-it) ·
[The server](#the-server) ·
[Tests](#tests) ·
[The decisions, in brief](#the-decisions-in-brief) ·
[Where the thinking is](#where-the-thinking-is)

---

## The gates

The brief's four evaluation gates, and how to see each one pass:

| Gate | Status | See it |
|---|---|---|
| **1 — Runs on two real devices** | Two physical iPhones, one per role. The simulator has no camera, so nothing here *can* be simulated. | [Run it](#run-it) |
| **2 — Works on the same Wi-Fi** | Live audio + video both directions, talk-back included. | Pair and start — two minutes |
| **3 — Works across different networks** | Validated first, on day one, because it's the only gate that couldn't be assumed: parent on cellular with Wi-Fi off, baby on Wi-Fi, live A/V both directions. Switching the parent's network **mid-session** recovers on its own. Media routes through an SFU with TURN, so carrier CGNAT can't break it. | Put the parent phone on cellular and start |
| **4 — No mocks, no fake streams, no stub APIs** | Real camera, real mic, real token server with persisted SQLite, real WebRTC media. Extended into the product itself: no fake green "night vision" pretending the phone has infrared — an honestly-labelled low-light mode instead. | Everything below |

The brief's required product states — **connected, reconnecting, degraded,
critical/interrupted** — are all implemented, with more added where the distinction
changes what the parent should *do*. The full state table is
[below](#the-states); audio-first degradation is [below that](#audio-first-degradation).

---

## What the app does

### Setting up — once

- **Role select.** Two cards, chosen once, persisted in the Keychain — so identity and
  pairing survive delete-and-reinstall. Pair once, never again.
- **QR pairing.** The baby device shows a full-screen QR encoding a **rotating pairing
  token — never the device ID**. A new code every 30 seconds, each valid for 60, and
  issuing a new one kills every older one: a photograph of the screen is not a permanent
  key into a nursery. Scanning while a pairing exists *replaces* it — reaching that screen
  requires physical access to the nursery phone, which is the trust boundary the QR
  already relies on. The displaced parent is told "This device is no longer paired".
- **Camera & mic check.** Live preview and a live mic level before the phone is put down,
  plus a media-volume check (talk-back plays through this speaker). Runs **once per
  pairing** and never gates a relaunch — a nursery phone that reboots at 3am must come
  back monitoring without a tap. A denied *microphone* blocks Confirm (a monitor with no
  mic has nothing to offer); a denied *camera* continues as sound-only, because audio is
  the product.
- **Guided Access, taught rather than faked.** iOS's own single-app lock is the only real
  defence against someone swiping the nursery phone out of the app. The app can't turn it
  on (that API needs a supervised MDM device), so it does the honest thing: explains it on
  the check screen, and Standby reports whether it is actually holding — "Locked to this
  app" in mint.

### A night with it — the parent phone

- **Slide to start.** Deliberately a slide, not a tap — sessions are never started or
  ended by a brush of the thumb. First-ever start asks for the mic permission (for
  talk-back) *here*, while the parent is awake and looking — never a prompt at 3am.
- **The volume floor.** `.playAndRecord` ignores the silent switch, but nothing overrides
  media volume at zero — a parent who watched a video quietly before bed has silently
  disarmed the alarm. So: a start against low volume is a **full-screen moment that must
  be answered** — "You won't hear the baby — or the alarm" — which dismisses itself the
  instant the volume buttons fix it. Not blocking, by decision: headphones, a sleeping
  partner, or watching-not-listening are all real reasons to proceed.
- **Live.** Full-bleed video with the **Pulse** over it — a soft ring breathing with the
  *real* received audio level, coloured by connection state, and **completely still when
  nothing is arriving**. It is the only continuous animation in the app, which is what
  makes stillness legible as failure. It runs on the same byte flow the state machine
  reads, so it cannot show a baby sleeping peacefully while the connection is dead.
- **Controls** — icons for controls, words for consequences: mute (stream only — the
  alarm can never be muted from here), switch camera, low-light mode, keep-screen-on,
  pinch-to-zoom with drag-to-pan, and **press-and-hold talk-back** — the mic is live only
  while held, and a release iOS never delivers (call, lock, backgrounding) is covered by
  closing the mic on any move off the Live screen. After 20s untouched the utility
  controls fade to a night set — a large dim clock, `watching 3h 12m`, and
  `no loud sounds for 41m` (deliberately never "quiet": a threshold on received audio can
  only honestly claim the absence of something loud).
- **Lock it and pocket it.** The app is designed to be *listened to*, not looked at:
  audio, state tracking and the alarm all survive a locked screen and backgrounding for
  the whole night.
- **Slide to end.** Same gesture contract as starting.

### The nursery phone

- **Standby → Live, hands-off.** The parent's Start wakes the camera over the data
  channel; Stop drops it back to Standby. Nobody touches the nursery phone after setup —
  every recovery path on this device is automatic, because it is unattended by design.
- **The camera is never hot without a viewer.** An explicit Stop unpublishes camera and
  mic immediately; a watcher that *vanishes* (crash, dead network) holds the camera 120s
  so a reconnecting parent doesn't pay for a restart. "Someone is watching" is driven by a
  lease the parent renews every 5 seconds — not by the server's participant list, which
  was measured lagging a force-quit phone by 20+ seconds — so the indicator cannot claim
  a viewer more than ~12s gone. The privacy claim and the indicator run on the same
  mechanism, so neither can lie.
- **Auto-dim.** The screen drops to near-black (status bar included — the clock is the
  brightest thing in a nursery) after 30s; a tap reveals status.
- **Low-light mode, honestly labelled.** 5fps for longer exposure, maximum ISO with the
  exposure locked, gamma-then-contrast lift, saturation cut. Labelled "Low-light mode",
  read from the capture that is actually running — never called night vision, because the
  phone has no infrared and the app doesn't pretend otherwise.
- **Battery telemetry.** The parent sees the *baby's* battery, named ("Baby device 84%").
  Warnings at 20% (soft ping, reminder every 20 min) and under 7% (every 5 min — roughly
  the phone's last twenty minutes), suppressed entirely while charging: a battery climbing
  back up is not a battery about to end monitoring.

### Settings

Small on purpose. **Escalate to siren** (off replaces the siren with a repeating chime —
the chime itself has no off switch, because no setting may be able to recreate silent
death). **Show diagnostics** (the connection readouts and event log — developer furniture,
off by default, but it found three defects in one slice and is the cross-network proof the
demo films). **Unpair** (always behind a confirmation — it's the one control that can
silently end monitoring). **Change this device's role** — which unpairs both phones first,
so a role change can never leave a stale pairing claiming otherwise.

---

## When things go wrong — the graded part

### The states

Driven by a state machine whose inputs are real signals: SDK connection quality, received
**bytes** (not the connection flag — a connection can report "connected" while nothing
arrives), the room participant list, data-channel telemetry, and the parent's own network
path. Every transition has a hold time (hysteresis), because a UI that flickers between
states on every blip destroys exactly the trust this product needs.

| State | Means | Parent sees / hears |
|---|---|---|
| Connected | Media flowing | Live video + the Pulse |
| Degraded | Link quality poor 3s | "Reduced video quality · sound unaffected" — every quality message names the audio, because a parent who reads "reduced quality" on a *monitor* needs to know if the thing they rely on still works |
| Critical (audio-only) | Poor 10s more | "Video paused to protect audio" — live audio continues |
| Reconnecting | SDK reconnect event | Last frame dimmed, "Reconnecting…" — silent (Silent Recovery) |
| Interrupted | **0 audio bytes for 3s**, any state | "Connection lost" + elapsed time; the alarm clock starts |
| Baby offline | Baby absent from the room 10s | "Baby device is offline — check it's plugged in" — its own state because its *instruction* differs ("go plug it in" vs "wait") |
| Parent offline | Parent's own path down | "Your device lost its connection — check your Wi-Fi" |
| Service unreachable | No room connection 15s at start | Instruction + auto-retry with backoff |
| Mic failed | Baby's mic died with the connection healthy | Alarm — the connection may look fine, but audio is the product |

Interrupted keys off **absent media, not connection status** — one rule catches network
death, baby-app kill, thermal shutdown, and a FaceTime call taking over the baby device.
Full table with every hold time and copy string: [`docs/SPEC.md`](docs/SPEC.md) — it's a
test contract, asserted by the unit tests and by the manual plan.

### Audio-first degradation

Audio is ~30 kbps; if that can't survive, there is no connection at all. So video
degrades and drops, audio survives to the end — and **no rung of the ladder is allowed to
touch audio**.

| Rung | What happens |
|---|---|
| Healthy | 640×480@15, ~600 kbps cap, Opus with DTX + FEC |
| Reduced | SFU simulcast lowers the video layer; the app reports it honestly |
| Audio-only | Video *muted*, never unpublished — resuming is an unmute: no renegotiation, no gap in audio. Each side guards its own network leg, so no command ever has to cross the failing link |
| Interrupted | Last frame dimmed, auto-reconnect, alarm clock |

The "mute, never unpublish" detail was paid for on device: unsubscribing removes the
transceiver, which renegotiates the connection — and a renegotiation killed audio playout
permanently in testing. Low-light mode is also secretly a bandwidth feature: sensor noise
reads as motion to the encoder and burns bitrate, so cutting noise protects audio.

### The alarm — where I extended the brief

"Silent Recovery > Loud Errors" is right for transient blips, and that's how transients
behave here: silent retry, backoff, last frame dimmed. What the principle doesn't address
is **terminal** failure — and a monitor that dies quietly is worse than no monitor,
because the parent has already stopped listening. Silence is the failure mode, not the fix.

- One shared clock across every alarm source (a relabel never resets it): three
  escalating chimes at 30/45/55s, siren at 60s. The threshold sits far above Wi-Fi
  roaming (~5–15s), because a false siren at 3am teaches a parent to turn the alarm off —
  which is the kill metric.
- **It fires from a locked phone whose own network is dead.** iOS keeps a backgrounded
  app alive because it's *playing* something, so the app plays a continuous loop of
  literal silence all session — an active-but-idle audio session is not enough, and the
  SDK's engine is exactly what stops when the room dies. Found by testing, not reasoning.
- It bypasses stream-mute and the silent switch. The volume floor at start covers the one
  hole left (media volume at zero).
- One ~200pt circle, two depths: **tap** silences for 5 minutes (the circle becomes a
  countdown — a half-asleep tap costs at most 5 quiet minutes); **hold 3s** stops it for
  this outage, ring filling with haptic ticks. Recovery re-arms everything.
- Never at session start: starting against an absent baby shows the instruction, no alarm
  — the parent is present and looking at the screen.

---

## Edge cases covered

Each of these was deliberately designed for, and verified on physical devices — the ⚠
rows in [`docs/TESTS.md`](docs/TESTS.md) are the evidence trail.

| The world does this | The app does this |
|---|---|
| Wi-Fi roams or the parent switches networks mid-session | Silent SDK reconnection inside the alarm threshold; hysteresis keeps the state from flickering; session recovers with no user action |
| Baby phone dies (power, airplane mode, crash) | "Connection lost" → escalating chimes → siren, from a locked parent phone |
| The **parent's own** network dies, phone locked | Same alarm — the silence-loop keeps the app alive after the SDK tears its session down; verified from the lock screen |
| A call arrives on the parent phone | "Monitor audio paused by a call", the level meter honestly says it can't measure (instead of showing a fake quiet room), auto-resume when the call ends, and a failed resume runs the alarm treatment — no alarm *during* the call, the parent is demonstrably awake |
| A call, Siri or an alarm takes over the **baby** phone | Parent reads Interrupted; when iOS returns the audio session the nursery recovers by itself — recovery may never require a tap in the nursery |
| Someone backgrounds the nursery app | The parent is told "Camera problem on baby device — audio is still live", not shown a black rectangle. The degradation ladder stands down (a missing camera is not a bandwidth problem) and camera retries pause (iOS hands a backgrounded app no camera however often it asks) |
| The nursery is quiet all night | Opus DTX comfort-noise keepalives were **measured** (113–174 B/s, never zero) before trusting "0 bytes for 3s = interrupted" — a silent room can never be mistaken for a dead stream, and DTX cuts overnight audio cost to ~4% |
| Parent's media volume is near zero | The unmissable start moment + a persistent pill on Live; the copy names the real loss ("you won't hear the baby — or the alarm", because both share one volume) |
| The QR gets photographed | Tokens rotate every 30s, die at 60s, and issuing kills predecessors — the photo is worthless |
| App deleted and reinstalled | Identity is a Keychain UUID: the pairing walks right back in. Starting over is an explicit, confirmed action (unpair / role change), not an accident of reinstalling |
| A second phone scans the baby's code | The pairing is *replaced*: room id rotates, so the old parent's 24h token is stranded instantly; both phones are told what happened in words |
| Parent force-quits mid-session | The nursery drops its "someone is watching" claim within ~12s (lease expiry) and stops the camera at 120s; a deliberate Stop stops it immediately. The SFU's participant list — measured lagging by 20s+ — is not trusted for either |
| iOS takes the app away mid-talk-back-hold | The gesture's release can never be lost: any move off Live closes the mic. A hot mic in a bedroom is worse than no talk-back at all |
| The nursery phone reboots at 3am | It comes back monitoring with zero taps — the camera/mic check runs once per pairing and is never a relaunch gate |
| Permissions denied | Denied baby mic blocks setup (nothing to monitor with); denied baby camera → honest sound-only mode; denied parent mic → talk-back disabled with a Settings link, and the prompt itself only ever happens at a Start, never mid-night |
| The camera fails and recovery fights itself | Every camera change is attempted once per intent; retries belong to a backoff ladder — restart capture first, republish only when that plainly hasn't worked (each restart is itself a gap in frames, so an eager retry manufactures the silence it's curing) |
| The baby battery runs down | Named warnings at 20% and 7% with cadences tuned on device (nagging trains a parent to ignore the app — same failure as a false siren), silent while charging |

---

## How it fits together

```
   BABY DEVICE (iPhone)                              PARENT DEVICE (iPhone)
   camera + mic, stays in the room                   watches, listens, talks back
        │                                                      │
        │  1. register / pairing code                          │  1. register / scan code
        │  2. session token (JWT)                              │  2. session token (JWT)
        ▼                                                      ▼
   ┌──────────────────────────────────────────────────────────────┐
   │  TOKEN SERVER — Node + Express + SQLite  (server/)           │
   │  device identity · pairing records · LiveKit JWTs            │
   │  no media passes through it, no media is stored              │
   └──────────────────────────────────────────────────────────────┘
        │                                                      │
        │  3. audio + video + control messages                 │
        ▼                                                      ▼
   ┌──────────────────────────────────────────────────────────────┐
   │  LiveKit Cloud (SFU) — WebRTC media, room = pairing id       │
   └──────────────────────────────────────────────────────────────┘
```

Three things worth knowing about this shape:

- **The LiveKit API secret never reaches the app.** It exists only on the token server,
  which hands out short-scoped, signed JWTs. That is the entire reason the server exists.
- **Media never touches our server, and is never recorded.** The database holds devices,
  pairings and pairing codes. Nothing else — no media, and no session history either: a
  session event log was specced as optional and cut (`docs/NOTES.md`, Q2). That is three
  tables you can read in one file, `server/src/db.js`, rather than a privacy promise you
  have to take on trust. The event log in the diagnostics readout is a different thing —
  sixty lines in memory on the phone, never sent anywhere, gone when the app closes.
- **Transport is wrapped in one file** (`Transport/TransportService.swift`). No view
  imports LiveKit, so the SDK choice stays reversible.

Control between the two phones (start, stop, camera switch, low-light, battery, error
telemetry) rides the WebRTC data channel as small JSON messages — no extra backend.

### Repo layout

```
ios/BabyMonitor/        the app (Swift / SwiftUI, iOS 16.6+)
  BabyMonitor/
    Transport/          the only place LiveKit is imported
    Connection/         connection state machine, degradation ladder, banner queue — pure, tested
    Audio/              alarm machine + tone generation
    Session/            baby + parent session models, wire protocol
    Pairing/            QR pairing, server client, server URL
    Design/             colour, type, spacing, motion, haptics, the Pulse
    Views/              screens
  BabyMonitorTests/     unit tests for the pure modules
server/                 token server: Node + Express + SQLite
docs/                   decisions, spec, plan, manual test plan, submission note
design/                 app-icon.swift — renders the app icon
```

---

## Run it

> The TestFlight build that shipped with the case study is closed, so building from source
> is the way to run it. That build was distributed through the Vaipo developer account
> (see [Provenance](#provenance)).

### What you need

- **Two physical iPhones**, iOS 16.6 or newer. The simulator has no camera, so it can't
  be either role.
- **Xcode 26** or newer, with a signing team (a free Apple ID works for development
  builds).
- Node 22+ for the token server (see *The server*, below).

### 1. Build the app onto both phones

```bash
git clone git@github.com:SuraRzayeva/laylay.git
cd laylay
open ios/BabyMonitor/BabyMonitor.xcodeproj
```

> The app is **Laylay**; the Xcode project, target and bundle id are still `BabyMonitor`,
> which is what the paths above and the build settings say. The name arrived after the
> code did, and renaming a target mid-build is a change with no upside and a real chance
> of breaking signing on the phone the demo runs on.

In Xcode:

1. Wait for Swift Package Manager to resolve **LiveKit 2.15.3** and its own transitive
   packages (all pinned in `Package.resolved`). Nothing else was added to this project.
2. Select the **BabyMonitor** target → *Signing & Capabilities* → set **your** team and
   change the bundle identifier to something of your own (it ships as
   `com.vaipo.BabyMonitor`). Leave `UIBackgroundModes: audio` in `Info.plist` alone — the
   alarm firing from a locked phone depends on it.
3. Pick the first iPhone as the run destination and hit **Run**. Then pick the second
   iPhone and **Run** again.

Before the first run, start the token server and put its URL in
`ios/BabyMonitor/BabyMonitor/Pairing/ServerConfig.swift` (see *The server*, below). Until
then the app says that no server address is set.

### 2. Pair the two phones

1. On the phone that will stay in the room, choose **Baby device**. It shows a full-screen
   QR code.
2. On the other phone, choose **Parent device** → **Pair with baby device**, and point it
   at the QR code. Allow the camera when asked.
3. The baby device shows a checkmark and **Paired**, then moves to its camera-and-mic
   check — a live preview and a live microphone level, so you can see both work before
   you put the phone down. Confirm, and it drops to **Standby**.
4. On the parent, **slide to start**. Allow the microphone when asked (that's talk-back).
   The nursery phone wakes its camera, and you have a live session.

Pairing survives delete-and-reinstall on both sides: identity is a Keychain UUID, not a
file. To start over, use **Settings → Unpair this device** on either phone.

### 3. Lock the baby phone to the app (optional, recommended)

Guided Access is iOS's own single-app lock. It stops anyone swiping the nursery phone out
of the app — one of the real ways monitoring ends quietly. It works on any app, so this
one needs no code for it; the app explains it and reports whether it is on.

1. On the **baby device**: iOS Settings → Accessibility → **Guided Access** → on, then set
   a passcode (or enable Face ID to exit).
2. Back in the app, on the **Standby** screen, triple-click the side button. The line under
   the battery turns mint and reads *Locked to this app*.
3. To get out: triple-click again and pass Face ID or the passcode.

Leave **touch** and the **volume buttons** enabled in the Guided Access options, and
**Time Limit off** — disabling touch kills tap-to-reveal on the dimmed nursery screen, the
volume buttons are how you fix a too-quiet speaker, and a time limit would end the session.

Do **not** do this on the parent phone: it needs to lock, go in a pocket, and let you use
other apps.

### 4. The three demo-worthy things to try immediately

- **Put the parent phone on cellular and the baby phone on Wi-Fi.** The session continues;
  it was never same-network in the first place. Turn on *Settings → Show diagnostics* on
  both devices to see the connection readouts and the event log.
- **Put the baby phone into airplane mode with the parent phone locked.** The parent shows
  *Connection lost*, then chimes at 30/45/55 seconds and sounds a siren at 60. Tap the big
  circle to silence it for five minutes; hold it for three seconds to stop it for this
  outage. Take the baby phone off airplane mode and the session recovers on its own.
- **Press and hold the talk-back circle and speak** — your voice comes out of the nursery
  phone's speaker; the mic closes the instant you release.

`docs/TESTS.md` is the full manual test plan — every screen, state and rule, with ids to
report against.

---

## The server

### It is not hosted any more

During the case study the token server ran on Railway. That deployment has been removed,
so run your own: locally in about two minutes (below), or deploy `server/` to any Node
host. Check it with:

```bash
curl https://<your-server>/health
# {"ok":true,"db":"/data/monitor.sqlite","devices":5,"pairings":1}
```

### Running it locally

You need a [LiveKit Cloud](https://cloud.livekit.io) project (the free tier is plenty) for
a URL, an API key and an API secret.

```bash
cd server
npm install
cp .env.example .env      # then fill in LIVEKIT_URL / _API_KEY / _API_SECRET
npm run dev
```

```
livekit: key APIxxxxxxxxxxxx · secret 43 chars · wss://your-project.livekit.cloud
token server listening on :3000
sqlite at /…/server/data/monitor.sqlite
```

(The key and the secret's *length* are logged at boot so a mismatched paste is visible in
a deploy log. The secret itself never is.)

It refuses to boot without the LiveKit variables, on purpose: a missing secret should fail
at startup, not at 3am on a phone. `npm start` is the production form of the same thing;
`npm run dev` adds file watching and reads `.env`.

SQLite is created on first boot at `DB_PATH` (`server/data/monitor.sqlite` by default).
Deleting that file resets every pairing.

### Pointing the app at your local server

The two phones can't reach `localhost` on your Mac, and iOS blocks plain HTTP by default,
so pick one of these:

**Either** put an HTTPS tunnel in front of it (`cloudflared tunnel --url
http://localhost:3000`, `ngrok http 3000`, or equivalent) and use the HTTPS URL it prints
— nothing else changes.

**Or** use your Mac's LAN address with both phones on the same Wi-Fi, and add a transport
exception to `ios/BabyMonitor/BabyMonitor/Info.plist` — cleartext to a local IP is not
allowed without it:

```xml
<key>NSAppTransportSecurity</key>
<dict>
  <key>NSAllowsLocalNetworking</key>
  <true/>
</dict>
```

Either way, one line changes in the app —
`ios/BabyMonitor/BabyMonitor/Pairing/ServerConfig.swift`:

```swift
static let baseURLString = "https://your-tunnel-url"   // or http://192.168.1.23:3000
```

Rebuild both phones and re-pair (a new server has no record of the old pairing).

### Endpoints

| Endpoint | Called by | Does |
|---|---|---|
| `GET /health` | you | liveness, db path, row counts |
| `POST /register` | both, every launch | upserts `{device_id, role}` — identity is a Keychain UUID |
| `POST /pairing-token` | baby, every 30s on the QR screen | mints a 60s pairing code; issuing one kills the previous |
| `POST /pairing-status` | baby, polling | "have I been paired, and did it replace someone?" |
| `POST /pair` | parent, once per scan | redeems the code, creates the pairing (replacing any existing one) |
| `POST /unpair` | either, from Settings | deletes the pairing row outright |
| `POST /session-token` | both | 24h LiveKit JWT scoped to one room (= the pairing id); `403 unpaired` if there is no pairing |

Tables: `devices`, `pairings`, `pairing_tokens`. That is the whole schema.

---

## Tests

The logic that is expensive to get wrong and impossible to eyeball is unit-tested — the
connection state machine, the degradation ladder, the alarm machine, capture health,
battery warnings, the banner queue (which of several simultaneous warnings a half-asleep
parent sees, and in what order), and the loudness watch. Each one is a pure function or a
pure state machine, and the numbers in `docs/SPEC.md` are the contract they assert.

In Xcode: **⌘U**. From the command line (after opening the project once, so Xcode
generates the scheme):

```bash
cd ios/BabyMonitor
xcodebuild test -project BabyMonitor.xcodeproj -scheme BabyMonitor \
  -destination 'platform=iOS Simulator,name=iPhone 17'
```

Use an **iOS 26 simulator** — the app runs on iOS 16.6, but the test target is built
against the current SDK. There is no automated UI testing, by decision: the rest of the
behaviour needs two phones in a dark room, and that is what `docs/TESTS.md` is for. The
defects that mattered most in this build were only ever visible on a real phone — a level
meter reading zero for a working microphone, a hold control whose progress ring sat under
the thumb pressing it.

---

## The decisions, in brief

Every one of these is argued in full — with the alternatives rejected and the costs
stated plainly — in [`docs/decisions.md`](docs/decisions.md). The short version:

| Decision | Over | Because |
|---|---|---|
| Native iOS | PWA / Expo | A monitor that goes silent when the phone locks isn't a monitor. Background audio is the whole platform choice |
| Managed WebRTC (SFU) | Hand-rolled peer-to-peer | Both are WebRTC; the choice is which risk to own. Raw P2P spends the fixed risk budget on NAT traversal — undifferentiated, and it fails first on networks I can't test (the reviewer's). The SDK spends the same budget on degradation, recovery and trust, which are the graded parts. Kept reversible: one service wraps it |
| Device identity + QR pairing | Accounts | What matters is which phone watches which phone. A baby can't log in — so nobody logs in |
| Rotating pairing token in the QR | Encoding the device ID | A photographed QR must not be a permanent key into a nursery |
| Loud failure on *terminal* disconnection | Following "Silent Recovery" everywhere | The principle covers transients (and is followed there). A monitor that dies quietly is worse than no monitor — silence is the failure mode, not the fix |
| Audio-first ladder as a pure function | Thresholds inline in the transport | The one module where being wrong is expensive and invisible — isolated, it's testable without mocking |
| Baby stops publishing when nobody watches | Publishing 24/7 (it's plugged in anyway) | Indefensible under "Privacy First". The same mechanism drives the watching indicator, so it can't lie |
| Honest low-light mode | Fake green "night vision" | Phone sensors physically can't do IR. Faking it is exactly what "no mocks" is testing for |
| Dark only | Dark / System / Light setting | The light values were a mechanical inversion nobody had checked on a phone, kept alive to give a toggle a third option. One honest appearance beats a half-designed second one |
| Role change unpairs first | Local-only role switch | A pairing is "this phone is the baby, that one the parent" — a role change falsifies it, so the record can't survive it |

The most honest section in that file is **"Changed my mind"** — positions reversed by
evidence from the device, each with what caught it: the battery warning cadence, the
appearance setting, the talk-back publish timing, a stop control the thumb was hiding.

---

## Where the thinking is

| File | What's in it |
|---|---|
| [`docs/NOTES.md`](docs/NOTES.md) | The submission note — the five questions, short, and a plain list of known limitations |
| [`docs/decisions.md`](docs/decisions.md) | Every decision with its reasoning, the alternatives rejected, and the ones I changed my mind about |
| [`docs/SPEC.md`](docs/SPEC.md) | What was built, to the threshold — the state table and the ladder are test contracts, amended on device where the device disagreed |
| [`docs/PLAN.md`](docs/PLAN.md) | The build order, slice by slice, with what each one was verified against |
| [`docs/TESTS.md`](docs/TESTS.md) | The manual test plan, including a known-issues table so parked bugs aren't re-reported as findings |

**Conscious simplifications** are collected under *Known limitations* in
[`docs/NOTES.md`](docs/NOTES.md) rather than left to be discovered: media transits a
third party, the token endpoint trusts the device UUID as a bearer credential, there is
no light mode, and the nursery phone has to stay foregrounded and plugged in. Each one
has its reason and its fix written next to it.

---

## Provenance

Distributed via my company's Apple Developer account (Vaipo) since I already have it set
up — the app and the code are mine and unrelated to Vaipo's product. The repo lives under
my personal GitHub for the same reason.
