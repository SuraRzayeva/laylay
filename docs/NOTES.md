# Submission Note

Laylay — a two-role iOS baby monitor, built over one weekend. The brief's five questions, short.
Full detail is in the repo: [`decisions.md`](./decisions.md) (why), [`SPEC.md`](./SPEC.md) (what),
[`PLAN.md`](./PLAN.md) (build order), [`TESTS.md`](./TESTS.md) (test plan) and the
[README](../README.md) (how to run it).

---

## 1. What did you build, and why?

Baby and Parent in one app. Real pairing between two phones, real camera and mic, live audio and
video on the same Wi-Fi and across separate networks. On TestFlight. Nothing is mocked.

The idea underneath it: a monitor exists so a parent can stop listening. They aren't checking on
it, so a failure they can't hear is worse than no monitor at all.

Most of the time went into reliability rather than features. Media that arrives on any network.
State based on bytes actually arriving, not on what the connection reports. Audio-first
degradation, so video drops and audio survives. Recovery without a tap. Nothing to touch at 3am.

Three decisions did most of the work.

- **Background audio.** The phone is locked all night, so audio, state tracking and the alarm all
  run with the screen off. A monitor that goes quiet when the phone locks is not a monitor.
- **Managed WebRTC rather than hand-rolled peer-to-peer.** Both are WebRTC. The question was which
  risk I'd rather have, and hand-rolling spends the build on NAT traversal, which fails first on
  the networks I can't test, like yours. It costs me three things. Media passes through a third
  party. Two phones on the same Wi-Fi still go out to the internet. And I react to a coarse quality
  score instead of packet loss. All three are in Q5.
- **Loud failure when the connection is really gone.** This extends your "Silent Recovery > Loud
  Errors", it doesn't replace it. Blips still recover quietly. But a monitor that dies silently is
  worse than no monitor, because the parent has already stopped listening. Beeps at 30, 45 and 55
  seconds, siren at 60. That sits well above Wi-Fi roaming, which takes 5 to 15 seconds. One false
  alarm at 3am and a parent turns the alarm off for good.

---

## 2. What did you intentionally not build, and why?

- **Push notifications.** The real gap. No alert when the app is closed, and the nursery phone has
  to stay foregrounded and plugged in.
- **Accounts and auth.** What matters is which phone watches which phone. A baby can't log in, so
  nobody logs in.
- **Multiple parents.** Adding a second one to watch is nearly free. Taking one away later isn't,
  and that needs shorter tokens with a refresh flow.
- **Recording and playback.** No media is written anywhere, ever.
- **A session event log, and any history with it.** I'd planned it to make "we store events, never
  video" concrete, then decided storing nothing said it better. I'd add it later, to show parents
  something useful about how the night actually went.
- **A stop button on the nursery phone.** A tap there ending monitoring silently is the failure
  this product exists to prevent.
- **The stretch tier** — Live Activity, night summary, PiP, E2EE. The core took the time, so none
  of it exists.
- **Any AI inside the app.** I used it hard to build this and put none of it in the product.
  Everything a parent relies on here is a rule I can write down and test. Three seconds without
  bytes means the connection is gone. Ten more seconds of a poor link and video stops to protect
  the audio. A model would hand me a probability instead, and when it is wrong it is wrong quietly,
  which is the failure this whole product exists to prevent. The one job worth a model is in Q5,
  hearing a baby stir, and that adds something no rule can do rather than replacing something that
  already works.
- **Broad test coverage.** Ninety-six unit tests cover the seven things expensive to get wrong and
  impossible to check by looking: the state machine, the degradation ladder, the alarm, capture
  health, battery warnings, the banner queue, the loudness watch. The rest I ran by hand on two
  phones ([`TESTS.md`](./TESTS.md)).

---

## 3. Where did AI help you concretely?

Every document in `docs/` was written by the agent. Every decision in them is mine. It interviewed
me one question at a time. Ask an agent to decide and you get something plausible and average that
you're then anchored to. Ask it to interrogate and it makes you answer what you were avoiding. Then
`decisions.md` → `SPEC.md` → `PLAN.md` → one slice per session, each closing with a checklist for
me to run on two phones.

It was worth most when I made it check something instead of answering from memory. It read the SDK
sources rather than remembering them, and that is where the call that holds the audio session open
turned out to be. The alarm needs it and no tutorial mentions it. It also worked out why the alarm
would survive a dead stream before I tested it, which is that iOS keeps a backgrounded app alive
because it is playing something, so the app plays a loop of silence all night. And it checked
something I would have assumed, searching the SDK for call-interruption handling and finding none,
so the transport had to do that job itself.

Also: every screen, endpoint and test suite typed faster than I could.

---

## 4. Where did you deliberately correct, stop, or ignore AI?

