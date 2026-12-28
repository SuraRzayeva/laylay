# Laylay — Decisions

Written before building. Updated as things changed.

---

## Problem

Babies need constant attention while awake, so the only time parents get for their own
sleep or routine is when the baby is sleeping. But sleep is unpredictable → babies wake
and cry without warning. So parents can't really use that window: they stay close to the
baby or keep going back to check, and the time they were supposed to get is spent
half-listening.

A monitor lets them delegate listening. But unreliable software is worse than no monitor
at all, because by then the parent has already stopped listening.

---

## Who

**Primary: the parent who has left the room.** Second-time-of-night, half asleep, dark,
one hand free, low patience for setup. Optimising for them.

**Also: the baby device.** Not a user — a fixed appliance. Set up once, plugged in,
pointed at the crib, ignored for months. Design goal is that nobody ever touches it
again.

**Not optimising for:**
- *Second parent / partner.* Real, and the architecture allows it, but a second
  subscriber is scope I'm cutting. Listed in what's-next.
- *Grandparents, babysitters, temporary carers.* Would need sharing and revocation —
  a whole permissions model.
- *The setup moment.* It happens once. I'll make it fast, but I won't spend build time
  polishing it at the cost of the 3am path.


---

## Trigger moment

Parent puts baby down, opens the app, walks out. Then: kitchen, shower, bed, or asleep
with the phone on the nightstand and the screen locked.

Two consequences that drive the whole build:

1. **The app is usually in the background.** Audio must survive a locked screen. This is
   the reason for native over web.
2. **Attention is near zero.** The app is being *listened to*, not looked at. Any
   information that matters has to reach the parent through sound, not the screen.

---

## Success

**Observable moment:** the parent leaves the room and does not come back to check.

**Would tell me it worked:** sessions run long (hours, not minutes); the parent doesn't
reopen the app repeatedly during a session.

**Would tell me to kill it:** parents keep checking anyway — either they don't trust it,
or it fails silently and they've learned not to.

---

## Assumptions

| # | Assumption | Conf. | How I'd validate | Cost if wrong |
|---|---|---|---|---|
| 1 | Audio matters more than video | High | Watch which one parents notice missing | Whole degradation model is backwards |
| 2 | Parent backgrounds the app / locks the phone during a session | High | Session telemetry: foreground vs background time | Native was the wrong bet; web would've been faster |
| 3 | Cross-network requires TURN relay (CGNAT blocks direct) | High | Test on mobile data in the spike — cheap, first thing | Gate 3 fails on the reviewer's network |
| 4 | Baby device stays plugged in and foregrounded | Med | Would need real usage; can't check here | Standby model breaks, need push wake |
| 5 | Silent failure is the worst failure mode | Med | Competitor review mining — App Store reviews of monitor apps are full of silent-disconnect complaints. Cheap, doable now | The loud-alarm decision is wrong and annoying |
| 6 | Phone camera is good enough in a dim room | Low | Test in an actual dark room | Video is useless at night — mitigated by audio-first |

**#3 is the only one I can validate in the time available, and it's the one that decides
a gate. Doing it first.** The rest I'm deciding now and would instrument in a real
product.

*#3, validated 2026-07-31: parent phone on cellular with Wi-Fi off, baby device on Wi-Fi,
live audio and video both directions. Switching the parent off Wi-Fi mid-session recovered
on its own with no user action. What I deliberately can't claim is that the media was
relayed — the managed path doesn't expose ICE candidate types, which is a cost I named in
the transport decision. So the gate is proven; the mechanism behind it is the SDK's word,
not my measurement.*

---

## Constraints

- **Hardware:** no IR — phone sensors have an IR-cut filter, and Apple doesn't expose the
  TrueDepth IR feed. True night vision is impossible. Not faking it.
- **iOS:** background execution is restricted. Audio background mode is the only reliable
  way to keep a session alive.
- **Network:** carrier CGNAT means direct P2P usually fails across networks. TURN is
  mandatory, not optional.
- **Time:** one weekend. Brief says 4h net; real scope is more. Cutting accordingly.
- **Brief:** no mocks, no fake streams, no stub APIs. Everything demonstrated is real.

---

## Decisions

**Native iOS (Swift/SwiftUI)** — not a PWA, not Expo.
A monitor that goes silent when the parent locks their phone isn't a monitor. iOS
background audio closes that gap; a web app can't. Cost: slower iteration, build tooling,
iOS-only.

