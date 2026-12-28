# Laylay — agent notes

Two-role iOS baby monitor. Case study build, one weekend.
**Why anything is the way it is:** `docs/decisions.md`.
Don't re-litigate decisions already made there — flag it if you think one is wrong.

## Stack

- iOS app: Swift / SwiftUI, iOS 16+
- Media: LiveKit Swift SDK **v2** (managed WebRTC / SFU)
- Backend: Node token server + SQLite
- No auth, no push, no media storage

## Layout

```
ios/BabyMonitor/     app
  Design/            colour, type, spacing, motion, haptics, the Pulse, shared controls
server/              token server + pairing records
docs/                decisions, SPEC, PLAN, NOTES, TESTS
design/              app-icon.swift — renders the icon; re-run to change it
```

## Commands

```
cd server && npm run dev
```
iOS builds run from Xcode (physical device — the simulator has no camera).

## House rules

- **No new dependencies without asking.** LiveKit and the standard library cover this.
- **Keep the app building at all times.** No half-finished layers.
- **Don't edit `project.pbxproj`.** Package dependencies, capabilities and signing are
  done by hand in Xcode. Tell me what's needed and I'll do it.
- **Connection state logic lives in one module.** Never inline a state check in a view.
- **Transport is wrapped in one service. Views never import LiveKit.** The SDK choice must
  stay reversible.
- **Degradation policy is a pure function** — quality in, level out. No SDK calls, no UI,
  no side effects. This is the module that gets tested.
- **Never persist media.** Sessions and events only. This is a product decision, not an
  optimisation.
- **The LiveKit API secret never goes in the app.** That's what the token server is for.
- **Audio is never disabled by degradation logic.** Video degrades and drops; audio
  survives to the end.
- **The `AVAudioSession` stays active for the entire session** — it renders silence when
  no stream is present. Never deactivate it mid-session; the disconnection alarm depends
  on this.
- **Never hard-code a colour, size, spacing value or animation curve in a view.** They come
  from `Design/DesignSystem.swift` — `Night`, `NightType`, `Space`, `Motion`. **The app is
  dark only**; there is no light mode and no appearance setting (decisions.md, "Dark only").
- **Lavender means "you can touch this" and nothing else.** Mint / peach / rose mean a
  condition. Colour is never the only signal — states differ in glyph and motion too.
- **Icons for controls, words for consequences.** Controls lose their labels; anything
  telling the parent what happened or what to do keeps its words and gets bigger. The
  connection-state copy in SPEC is a test contract — don't reword it.
- **`docs/TESTS.md` is the manual test plan.** If a change alters behaviour a person can
  see, update it in the same pass.
- **Don't refactor anything I didn't ask about.**

## LiveKit gotcha

SDK v2 uses async/await and Swift 6 concurrency. A lot of tutorials and older training
data show the v1 delegate-based API — those patterns won't compile. If unsure, say so
rather than guessing; the docs are at docs.livekit.io.

## Out of scope — don't add these

Auth, accounts, push notifications, recording/playback, multiple parents, Android.

Stretch tier (Live Activity, night summary, PiP, E2EE) builds **only when the core is
green and only when I say so** — see `docs/decisions.md`. Don't start these on your own.

## Communication

- Plain language. Define any term the moment you use it.
- When I ask what something means or how it works: explain it simply, with one concrete
  example. Assume strong product knowledge, learning the iOS/WebRTC specifics.
- When implementing: build it, then one short paragraph on what changed and why. No
  essays, no examples unless I ask.
- If you're unsure, say so instead of guessing confidently.

## How to work with me

- Plan before code on anything touching more than one file.
- One slice at a time. Stop when it runs and I can see it.
- Say what you changed and why, briefly.
- If something in `docs/SPEC.md` is ambiguous, ask rather than inventing.
- **End every slice with an on-device checklist for me.** You can't run the phones — I'm
  the verification step. Numbered items, plain language: which device, exactly what to
  do, what I should see or hear, what to report back if it differs. ⚠ checkpoints listed
  explicitly. Nothing is "verified", committed, or ticked off in PLAN.md until I've run
  the list and reported the results.
