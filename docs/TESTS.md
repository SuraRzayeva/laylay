# TESTS

The manual test plan. Every screen, every state, every rule the app claims to follow —
with what should actually happen.

Written to be run against a TestFlight build on two physical devices. There is no
automated UI testing here by decision (`decisions.md`): the pure logic that is expensive
to get wrong is unit-tested — the connection state machine, the degradation ladder, the
alarm machine, capture health, battery warnings, the banner queue, the loudness watch —
and everything below is the part that can only be judged by a person with two phones in a
dark room.

---

## How to use this

**You need two iPhones**, iOS 16.6 or newer (the deployment target — 16.0 will not
install), both on the same build, plus a Wi-Fi network you can
turn off and a way to throttle a connection (Xcode's Network Link Conditioner, or just
walk out of range).

**Roles:** one phone is the **baby device** (stays in the room, sends camera and sound),
the other is the **parent device**. The app calls them exactly that, everywhere.

**Reporting:** each test has an id like `PAIR-03`. Report failures by id — "PAIR-03: the
old parent kept working for about a minute" is enough to find it.

**Conventions in this file:**

| Mark | Meaning |
|---|---|
| ⚠ | Report the result whether it passes or fails. These are the claims the product is built on. |
| ⏱ | The timing matters. A few seconds either way is fine; twice the stated time is a failure. |
| 🔇 | Do it with the parent phone **locked**, screen off. |
| 🐛 | Known open issue — expected to misbehave. Do not report unless it is *worse* than described. |

**Guided Access is worth setting up on the baby device before you start** (iOS Settings →
Accessibility → Guided Access, with a passcode). It is iOS's own single-app lock, it works
on any app, and this app neither turns it on nor needs it — it only explains it and reports
whether it is on. Tested by `BABY-19`–`BABY-23`. Leave **touch** and the **volume buttons**
enabled in the Guided Access options and **Time Limit off**: disabling touch kills
tap-to-reveal on the dimmed nursery screen, the volume buttons are how you fix the 25%
volume floor, and a time limit ends the session.

**Diagnostics are off by default.** Settings → Diagnostics → "Show diagnostics" turns on a
readout at the bottom of the main screens: connection state, byte counters, audio engine,
the room id. Turn it on when something fails and you want to say *why*.

**One rule that explains a lot of the expected behaviour below:** this app treats silence
as the enemy. Video failures are quiet, audio failures are loud. If you ever find a state
where sound has stopped and the app is not telling you, that is the most serious class of
bug in this product — report it however small it looks.

---

## SETUP — first launch

| id | Steps | Expected |
|---|---|---|
| `SET-01` | Fresh install, launch. | Role screen: two cards — mint **Baby device** ("Stays in the room. Sends camera and sound"), lavender **Parent device** ("Comes with you. Watches and listens"). Dark, spacious, no white flash on launch. |
| `SET-02` | Tap a role. | A success haptic. Screen advances immediately. The choice is permanent — no confirmation. |
| `SET-03` | Force-quit and relaunch. | Goes straight to the role's own screen. **Never asks for the role again.** |
| `SET-04` ⚠ | Delete the app, reinstall, launch. | Identity survives: the device is still known to the server and still paired if it was. This is the Keychain doing its job — "pair once, never again". |
| `SET-05` | Both phones: check the home screen icon. | A curled sleeping cat, lavender on near-black. Legible at icon size. |

---

## PAIR — pairing, re-pairing, replacement