**Transport: managed WebRTC platform (LiveKit Cloud SFU)** — not hand-rolled peer-to-peer.
**Final.** A bounded raw-WebRTC spike was planned and deliberately dropped: its best
outcome — raw working between my two phones, on my two networks — couldn't answer the
only question that matters, which is whether hand-wired ICE survives networks I can't
test. A spike that can only raise confidence in the losing option isn't worth its
evening. Transport stays wrapped in one service, so raw remains a one-file swap if the
calculus ever changes; an alternative that cheap to revisit doesn't need a spike to be
rejected.

*The frame:* both paths are WebRTC — the choice is which risk I own. The build has a
fixed risk budget. Raw spends it on NAT traversal: undifferentiated plumbing, not what's
graded, and worst of all untestable from here — it fails first on the reviewer's network,
not mine. The SDK spends the same budget on degradation, recovery and trust, which are
the graded parts.

*Why this is right for production, not just for a deadline:* WebRTC and managed cloud
aren't opposites — WebRTC is the media stack, the topology is a separate choice. Products
in this category run WebRTC over managed infrastructure, not P2P. And the scale shape here
isn't broadcast: it's one camera → one or two viewers, repeated thousands of times.
Independent small sessions, geographically routed. That's an operations problem that
managed infrastructure exists to solve.

*Why this is right for a weekend — the arithmetic:* the brief prices the build at 4 hours
net. Raw transport is realistically 6–10 hours before any product work exists — the floor
alone exceeds the entire stated budget, and its fat tail (one bad ICE failure mode) has no
ceiling. The SDK is ~1 hour to two-device A/V. Even stretched to a full weekend, every raw
hour is subtracted from the product layer, which is the layer being evaluated.

*What it costs, stated plainly:*
- **Privacy.** Media transits a third party, encrypted in flight but decryptable there.
  Weaker than "video never leaves the two phones."
- **Local resilience.** With an SFU, "same Wi-Fi" still goes out to the internet and back.
  Router up but internet down → it fails where P2P wouldn't. Real gap for a monitor.
- **Granularity.** I react to a coarse quality signal rather than my own packet-loss
  thresholds. The audio-first requirement is still met; the intermediate rungs are the
  SDK's, not mine.

*Rejected: raw WebRTC (own signaling + managed TURN).* Would give true P2P, full
`getStats()` access, and an unqualified privacy claim. Rejected on time risk, not on
merit — and the privacy and locality gaps it would have closed are both fixable (below)
rather than inherent.

**How I'd close both gaps in production:**
- *Privacy* → end-to-end encryption above the SFU (insertable streams / SFrame). Server
  forwards packets it can't read. The key-exchange problem is already solved by this
  design: **the pairing QR is a private channel that exists only physically in the room**,
  so it carries the key material. Server never learns how to decrypt. Residual: metadata
  still visible.
- *Locality* → local-first path. Devices discover each other over Bonjour/mDNS on the LAN
  and connect directly; fall back to cloud only when they can't. Survives an internet
  outage and lowers latency at home. For the no-router case (hotels, travel cots), Apple's
  peer-to-peer Wi-Fi via `NWParameters.includePeerToPeer`.
  *Not Bluetooth* — ~10m range through walls, insufficient bandwidth for video, and iOS
  doesn't expose phone-to-phone audio streaming. Wrong tool.
- *Standby* → separate lightweight control channel (MQTT-style) so the baby device holds a
  cheap connection, not a media one, and media spins up on wake.

**Device identity + QR pairing** — not accounts.
The brief lists full auth as not required and *does* require real pairing between two
devices. What matters is which phone watches which phone, not which human holds it. A
baby can't log in — so nobody logs in. Cost: no cross-device account recovery.

*The misconception this avoids:* a shared account does not remove the need for a
connection. An account only answers **which two devices belong together** — the video
still has to travel between them, which still needs signalling and relay. Pairing method
and transport are separate problems, and solving the first has never solved the second.
Sign-in would have added a login screen, a password reset and two hours, and left the
actual hard part exactly where it was.

**Pairing token in the QR, 60s expiry, rotating** — not the device ID.
A QR that encodes the device ID directly is a permanent open door into a nursery for
anyone who ever photographs the screen.

**Device ID in Keychain** — not UserDefaults.
Survives delete-and-reinstall. Pairing that outlives a reinstall is a real quality
difference.