- **The tests passed and measured nothing.** Every byte counter read zero, because a stats flag is
  off by default. The screens all looked right, and I nearly wrote "alarm verified" into
  `decisions.md`. I only caught it by reading the numbers instead of the pass or fail. Zero bytes
  while we could clearly hear each other is impossible.
- **It named a cause before anyone had reproduced the bug.** A flat audio meter got "the dB scale
  is wrong". It wasn't. Tracks were being compared by memory address, and a later track can reuse
  one. Now I treat any explanation that arrives before the steps to reproduce it as a guess.
- **It kept fixing things on theory.** Twice it changed the code to match an explanation and the
  symptom didn't move. I told it to stop changing behaviour and add logging instead, and the next
  run gave me the answer. The same rule ended a stuck-video hunt after four rounds on the phones.
  Revert the guesses, keep the logging, write down what we actually know instead of shipping a
  fifth attempt.
- **My own spec was the bug.** I'd written that the parent's mic turns on the first time they press
  talk-back, and the AI built exactly that. But turning it on takes a second or two, so the words
  you say on that first press go out before there is anything to carry them. Let go, press again,
  and it works. My test plan never said "press it once, cold, and speak", and in testing you press
  that button constantly, so it survived eleven rounds. Now the mic goes on muted when the session
  starts and every press is just an unmute.

---

## 5. What would you build next with 1–2 experienced engineers?

- **Let the nursery phone sleep.** Right now it stays awake with the app on screen, because that's
  the only way it hears the parent start. Instead it sits locked and closed. The parent starts
  watching, a notification wakes it, the camera comes on. Nobody touches the nursery phone. Those
  same notifications are what reach a parent who doesn't have the app open.
- **A local-first path.** Two phones in one house currently go out to the internet and back, so a
  working router with a dead connection fails, which is exactly when a monitor should work. Find
  the other phone on the LAN over Bonjour and fall back to the server. Cheaper at scale too, and
  the privacy win comes free.
- **End-to-end encryption above the media server.** Key exchange is normally the hard part. This
  design already solved it, because the pairing QR only exists physically in the room, so it can
  carry the key.
- **Tell the parent the baby is waking up.** Today the app can only say a sound was loud. It can't
  tell a baby from a truck outside. The nursery phone should listen for stirring, the rustling and
  whimpering that come before a real cry, and send that whether or not anyone is watching. A few
  minutes of warning is what turns a baby you can settle into a baby who is properly awake.

---

## Known limitations

The simplifications, stated here rather than left to be found. Each one is a decision with a
cost, and the cost is named. Open *defects* are a different list and live in
[`TESTS.md`](./TESTS.md) under "Known open issues", so a parked bug is never re-reported as a
finding.

| Limitation | Why | Fix |
|---|---|---|
| Media passes through a third party, encrypted in flight but decryptable there | Managed WebRTC over hand-rolled peer-to-peer, on time risk — the full argument is in [`decisions.md`](./decisions.md) | End-to-end encryption above the media server, keyed by the pairing QR |
| Two phones on the same Wi-Fi still go out to the internet and back | SFU topology: all media is server-routed. A working router with a dead connection fails, which is exactly when a monitor should work | Local-first path over Bonjour, falling back to the server |
| The nursery phone has to stay foregrounded and plugged in | No way to wake it otherwise. PushKit would, but Apple requires PushKit apps to report to CallKit — a phone-call UI for a baby monitor | Lightweight control channel carrying commands only, media spun up on demand |
| No alert when the parent isn't in the app | No push notifications. The real gap | Same as above — the control channel is what makes push possible |
| Video is near-useless in a fully dark room | Physical: phone sensors have an infrared-cut filter, and Apple doesn't expose the TrueDepth IR feed. **No software can add infrared** | Hardware. Mitigated today by low-light mode, and by audio being the primary signal |
| Degradation reacts to a coarse quality score, not to packet loss | The managed transport doesn't expose the raw numbers. Same states, same behaviour, less granular input | Raw peer-connection access, or a provider that exposes finer stats |
| The token endpoint trusts the device UUID as a bearer credential | Weekend simplification: UUIDs aren't guessable and never appear in the QR | Sign token requests with a per-device keypair, public key stored at pairing |
| Session tokens live 24 hours | A session has to survive the whole night, and a token expiring at 3am is a self-inflicted false alarm. It costs revocation, which is why a second parent is deferred | Short tokens with a refresh flow — the prerequisite for adding and removing parents |
| No light mode | The app is dark only, by decision. The light values were a mechanical inversion nobody had checked on a phone | Design one deliberately, rather than shipping a half-designed second appearance |

**On night vision specifically:** I chose not to fake it. A green tint would imply hardware the
product doesn't have, and faking a hardware capability is exactly what "no mocks" is testing
for. Low-light mode instead drops the frame rate to gather more light per frame, with a gamma
then contrast lift. It is also a *bandwidth* feature — sensor noise reads as motion to the
encoder and burns bitrate, so cutting noise protects the audio.