| id | Steps | Expected |
|---|---|---|
| `PAIR-01` | Baby device, first launch after choosing the role. | "Getting a pairing code…" briefly, then a QR code on a white slab. Not "Registering this device". |
| `PAIR-02` ⏱ | Leave the QR screen open ~35s. | The code silently refreshes. Caption reads "The code refreshes every 30 seconds". No flicker, no reload spinner. |
| `PAIR-03` | Parent: "Not paired yet" → tap the scan button → point at the baby's code. | Lavender reticle. On success: baby shows a mint tick + success haptic and advances by itself within ~2s. Parent lands on its own next screen. |
| `PAIR-04` | Photograph the QR. Wait 90 seconds. Scan the photo. | **"Code expired — scan the fresh one on the baby device"**. A photographed screen must never be a permanent key into a nursery. |
| `PAIR-05` | Scan something that isn't a pairing code (any other QR). | A clear "not a pairing code" error with a "Scan again" button. No crash, no hang. |
| `PAIR-06` | Turn the parent's Wi-Fi and data off, then try to scan. | "Can't reach the service" style error with a retry. Not a silent failure. |
| `PAIR-07` | Parent: deny camera permission, then open the scanner. | "Camera access is off" with an **Open Settings** button that actually opens Settings. |
| `PAIR-08` ⚠ | With a working pair, take a **third** phone (or reinstall the parent app), and scan the baby's code again. | The new phone pairs. The **old** parent shows "This device is no longer paired — scan the baby device again" on its next attempt. The baby briefly says "The previous parent device was disconnected." |
| `PAIR-03a` ⚠ | Parent: open the scanner and back out with **Cancel** without scanning, **ten times**. Then pair by QR normally. | Never a crash, and the viewfinder is never black on a later open. Leaving this screen tears the camera down while the screen itself is being removed; those two racing is what crashed on TestFlight (2026-08-03) on the baby's identically-built check screen. |
| `PAIR-09` | Baby device, from Standby: Settings → **Show pairing code**. | Returns to the QR screen, with a **Done** control at the top left. This is the only route back to the code without unpairing. |
| `PAIR-09a` ⚠ | On that screen, tap **Done**. | Back to Standby, still paired, nothing changed — and the parent can start monitoring straight away. Before this existed the screen could only be left by having someone scan the code, or by force-quitting the app: a nursery phone parked on a screen that isn't monitoring. |
| `PAIR-09b` ⏱ | With the code showing, **unpair from the parent device**. Then tap **Done** on the baby. | Baby returns to Standby, then finds out it is unpaired **on its own** and shows the QR screen again — up to ~20s, via the existing alone-timer backstop. Report if it sits in Standby indefinitely. |

---

## HOME — parent, not monitoring

| id | Steps | Expected |
|---|---|---|
| `HOME-01` | Both apps open, baby idle. | Parent shows a **mint ring, slowly breathing**, headline **"Ready"**, and "Nothing is being watched or recorded until you start." |
| `HOME-02` | Read the battery line. | **"Baby device 84%"** — named, so it can't be confused with your own battery in the status bar above. Shows a charging bolt when the baby is plugged in. |
| `HOME-03` ⏱ | Force-quit the baby app. | Within ~10–20s the ring turns **peach and stops moving**, headline becomes **"Baby device is offline"**, detail says "Check it's plugged in and the app is open on the baby device." 🐛 This readout comes from the server's participant list and can lag by ~20s, or occasionally not update at all for a phone that is truly gone. Known, documented, not yet fixed. |
| `HOME-04` | While the baby is offline, look below the slide. | "You can start now — it will connect when the baby device is back." The **slide must still work** — starting against an absent baby is a supported path. |
| `HOME-05` ⚠ | Watch that sentence appear and disappear as the baby goes offline and comes back. | **Nothing else on screen moves.** The slide must stay exactly where it is. |
| `HOME-06` | Look at the slide control. | ~280pt wide, chunky. Three animated chevrons pointing right, then the words "Slide to start". **The arrows must not be covered by the text.** |
| `HOME-07` | Start dragging the knob. | Chevrons fade, label changes to **"Keep sliding"**, knob grows slightly, light haptic on first contact. |
| `HOME-08` ⚠ | Drag past about three-quarters of the track. | Label becomes **"Release to start"**, the knob's play icon becomes a **checkmark**, the track brightens, and you feel a **haptic tick at the moment it arms**. |
| `HOME-09` | Release past that point. | Success haptic, session starts. |
| `HOME-10` | Drag halfway and release. | Springs back. **Nothing starts.** A brush of the thumb must never begin a session. |
| `HOME-11` | Tap the gear, top right. | Settings sheet. Dark, matching the app. |

---

## LIVE — parent, controls and chrome