**Baby device runs foregrounded and plugged in** — not push-woken.
That's how people actually use an old phone as a monitor. PushKit would work but Apple
requires PushKit apps to report to CallKit, which shows a phone-call UI for a baby
monitor — wrong UX and review risk. Conscious simplification; silent push wake is in
what's-next.

**Rear camera by default.**
Better sensor, better low light. Low light is the entire problem in a nursery.
Switchable.

**WebRTC data channel for all control and telemetry.**
START/STOP/SWITCH_CAMERA/NIGHT_MODE one way, BATTERY/CHARGING/errors the other. Decided
upfront rather than bolted on, so control has a real home and no server round trip.

**Transport wrapped in one service.** Views never import LiveKit.
The raw-vs-managed call was close. If every screen imports the SDK, that choice is welded
in; behind one `TransportService` it stays a one-file swap. Costs almost nothing now,
costs a rewrite later. Rejected: calling the SDK directly from views, which is faster to
write and much more expensive to reverse.

**Degradation policy is a pure function** — quality in, level out. No SDK calls, no view
code, no side effects.
This is the one piece where being wrong is expensive and can't be verified by looking at
the screen. Isolated, it's testable without mocking anything. Rejected: embedding the
thresholds in the transport service, which is fewer files and untestable.

**State machine driven by the SDK's connection quality signal, with hysteresis.**
A connection can report "connected" while nothing actually arrives, so the state machine
tracks whether media is flowing rather than trusting the connection flag alone. Hysteresis
because a UI that flickers between states on every blip destroys exactly the trust this
product needs — bad conditions must persist before declaring degraded, good conditions
must persist longer before recovering.
*Note: managed transport exposes a coarser signal than raw packet-loss numbers. Same
states, same behaviour, less granular input. Named as a cost in the transport decision.*

**Audio-first degradation.** Video quality reduces, then video stops entirely, audio
continues, and the parent is told why. Audio is ~30kbps; if that can't survive there is no
connection at all. Video is unpublished rather than the session being torn down, so it can
return the moment conditions allow — no reconnection, no gap in audio.

**Low-light mode, honestly labelled** — no fake green night vision.
Lower framerate + higher ISO + locked exposure + contrast lift. Also a *bandwidth*
feature: sensor noise reads as motion to the encoder and burns bitrate, so reducing noise
protects audio. Faking IR would be exactly the kind of thing "no mocks" is testing for.

**Talk-back is in.**
Cheap on managed transport — the parent is already a participant, so publishing a mic
track is one call. The main cost is the parent's `AVAudioSession` category, which has
to be decided before the media pipeline exists, so it's decide-now-or-retrofit-later.
Two smaller costs, named so they don't bite: `.playAndRecord` routes output to the
*earpiece* by default — set `.defaultToSpeaker` or the monitor whispers into nobody's
ear — and the parent side now triggers a mic permission prompt, so it needs a real
`NSMicrophoneUsageDescription` too. It's
also the feature that acts directly on the success metric: a baby settled by a voice
without the door opening is the difference between monitoring and intervening. Rejected:
cutting it on risk — that reasoning belonged to the peer-to-peer path, where two-way audio
complicated connection setup. It doesn't here.

**Loud failure on real disconnection** — extending their "Silent Recovery > Loud Errors"
principle, not overruling it.
Their principle is about transient blips, and I agree: silent retry with backoff, last
frame held dimmed. What it doesn't address is terminal failure. A monitor that dies quietly
is worse than no monitor, because the parent has already stopped listening. Silence is the
failure mode, not the fix.

Two implementation constraints this creates, both non-obvious:
- **The alarm must survive stream death.** Background audio keeps the app alive *because
  it's playing something*. When the connection dies there's nothing to play, and iOS
  suspends the app — so the alarm never fires. The audio session has to stay continuously
  active from session start, rendering silence when no stream is present. **Verify on
  device with the screen locked before claiming this behaviour anywhere.**
  *Verified 2026-07-31, two iPhones: locked parent phone, baby device into airplane mode.
  Chime at 30s and siren at 60s both fired — and they fired with the explicit session hold
  switched **off**, which is the interesting part. The reason is that the spike published a
  mic track on the parent side too, and LiveKit keeps `AVAudioSession` active while any
  local or remote track exists. So the "render continuously" requirement was met by
  accident. Press-and-hold talk-back removes that accident: the parent will not hold a mic
  track all night. **The explicit hold stays** —
  `AudioManager.acquireSessionRequirement(…)`, held for the session. *(The requirement
  named here on the day was `.playbackAndRecording`. It shipped as `.playbackOnly` —
  amended below.)*
  Still untested: the parent losing its **own** network rather than the baby dying. There
  the SDK tears its session down, and whether the alarm survives is an open question.*
  *Closed 2026-08-02, slice 5: it survives — locked parent phone, own network killed from
  the lock screen; the escalating chimes and the siren all fired on schedule. Not by
  accident this time: the alarm controller plays a looping buffer of literal zeros for the
  whole session, because an active-but-idle audio session is still suspendable and the
  SDK's engine is exactly what stops playing when the room dies. "Renders silence" is
  implemented as actual playback, not as a held session.*
  *Amended in slice 3 on 2026-08-01, recorded here 2026-08-04: **the hold is
  `.playbackOnly`, not `.playbackAndRecording`.** A `.playAndRecord` session activated
  before the microphone permission exists can leave WebRTC unable to start its
  VoiceProcessingIO unit — one unit doing playback and capture together — and the symptom
  is silence with no error anywhere. The parent joins Home before it has ever asked for the
  mic, so that is the normal path, not an edge case. Nothing above weakens: `.playback`
  ignores the silent switch exactly as `.playAndRecord` does, so the alarm's bypass stands,
  and the SDK registers its **own** recording requirement the moment it enables capture —
  so the session upgrades to `.playAndRecord` when a mic track is actually published and
  not a second earlier. Recorded three days late, which is the point worth keeping: the
  code had been right since slice 3, and this entry went on presenting the spike's
  requirement as the shipped one. (PLAN's slice-1 list names `.playbackAndRecording` too
  and is correct to — that is genuinely what slice 1 ported.) The check that would have
  caught it is reading the call site rather than the decision that preceded it.*
- **The threshold must be long enough that Wi-Fi roaming never triggers it.** A false siren
  at 3am trains the parent to disable the alarm — which is precisely the kill metric.
  Starting values: soft chime after 30s interrupted, full alarm at 60s. Roaming re-paths
  in ~5–15s and SDK reconnection cycles sit inside that too. Tune on device.
- **`.playAndRecord` (the category talk-back already requires) ignores the silent switch —
  but nothing overrides media volume at zero.**
  A parent who watched a video quietly before bed has silently disarmed the alarm. So:
  volume check at session start, warn below a floor. Same principle as "a muted monitor
  must never look identical to a connected one."

**The siren is opt-out; the chime is not.**
Extends the loud-failure decision, doesn't weaken it. There are contexts where an
escalating siren is wrong from the start — baby sleeping in the parent's room, a partner
asleep beside the phone — and a parent in those contexts otherwise has exactly one escape:
not running the monitor, which is the worst outcome available. So Settings gets one
toggle, "Escalate to siren", default on; off replaces the 60s siren with the chime
repeating until the outage ends. The chime has no off switch: a fully silent death is the
kill-metric failure mode, and no setting may be able to recreate it. The per-outage
controls (tap-to-silence, hold-to-stop) already cover the annoyed-at-3am case, so this
setting exists only for deliberate, decided-while-awake contexts. Rejected: a full alarm
opt-out ("chime off too") — that tier re-creates silent failure and would need a
permanent "alarm off" warning on every screen to be honest; not worth building a mode
whose only honest presentation is a warning about itself.

**Dark only. No light mode, no follow-the-system, no setting.**
*Superseded the original three-way appearance setting on 2026-08-02 — see "Changed my
mind".* The design was dark-first from the research onward — not dark-mode-as-afterthought
— and the trigger moment is a dark room at night. Following the iOS system appearance would make the 7am kitchen look right at the
cost of a light-mode flash at 3am, and 3am is the moment that matters. Going further and
removing the choice altogether costs one preference and buys an app with one appearance
to design, check and defend.

*What it costs, stated plainly:* a parent who prefers light interfaces cannot have one,
and the app ignores a system-wide setting, which is a platform-convention violation
rather than a bug. Both are accepted: this is a product used with the lights off, and a
half-designed light mode would be the worse answer to the same question. Not permanent —
it is listed as a thing to build properly rather than a thing rejected.