| id | Steps | Expected |
|---|---|---|
| `LIVE-01` | Start monitoring. | Video fills the screen. Sound from the room. A waveform along the bottom. |
| `LIVE-02` ⏱ | Watch the first ~6 seconds. | Small captions under the four glyphs: **Mute · Camera · Low light · Screen**. They fade after about 6s. **Nothing moves when they go** — the space stays reserved. |
| `LIVE-03` | Tap each glyph in turn. | A short pill appears for ~2s saying what happened: "Muted" / "Switching camera" / "Low-light on" / "Screen stays on". Each glyph also lights lavender while its state is on. |
| `LIVE-04` ⚠ | Speak near the baby device and watch the waveform. | A mirrored wave, flowing **right to left**, brightest at the right edge. Your voice makes a visible bump that then scrolls away to the left. It must keep flowing in a silent room, not freeze. |
| `LIVE-05` ⏱ ⚠ | Leave the screen untouched for 20s. | Glyphs, captions and the diagnostics row fade. A **large clock** and "watching Xm" appear at the top. **Talk-back and the end slide must not move at all.** |
| `LIVE-06` | Tap anywhere. | Everything comes back, captions included. |
| `LIVE-07` ⏱ | Leave it quiet for over a minute and read the line under the clock. | **"no loud sounds for Xm"**. It only appears after a minute — it must never say "quiet for 3s". |
| `LIVE-08` ⚠ | With that line showing, **mute the stream**. | The "no loud sounds" phrase **must disappear**. Muted minutes are not evidence of a quiet room, and the app must never count them as such. |
| `LIVE-09` ⚠ | Point the baby camera at a window or a white wall in daylight. | **Every control, the waveform, the clock and the battery text stay readable.** There is a dark gradient behind the top and bottom chrome for exactly this. |
| `LIVE-10` ⚠ | On the **first press of a fresh app launch's first session**: press and hold talk-back (right-hand circle) and speak immediately. | Haptic on contact, circle fills lavender and glows, and your **first words** come out of the **baby device's speaker**. The first press must behave exactly like every later one — the mic track pre-publishes muted at session start, so a press is only ever an unmute. |
| `LIVE-11` ⚠ | Release. | Mic closes immediately, softer haptic. **Speak again — nothing must be transmitted.** An accidental open mic in a bedroom is worse than no talk-back at all. |
| `LIVE-12` ⚠ | While holding talk-back, swipe up to the home screen (or lock the phone). | The mic closes. It must not stay open because the gesture never got its release. |
| `LIVE-13` | Look at the end slide (left of talk-back). | "Slide to end" with visible chevrons. Same three-state label and checkmark as the start slide. |
| `LIVE-14` ⚠ | Tap the end slide once, quickly. | **Nothing happens.** One tap must never end a session. |
| `LIVE-15` | Slide it fully and release. | Warning-style haptic, session ends, back to Home. |
| `LIVE-16` | Pinch to zoom, drag to pan, double-tap. | Zoom up to 4×, drag moves the picture and stops at the picture's edges (no black bars dragged in), double-tap resets both. A zoom readout appears next to the battery. |
| `LIVE-17` | Switch camera. | The baby device flips front/rear. The baby's own screen updates its "Front camera"/"Rear camera" label — **once, and it stays**. |
| `LIVE-17a` ⚠ | Switch to **front** camera, then background the baby app ~10s and reopen it (its camera dies and recovers). Watch the baby's camera label for a minute. | The camera comes back, still **front**, and the label changes at most once or twice while recovering — never a continuous rear/front flip-flop. Found on TestFlight 2026-08-03: the recovery path and the position preference restarted the camera in turns, each restart killing the frames the other had just restored, forever. |
| `LIVE-17b` | While `LIVE-17a` recovers, watch the parent. | "Camera problem on baby device — audio still live" while the camera is genuinely down, then the picture returns and the card clears. The card must not stick, and must not cycle on/off once the picture is back. |
| `LIVE-18` | Toggle low-light mode in a genuinely dark room. | Picture gets brighter and visibly choppier (5fps). The baby's screen shows "Low-light · Rear camera". **It is never called night vision** — the phone has no infrared and the app does not pretend otherwise. |
| `LIVE-19` | Toggle low-light off, then Stop, then Start again. | Low-light is **off** — the mode ends with the session. Camera position (front/rear) **does** survive. |
| `LIVE-20` | Turn "keep screen on" on, then Stop monitoring. | The hold releases on Stop. It only ever applies while Live. |
| `LIVE-21` | Mute the stream. | Sound stops, a pill says **"Muted — the alarm still sounds"**. Muting the stream must never mute the alarm. |

---

## STATE — the connection states

Each of these is a distinct state with its own screen and its own instruction. The point
is that they are *different*: a parent needs to know whether to wait, plug something in,
or check their own Wi-Fi.

| id | How to trigger | Expected |
|---|---|---|
| `STATE-01` | Start monitoring. | Brief **"Connecting"** with a lavender ring, then video. |
| `STATE-02` ⏱ ⚠ | Mid-session, put the **baby** device into airplane mode. | Within ~3s: last frame held and dimmed, **rose ring that has stopped moving**, **"Connection lost"**, and a counting timer. |
| `STATE-03` ⚠ | While in that state, look at the ring. | It is **completely still**. Nothing else in this app stops moving — that is how you tell. |
| `STATE-04` ⏱ | Mid-session, force-quit the **baby app**. | Within ~10s: **"Baby device is offline"** with "Check it's plugged in." Different screen and different instruction from `STATE-02`. |
| `STATE-05` ⏱ | Mid-session, put the **parent** device into airplane mode. | Immediately: **"Your device lost its connection"** with "Check your Wi-Fi." |
| `STATE-06` | Restore the connection in any of the above. | Video returns. For about 10s a chip reads **"Connection restored — stabilizing"** over the *live* picture — not an outage screen over a moving image. |
| `STATE-07` ⏱ | Wi-Fi roam: walk between access points, or switch the parent from Wi-Fi to cellular mid-session. | **No state flicker.** It may briefly show Reconnecting, but it must not bounce between states. False alarms at 3am are the failure this product exists to avoid. |
| `STATE-08` | Turn off the token server, then open the app. | An error screen with the host name and a **Retry** button. This is a server error, not a connection state. |
| `STATE-09` ⏱ | Diagnostics on → "Break LiveKit (dev)" → start monitoring. | After ~15s: **"Can't reach the service — keep this open, it retries."** Retries back off 5s, 10s, 20s, then every 30s. Turn it back off to recover. |
| `STATE-10` | Cause a microphone failure on the baby (deny the mic permission mid-session, or the Apple Watch call in `AUDIO-05`). | **"Microphone failed on baby device"** — and the alarm sounds. The connection may look perfectly healthy; audio is the product, so its failure is loud. |
| `STATE-11` ⚠ | Trigger several conditions at once — low volume, low battery, muted stream, a call. | **At most two pills on screen, plus a "+N" count.** They must never stack over each other or cover the video. |

---

## LADDER — audio-first degradation

The claim being tested: **video degrades, then video stops, audio survives to the end.**

| id | Steps | Expected |
|---|---|---|
| `LADDER-01` ⏱ | Throttle the **baby** device (Network Link Conditioner → Edge). | Within ~3s the chip reads **"Reduced video quality · sound unaffected"**. Picture gets softer. **A haptic on entry, no sound cue** — a blip must not make a noise. |
| `LADDER-02` ⏱ ⚠ | Keep it throttled ~10s longer. | Video stops with a card: **"Video paused to protect audio"** — and **audio keeps playing throughout**. This is the single most important behaviour in the app. |
| `LADDER-03` ⏱ | Remove the throttle. | Within ~10s video returns. **No gap in audio**, no reconnection, no black frame. |
| `LADDER-04` ⚠ | Through all of the above, keep listening. | Sound never stops. If audio ever cuts out during the ladder, that is a failure regardless of what the screen says. |
| `LADDER-05` 🐛 | After a long throttle, check whether full resolution comes back. | Known open bug: video can stay at the smallest layer (180×240) indefinitely and the "Reduced video quality" chip stays honest about it. **Stop → Start on the parent, or reopening the baby app, restores it.** Documented in `NOTES.md`. Only report if audio is affected. |

---

## ALARM — loud failure

The claim: a monitor that dies quietly is worse than no monitor. Transient blips recover
silently; terminal failure gets loud.