*Rejected:* following the system by default (platform convention, optimises for the wrong
hour), and keeping the setting with a minimal light pass (ships a second appearance
nobody has designed, which is a promise the screens can't keep).

**Quiet Design: one moving thing, and stillness means failure.**
Decided 2026-08-02, after the core was green. The app was correct and undesigned — no
colour tokens, no type scale, system blue on everything, and seven banners able to stack
on the one screen that gets read half asleep. The pass is built on three rules.

*One: the Pulse carries the state ladder, not text.* A soft ring, breath period 4s at rest,
amplitude riding the real received audio level, colour from the state machine — and
**completely still when nothing is arriving**. It is the only continuous animation in the
app, which is what makes the rule legible: nothing else moves on its own, so a frozen
screen can mean exactly one thing. It is honest by construction rather than by promise —
it runs on the same byte flow the machine reads, so it cannot show a baby sleeping
peacefully while the connection is dead. Rejected: an ambient "alive" animation on a timer,
which would look identical and would be the precise lie this product exists not to tell.

*Two: icons for controls, words for consequences.* Everything the parent *does* loses its
label. Everything that reports what *happened* keeps its words and gets bigger. Rejected:
the pure icon-only reading of the brief — SPEC's state table is a test contract and its
copy is an instruction ("check it's plugged in"), which no glyph delivers. A monitor that
makes you *interpret* a symbol at 3am has moved work back onto the person it exists to
relieve.

*Three: lavender is the only colour that means "touch me".* It appears nowhere in the state
ladder, so it can never be misread as a warning. Conditions are pastels — mint, peach, rose
— dimmed for a dark room, on a near-black ground tinted toward the accent rather than a
default grey. **Rejected: an amber accent — which my own design research had recommended,
in writing, for a real reason.** Red and amber light preserve night vision, so a parent
checking at 3am isn't flashbanged awake; that physiology is correct and it survives here
(nothing in this palette is blue-white). What the recommendation missed is that by the
time the palette was being chosen, amber already meant *degraded* in this app — so a
talk-back button would have been the same hue as "Reduced video quality", which is
ambiguity exactly where it is most expensive. A colour cannot mean "touch this" and "this
got worse" in the same product.

*What the pastels cost, and the rule that pays for it:* peach and rose are neighbours, and
at low brightness through half-open eyes hue alone will not separate "video got worse" from
"your baby is unreachable". So colour is never the only channel — those two states differ
in glyph and in motion as well (degraded keeps breathing; interrupted stops dead), and only
one of them makes a sound. The same redundancy covers colour-blindness for free, which is
why it is a rule rather than a mitigation.
*⚠ closed on device 2026-08-02: peach and rose read as distinct — "Silenced — still
disconnected" against "Baby device is offline" were told apart at a glance. The palette
stands; the redundancy rule stays anyway, because it is what makes it survive a colour-blind
parent and a Reduce Motion setting, neither of which that test exercised.*

*Scope discipline:* presentation only. The transport, the state machine, the degradation
policy, the alarm machine and the capture-health policy are device-verified and unit-tested,
and a design pass is not allowed to quietly un-verify them. The one piece of new logic is
the banner queue — which of seven simultaneous messages a parent sees, and in what order —
and it is a pure function with tests, for the same reason the other three are.

**Guided Access is recommended and reported, never required or enforced.**
Decided 2026-08-03. The nursery phone being swiped out of the app is a real way monitoring
ends quietly, and iOS already solves it: Guided Access locks a phone to one app, works on
every app with no code, and needs nothing from us. So the honest shape of this "feature"
is that it adds **no capability at all** — two lines on the camera/mic check screen
explaining it, one status line on Standby, one diagnostics token. The protection is iOS's;
the app teaches it and confirms it took.

*Rejected: making the app enforce it.* `UIAccessibility.requestGuidedAccessSession` exists,
but it is Autonomous Single App Mode — it needs a supervised device and an MDM
configuration profile naming this bundle, and fails silently on a phone anyone owns.
Enrolling the nursery phone in device management to run a baby monitor is not a product.

*Rejected: blocking Confirm until it is on.* Two reasons, and the second is the real one.
The app can't tell the difference between "not set up" and "set up but not triple-clicked
yet", so the gate would be unpassable half the time — and more importantly, an unattended
nursery phone that refuses to monitor until an accessibility setting is right is a worse
failure than an unlocked one. Same rule as the check screen not being a per-launch gate.

*What it costs, stated plainly:* a parent who never reads the check screen never learns
this exists, and the app looks like it is doing something it isn't. The second is the
reason the copy says "Turn on Guided Access in iOS Settings" rather than anything in the
imperative voice the app's own controls use.

*What it explicitly does not cover:* iOS taking the app away by itself — memory pressure,
thermal, a crash, a reboot. Guided Access does not survive a reboot either. Those remain
the capture-health policy's job, and the parent still gets "Camera problem on baby device
— audio still live". This is defence in depth in front of that, not a replacement for it.
It is also the cheapest available mitigation for assumption #4 (*baby device stays plugged
in and foregrounded*), which is the only Medium-confidence assumption in the table.