| id | Steps | Expected |
|---|---|---|
| `ALARM-01` ⏱ ⚠ | Baby to airplane mode. Do nothing. Watch the clock. | Chime at **30s**, again at **45s**, again at **55s** — the gaps shrinking so you can hear it escalating — then a **siren at 60s**. |
| `ALARM-02` | Look at the screen while it sounds. | The still rose ring **is** the button, with "Tap to silence · hold to stop" under it. |
| `ALARM-03` ⚠ | **Tap** the ring. | Silences for 5 minutes. Pill reads "Silenced — still disconnected". The outage screen stays — silencing the alarm must never look like the problem went away. |
| `ALARM-04` ⏱ | Wait out the 5 minutes with the outage still going. | The **siren returns directly** — no chime build-up, because the situation is already known-bad. |
| `ALARM-05` ⚠ | **Hold** the ring for 3 seconds. | Ring fills, haptic ticks while filling, success haptic at the end. Quiet for the rest of this outage. Screen still shows the outage. |
| `ALARM-06` | Restore the connection, then break it again. | A **fresh** alarm clock. Silences and stops do not carry over to a new outage. |
| `ALARM-07` ⚠ | Set the phone's volume to about half. Put it on **silent** (ring switch). Trigger an outage. | **The alarm still sounds.** The silent switch must not disarm a baby monitor. |
| `ALARM-08` ⚠ | Set media volume to zero, then start monitoring. | A full-screen **"You won't hear the baby — or the alarm"** with "Start anyway". Not a small banner you can scroll past. It names both losses on purpose: the stream and the alarm share one media volume, so "I'll just listen for the baby" is not an escape. |
| `ALARM-08b` ⚠ | With that full-screen warning showing, **turn the volume up with the side buttons.** Do not tap anything. | It **dismisses itself** the moment you cross the floor, with a success haptic, and the Live pill is gone too. Turning the volume up is the answer the screen asked for, so it must not need "Start anyway" as well. |
| `ALARM-08c` | Tap "Start anyway" instead, leaving the volume down. Then raise it later, mid-session. | The pill reads "Volume too low to hear the baby or the alarm" and clears by itself when you cross the floor. |
| `ALARM-09` 🔇 ⏱ ⚠ | Start monitoring. **Lock the parent phone.** Put the baby in airplane mode. Leave the phone face down. | Chimes and siren fire on schedule **through a locked screen**. |
| `ALARM-10` 🔇 ⏱ ⚠ | Start monitoring, lock the parent phone, then kill the **parent's own** network from the lock screen (Control Centre → airplane mode). | Chimes and siren still fire. This is the hardest case in the build — the app keeps itself alive by playing a continuous loop of silence. |
| `ALARM-11` ⚠ | Start monitoring while the baby device is already off. | The screen says the baby is offline. **No alarm.** You are awake and looking at it — alarms are for people who have stopped listening. |
| `ALARM-12` | Settings → turn **"Escalate to siren"** off. Trigger an outage. | Chime repeats every 60s instead of escalating. Everything else identical. |
| `ALARM-13` ⚠ | Look for a way to turn the chime off entirely. | **There isn't one, by design.** A fully silent death is the failure this product exists to prevent. |

---

## AUDIO — calls, routes, interruptions

| id | Steps | Expected |
|---|---|---|
| `AUDIO-01` ⚠ | Mid-session, call the parent phone (or trigger Siri, or let a Clock timer go off). | Monitor audio pauses. Pill: **"Paused by a call"**. The waveform is replaced by "Audio level unavailable during call" — it must **not** show a flat line, which would read as a quiet nursery. |
| `AUDIO-02` ⚠ | While the call is ongoing. | **No alarm.** You are demonstrably awake and holding the phone. |
| `AUDIO-03` ⚠ | End the call. | Monitor audio resumes **by itself**, no tap. Works with the phone locked too. |
| `AUDIO-04` | Mid-session with AirPods connected, pull them out. | Audio continues on the phone speaker. It must never silently pause. |
| `AUDIO-05` ⚠ | Mid-session, ring the **baby** device (an Apple Watch call to it works well). | Parent shows Interrupted while the call holds the baby's mic. When it ends, capture resumes and monitoring recovers with **zero taps on the baby device**. Recovery in the nursery may never require a person. |
| `AUDIO-06` | If audio playback never comes back after a call. | "Can't play audio on this device — restart the session" with the alarm treatment. Silent dead audio is not an acceptable outcome. |

---

## BABY — the device in the room