**Role change unpairs first. Reinstall persistence stands. No reset button.**
Decided 2026-08-03, surfaced by TestFlight testing: a fresh install remembered its role,
and Settings' role switch changed the role locally while the pairing record lived on —
so the other phone stayed paired to a device now claiming a different role. Two babies,
one pairing, and SPEC had been carrying this as an open question since slice 11a.

Three calls, made together:
- *Role change deletes the pairing before it changes anything.* A pairing is the claim
  "this phone is the baby, that one is the parent"; a role change falsifies it, so the
  record cannot survive the change. On a paired device the switch sits behind a
  confirmation and runs the full unpair (server row, `UNPAIRED`, session stop) first —
  and if the unpair fails, the role stays. The unpaired screens get a quiet role link
  with no confirmation, because they have nothing to strand — without it, the second
  phone of a role swap was a dead end.
- *Keychain persistence across reinstall is not a bug.* It read as one during testing —
  a fresh install skipping the role screen is surprising to a tester who reinstalls
  daily. But the tester's surprise is the parent's feature: an app update or an iOS
  offload must not send someone into the nursery to re-scan a QR. "Pair once, never
  again" is the decision already made above; the role rides with it.
- *No separate "reset this device" button, and no remote role flip.* The paired
  role-change flow already is the reset — after it, the phone is unpaired, at the role
  picker, and every setting is a safe default. And one phone never rewrites the other's
  identity: the peer learns it was unpaired (a fact) and chooses its own role, by the
  hands actually holding it. Rejected: wiping on reinstall (breaks the feature above to
  serve a testing habit) and a synchronized swap (remote-controls a device designed to
  never be touched).

*Verified on device 2026-08-03, same day, two phones: the confirmation's cancel path,
both phones unpairing with the peer falling back within ~1s, a complete role swap
ending paired in swapped roles, and — the invariant under test — a role change with
the network off refusing to change anything. TESTS `SETT-05`–`05c`.*

**The interrupted state keys off absent media, not connection status.**
"Nothing is arriving" covers network failure, baby-app suspension, thermal kill, and a
FaceTime call taking over the baby device — all with one rule. Keying off the connection
flag would only catch the first.

**"Baby device offline" is a product state, not an error.**
Parent opens the app and the baby device isn't connected — server reachable, peer absent.
Different cause than a dropped session, different parent action ("go plug it in" vs
"wait"), so it's a distinct state, not a variant of reconnecting or interrupted.

**Baby device stops publishing when nobody is watching.**
No subscriber for ~2 minutes → camera and mic unpublish; the room stays joined and media
republishes the moment a parent arrives. One rule covers battery, bandwidth, and the
privacy smell of a hot camera with no viewer — and its inverse drives the "someone is
watching" indicator: publishing with a subscriber present = live. Rejected: publishing
around the clock because the device is plugged in anyway — simpler, but indefensible
under "Privacy First". Note: capture ≠ publish — local mic capture keeps feeding
on-device analysis (cry detection, if built) while unpublished; only transmission stops.

*Amended after building it, 2026-08-01 — two changes, both forced by devices:*
- **An explicit STOP unpublishes at once**, rather than starting the 2-minute clock. The
  clock was protecting against a parent restarting quickly, which costs one button press;
  what it actually bought was two minutes of hot camera with nobody watching. The 2 minutes
  stays for watchers that *vanish* — crash, dead network, out of range — where stopping
  immediately would fight a parent that is only reconnecting.