| id | Steps | Expected |
|---|---|---|
| `BABY-01` | After pairing, the check screen. | Live camera preview, a level meter, "Rear camera" label. Explains that the parent can't watch while this screen is open. |
| `BABY-01a` | On the check screen, swipe up to the home screen, wait a few seconds, reopen the app. | The preview is live again and the meter is moving. A black preview here means the screen came back without its camera layer. |
| `BABY-02` | Speak to it. | Meter bars move. If nothing reaches the mic for 2s it says **"No sound reaching the microphone"** rather than sitting flat and silent about it. |
| `BABY-03` ⚠ | Drop the baby's volume below 25% on the check screen. | Warning appears — talk-back comes out of *this* speaker. **Nothing else on screen moves** when it appears or clears. |
| `BABY-04` ⚠ | Deny the **microphone** permission and return. | The confirm button is **disabled** with an explanation. A baby device with no microphone has nothing to offer. |
| `BABY-05` | Deny the **camera** permission only. | Confirm still works, labelled **"Continue with sound only"**. Audio is the product; video is not required. |
| `BABY-06` ⏱ ⚠ | Confirm, then force-quit and relaunch the baby app. | It goes **straight to Standby** — the check does not run again. A phone that reboots at 3am must come back monitoring with no taps. |
| `BABY-07` | Re-pair the baby device to a different parent. | The check screen **does** appear again — it runs once per pairing. |
| `BABY-08` | Standby screen. | Lavender ring with a moon, "Waiting for the parent device", "The camera and microphone stay off until monitoring starts", and **"This device 84%"**. |
| `BABY-09` | "Check camera & microphone" from Standby. | Returns to the check screen at any time. |
| `BABY-09a` ⚠ | Standby → "Check camera & microphone" → Confirm. **Fifteen times, as fast as the screen allows.** | Never a crash, never a black preview, and Confirm never stalls for more than about half a second. Leaving this screen stops the capture session while the screen is being removed, and the one crash seen on TestFlight (2026-08-03) was those two racing inside the same frame — it took one run in many to show up, so the point of this test is the repetition. |
| `BABY-09b` ⚠ | With the **parent watching**, open the check screen from Standby, then Confirm back out. | The parent reads **Baby device is offline** while the screen is open — correct, it owns the camera and mic — and returns to live video by itself afterwards, with no camera-problem card left behind. Report how long the recovery takes. |
| `BABY-10` ⚠ | Parent starts monitoring. Watch the baby's screen. | Goes Live. **"Someone is watching"** in mint, with an eye icon. |
| `BABY-11` ⚠ | Parent taps Stop. | Baby returns to Standby **immediately**, camera indicator (the green dot in iOS's status bar) goes off. No lingering hot camera. |
| `BABY-12` ⏱ ⚠ | Instead of stopping, force-quit the **parent** app while watching. | Baby shows "No one watching" within ~12s, then **"Camera stops in Xs"** counting down, then Standby after ~2 minutes. The grace exists so a parent who is merely reconnecting doesn't cost a camera restart. |
| `BABY-13` ⏱ ⚠ | Leave the baby's Live screen untouched for 30s. | Screen dims to near-black with a **single faint mint dot**. The iOS status bar hides too — the clock and Wi-Fi bars are the brightest thing left in a dark room otherwise. |
| `BABY-14` | Tap the dimmed screen. | Full screen returns for another 30s. **Monitoring is unaffected throughout** — dimming is paint, nothing else. |
| `BABY-15` | Check the dot colour while dimmed under different conditions. | Mint = publishing, peach = reconnecting or hardware trouble, rose = no server. Readable from across a dark room. |
| `BABY-16` ⚠ | Background the baby app mid-session (swipe to home). | Parent gets **"Camera problem on baby device — audio is still live"**, not a black rectangle. Reopen the app → recovers by itself. |
| `BABY-17` | Deny the camera permission mid-session. | Baby screen reads **"Camera access is off — sound only"** with a Settings link. Audio continues. |
| `BABY-18` | Look for a "stop" control on the baby device. | **There isn't one, by design.** A stray tap in the nursery ending monitoring silently is the failure mode the product exists to prevent. Closing the app is the physical escape hatch. |
| `BABY-19` | Check screen, with Guided Access **not** yet enabled in iOS Settings. Read the line under the volume warning. | "Lock this phone to the app" with an open padlock, and one sentence pointing at iOS Settings › Accessibility › Guided Access. **The Continue button still works** — this never blocks. |
| `BABY-20` | Enable Guided Access in iOS Settings → Accessibility (set a passcode), come back to the check screen. | The same line turns mint and reads **"Locked to this app"** with a closed padlock, within about a second, without leaving the screen. **Nothing below it moves** when it flips. |
| `BABY-21` ⚠ | Confirm through to Standby. Triple-click the side button. Now try to leave: swipe up for the home screen, swipe for the app switcher, open Control Centre. | **None of them work.** The Standby line reads "Locked to this app" in mint. Triple-click again + passcode/Face ID to get out. This is the whole point of the feature — the nursery phone can no longer be swiped out of the app by a person. |
| `BABY-22` ⚠ | With Guided Access on and a session live, have someone ring the **baby** device. | Report what happens — does the call take over the screen, or is it held back? Either way the audio recovery must still match `AUDIO-05`: capture resumes with **zero taps on the baby device**. Not previously tested; the answer decides one line of SPEC. |
| `BABY-23` ⚠ | With Guided Access on, force-quit is impossible — so instead reboot the baby phone. | Report what you have to do to get back to monitoring. Expected: the phone comes back to the iOS lock screen with Guided Access off, so it needs the passcode, the app reopened, and a fresh triple-click. **Guided Access does not survive a reboot** — worth knowing rather than discovering at 3am. |

---

## PRIVACY — the claims that must not be able to lie

| id | Steps | Expected |
|---|---|---|
| `PRIV-01` ⚠ | Parent on Home (not monitoring). Watch the baby device and iOS's camera indicator. | **Camera and mic are off.** Home joins the room but subscribes to nothing. Opening the parent app must never wake a nursery camera. |
| `PRIV-02` ⚠ | Start monitoring, then stop. Check the baby again. | Camera off again. The "Someone is watching" indicator and the actual camera are driven by the same signal — **it cannot say "nobody" while the camera is hot, or the reverse.** |
| `PRIV-03` | Anywhere in the app, look for recordings, history, or saved video. | **There is none.** The server stores pairing records and nothing else — no media, and no session history either. The diagnostics readout's event log is in memory on the phone, sixty lines, gone when the app closes. |
| `PRIV-04` | Scan the QR with a QR reader app. | It contains a short-lived token — **not the device id**. A photographed screen is not a permanent key. |

---

## SET — settings

| id | Steps | Expected |
|---|---|---|
| `SETT-01` | Open Settings on either role. | Sections: **Alarm** (parent only), **Pairing**, **This device**, **Diagnostics**. **No appearance setting** — the app is dark everywhere, by decision. |
| `SETT-02` | Look at every screen including sheets and the QR scanner. | All dark. No white flash anywhere, including on launch and when opening Settings. |
| `SETT-03` | Diagnostics → "Show diagnostics" on. | A readout appears at the foot of Home, Standby and both Live screens. Three faint dots on Live (tap to expand), a one-line summary on the calm screens. |
| `SETT-04` | Turn it back off. | Gone from every screen. This is the default. |
| `SETT-05` ⚠ | This device → **Change this device's role**, while paired. | A confirmation alert first: "This unpairs both phones and monitoring stops." On confirm: **both phones unpair** — this one returns to the role screen; the other falls back to its unpaired screen within about a second (same as SETT-06). A role change must never leave the old pairing alive. |
| `SETT-05a` | Same, but with Wi-Fi and data off on this phone. | An error appears in Settings and **the role does not change** — the device stays paired, in its current role. A role change that can't unpair doesn't happen. |
| `SETT-05b` | On the **unpaired** parent ("Not paired yet") and the **unpaired** baby (QR screen): look near the bottom. | A quiet "Change this device's role" link on both. Tapping it returns to the role screen with no confirmation — nothing is paired, so nothing can be lost. This is how the second phone completes a role swap. |
| `SETT-05c` ⚠ | Full role swap: on the paired parent, change role (confirm), pick **Baby device**. On the other phone (now unpaired), tap the role link, pick **Parent device**. Scan the QR. | The two phones have swapped roles and are paired again. No step is a dead end, and at no point do both phones hold the same role *while paired*. |
| `SETT-06` ⚠ | Pairing → **Unpair this device**, from the **parent**. | A confirmation alert first — never a single tap. On confirm: parent goes to "Not paired yet" immediately, and the **baby device moves to its QR screen within about a second**. |
| `SETT-07` ⚠ | Repeat, unpairing from the **baby** instead. | Same in reverse. Both directions must work. |
| `SETT-08` | Unpair while the other device is switched off. | The initiating device unpairs cleanly. The other one finds out when it next asks the server. |
| `SETT-09` | Re-pair straight after an unpair. | Works, and the camera/mic check runs again (new pairing). |
| `SETT-10` | Scroll all of Settings on the parent. | **No "Break LiveKit (dev)" button.** It lives only inside the diagnostics readout (Show diagnostics on → expand the footer), where nobody scrolling Settings can hit it by accident. |

---

## ACCESS — accessibility

| id | Steps | Expected |
|---|---|---|
| `ACC-01` ⚠ | iOS Settings → Accessibility → Motion → **Reduce Motion** on. Use the app. | The ring stops breathing but **keeps its colour**, chevrons stop animating. Nothing becomes unreadable, and every state is still distinguishable. |
| `ACC-02` ⚠ | VoiceOver on. Navigate Home. | The slide announces as a button and activates with a double-tap. A drag gesture alone would make the app's primary action unreachable. |
| `ACC-03` | VoiceOver on Live. | Every icon-only control has a spoken name — Mute, Camera, Low light, Screen, Talk back, Stop monitoring. |
| `ACC-04` | iOS Settings → Display → Text Size, set large. | Text scales where it can. Report anything clipped or overlapping — several sizes are fixed and this has not been tested. |
| `ACC-05` | Colour: compare the "Reduced video quality" chip with an outage screen. | Peach vs rose must be distinguishable. They also differ in **icon and motion** (degraded still breathes, interrupted is still), so colour is never the only signal. |

---

## ENDURE — the overnight case

| id | Steps | Expected |
|---|---|---|
| `END-01` ⚠ | Run a session for 20+ minutes with the parent screen on. | Note battery drain and whether either phone gets warm. The waveform redraws 15×/second over live video — this is where a surprise would show up. |
| `END-02` 🔇 ⚠ | Run a session with the parent phone **locked** for 30+ minutes, then wake it. | Audio was audible throughout. Session still live, no reconnection needed. |
| `END-03` ⚠ | Leave a session running several hours overnight if you can. | Still connected in the morning. **No token expiry, no false alarm at 3am.** Session tokens are issued for 24h precisely so this cannot happen. |
| `END-04` | Leave the baby device unplugged and let it fall below 20%. | Parent gets a banner + soft ping, repeating every 20 minutes. Below 7%: every 5 minutes. |
| `END-05` ⚠ | Plug the baby device in while a battery warning is showing. | Warnings **stop**. A battery climbing back up is not a battery about to end monitoring. |

---

## GATE — the four things the brief requires

Run these last. They are the pass/fail criteria.

| id | Steps | Expected |
|---|---|---|
| `GATE-01` ⚠ | The whole flow on two real iPhones. | Works end to end. |
| `GATE-02` ⚠ | Both phones on the **same Wi-Fi**. Full session. | Live audio and video, both directions (talk-back included). |
| `GATE-03` ⚠ | Parent on **cellular with Wi-Fi off**, baby on Wi-Fi. Full session. | Live audio and video. Then switch the parent back onto Wi-Fi mid-session — it must recover **on its own, with no user action**. |
| `GATE-04` ⚠ | Throughout everything above. | No mock data, no fake streams, no placeholder video. Every frame and every sample is real, from real hardware. |

---

## Known open issues

Do not report these unless they are worse than described.

| What | Detail |
|---|---|
| Video stuck at lowest quality after a long bad uplink | `LADDER-05`. Audio unaffected. Cured by Stop → Start, or reopening the baby app. Four rounds of investigation are recorded in `PLAN.md`, under the slice-10 device notes. |
| Home's "Ready" can lag a departed baby device | `HOME-03`. Comes from the server's participant list, which is slow to reap a phone that vanished. The fix is designed but not built. |
| Baby's QR screen takes a few seconds after an unpair | Inherent — it has to mint a live credential across several server round trips. The parent's equivalent screen is static, so it is instant. |
| `video` diagnostics row on the baby reads 0 fps | It reports *inbound* video on both roles, and nothing is ever sent to the baby. Cosmetic; the row is developer furniture. |
| No alert when the parent isn't in the app | No push notifications by decision. The real gap, and the first thing that would be built next. |
| Video is near-useless in total darkness | Physical: phone sensors have an infrared-cut filter and Apple doesn't expose the TrueDepth IR feed. **No software can add infrared.** Low-light mode helps; audio is the primary signal regardless. |