- **"Nobody is watching" cannot be asked of the SFU.** The managed transport exposes no
  publisher-side subscriber count, and — measured — it takes ~20s to drop a force-quit
  client from the participant list, sometimes never. So `START` is a **lease**: the parent
  renews it every 5s and the nursery forgets a watcher that stops renewing (tightened from
  20s/45s on device 2026-08-02 — the indicator lagged a lost parent by most of a minute,
  and an indicator that can lie that long isn't the trust feature it claims). The camera
  guarantee is then ours, not the platform's, which is the right place for it given the
  claim it backs. This is the same class of cost as the coarse quality signal named in the
  transport decision: managed infrastructure answers fewer questions than raw would.

**Opus DTX stays on, verified against the interrupted detector.**
DTX stops transmitting during silence — most of the night — which brushes against "no
bytes for 3s = interrupted". Opus emits comfort-noise keepalives well inside that window,
but a feature that fires an alarm doesn't run on "probably": spike check — quiet room,
60 seconds, watch the byte flow. If keepalives don't show reliably, DTX turns off and a
continuous ~30kbps stream is the accepted cost.

*Checked 2026-07-31, two iPhones in separate quiet rooms: received audio held at
113–174 bytes/s throughout, never zero. That's roughly 4% of the ~3.75kB/s a speech stream
costs, so DTX earns its keep overnight, and the gaps stay far inside the 3s interrupted
window. **DTX stays on.** Note the methodology trap this nearly walked into: two phones in
one room feed each other's speakers, so there is no silence, DTX never engages and the test
passes for the wrong reason. Separate rooms, or the check is worthless.*

**Session tokens are long-lived; pairing tokens are not.**
The QR pairing token expires in 60s. The LiveKit session token is issued for ~24h — a
session must survive the whole night, and a token expiring at 3am is a self-inflicted
false alarm. Conscious simplification: production issues short tokens with a refresh flow.

**The device UUID is the bearer credential.**
The token server trusts the UUID it saw at registration; anyone holding the server URL
plus a paired device's UUID could mint a room token. UUIDs aren't guessable and never
appear in the QR, so this holds for a weekend. Conscious simplification, named:
production signs token requests with a per-device keypair, public key stored at pairing.

**Pairing persists; media never does.**
Pairing has to survive — "pair once, never again" is the product decision, and a monitor
that needs a code every night fails at 3am. Beyond that, a session event log (start, end,
disconnects, degradations) is optional: history isn't a requirement, it's a mockup. If it
gets built, it's because it makes *"we store events, never video"* concrete rather than
because the screen was on a slide. No recording, no frames, ever.

*Outcome, recorded 2026-08-03: it was never built, and the sentence above had the argument
backwards.* See "Changed my mind". The server stores devices, pairings and pairing tokens
— three tables, nothing else. What persists is which phone watches which phone.

**Stretch tier — decided, ordered, flagged if unbuilt.**
Built only after the core and the committed additions are green and tested. In order:

1. *Live Activity + Dynamic Island* — session state and audio level on the parent's lock
   screen. The trigger-moment analysis says that's where the parent lives (phone locked,
   nightstand). Background audio keeps the app alive, so ActivityKit updates locally —
   no push infrastructure needed. Highest wow per hour.
2. *Night summary* — morning card: session length, disturbances, longest quiet stretch.
   **Would have to build the event log first** (cut — see "Pairing persists; media never
   does"), so it is the most expensive item on this list, not the cheapest. That cost is
   the reason it never got close.
3. *Picture-in-picture* — parent watches while using other apps. Real monitors have it.
   Medium SDK-integration risk; first to cut on slippage.
4. *E2EE* — 2h hard timebox, feature-flagged. LiveKit ships it; the pairing QR already
   solves key exchange. Lands → the biggest limitation becomes the headline. Timebox
   blows → the attempt itself is write-up material.

Rule: anything not built is flagged honestly in NOTES (limitations / Q5), never
half-shipped. None of these may threaten the gates or the demo video.

---

## Not building

- **Auth / accounts / billing** — brief says not required; device pairing covers it
- **Push notifications** — needs APNs setup; means no alert when the parent isn't in the
  app. Real gap, first thing I'd add
- **Multiple parents** — the SFU fans one publisher out to any number of subscribers, so
  two parents *watching* costs nothing. What it actually costs is **revocation**:
  replacement works today because the room id changes on every pair, which strands the old
  parent's 24h token instantly. A shared room kills that mechanism, so removing a parent
  would need `removeParticipant` plus shorter tokens with a refresh flow — the
  simplification already named under session tokens. Deferred on *that*, not on fan-out.
  It also forces the unpair flow still open below. Reassessed 2026-08-01 while testing
  pairing replacement on device: ~2–2.5h if built, and no more expensive later than now —
  every per-parent module (state machine, alarm, degradation ladder) describes one link
  and is indifferent to how many parents exist. Slice 3 is shaped so it stays that way.
- **Recording / playback** — privacy cost, storage cost, no clear job
- **Full test coverage** — brief says not required. Testing the state machine and
  degradation ladder only: pure logic, expensive to get wrong, impossible to eyeball
- **Sharing with grandparents / carers** — needs a permissions model
- **Android** — one weekend, one platform
- **App Store readiness** — TestFlight only

**Order I'd add them:** push notifications → second parent → sharing.

---

## Open questions

- ~~Talk-back in scope?~~ **Closed: in.** Nearly free on managed transport, and the
  audio session decision can't be deferred.
- ~~Cry detection in scope?~~ **Closed: conditional stretch.** Builds only if everything
  else is green and tested; otherwise it's Q5 material. No planning ambiguity, no promise.
- ~~Low-light mode: manual toggle or auto brightness detection?~~ **Closed: manual.**
  Auto-flipping the video at 3am reads as a glitch; predictability beats one saved tap.

---

## Changed my mind

- **Baby unpublish: one rule → two.** I specced a single "no subscriber for 2 minutes"
  timer and defended it as second-parent-safe. On device the two cases turned out to be
  different questions: a parent that *says* it stopped is certain, a parent that merely
  went quiet is not. Splitting them keeps the multi-parent shape and stops the camera
  loitering after a deliberate Stop. Caught by watching the nursery phone rather than by
  re-reading the spec — the countdown looked wrong on screen long before it read wrong.
- **Battery warning: one shape → two.** I specced 20% as a single ping and 10% as a ping
  every five minutes, and heard it on device before believing it. Two things were wrong.
  The levels sounded identical, so the escalation carried no information; and five minutes
  is the wrong cadence for a phone with hours left — it is nagging, and nagging is the same
  failure mode as a false siren, just quieter. Now 20% reminds every twenty minutes and only
  under 7% — roughly the last twenty minutes of a phone — does it repeat every five. I asked
  for a recommendation on the low interval rather than taking my own first number, then
  confirmed it by sitting through it. Also: no warning at all while the nursery phone is
  charging, because a battery climbing back up is not a battery about to end monitoring.
- **Appearance: three choices → one.** I specced Dark / System / Light and defended it as
  "light must actually be designed, not merely un-forced". Building the design pass is
  what showed the setting had never earned its keep: every screen was drawn for a dark
  room, the light values were a mechanical inversion nobody had looked at on a phone, and
  keeping them meant maintaining a second appearance that only existed to satisfy a
  toggle. The setting is gone, the palette is flat dark, and light mode is now something
  to build deliberately rather than something already half-shipped. Caught by asking what
  the light pass was actually *for* — the honest answer was "the settings screen has
  three options in it".
- **Talk-back: publish on first press → publish muted at session start.** I specced "the
  first press publishes the track" and called it one renegotiation per session, which it
  was — but the renegotiation plus the baby's subscribe takes long enough that the first
  press's words vanished into it. TestFlight found it in one sentence: "the first press
  doesn't work, the second does." The renegotiation now happens at Start, muted, while
  nobody is talking, and every press is an unmute. Caught by using the feature cold
  rather than in a test sequence that always pressed twice — the old LIVE-10 never
  distinguished the first press from a later one, which is exactly how it survived
  eleven slices. Fixed and device-verified same day, 2026-08-03.
- **The event log: "would make the privacy claim concrete" → storing nothing is the
  stronger claim.** I argued a session event log would earn its place by turning *"we
  store events, never video"* into something checkable. It was specced cuttable, the
  budget rule cut it, and only when I went to write the claim down did I notice the
  argument had been backwards the whole time: an empty `session_events` table proves
  nothing a reviewer can't already see, while *no session tables at all* means the server
  holds no record that a night ever happened. Less to build and less to defend. Caught by
  writing the sentence out against the actual schema instead of against the plan — three
  documents had already gone to press claiming events were stored, which is a claim this
  app of all apps cannot afford to get wrong. Fixed 2026-08-03.
- **Talk-back: cut → in.** Cut by default when the plan assumed peer-to-peer, where
  two-way audio complicated connection setup. The transport decision changed its price to
  one published track plus an audio-session category — the cut's reasoning died with the
  architecture it belonged to. Caught by re-checking the *why* behind the cut, not just
  the *what*.
