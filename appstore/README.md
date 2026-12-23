# Submitting Saccade to the Mac App Store

The App Store build uses the `AppStore` configuration. It leaves out voice control and hands-free clicking, because those need macOS's *System & App Protection Override* permission. The DMG keeps it.

## Steps

1. Join the [Apple Developer Program](https://developer.apple.com/programs/) (paid, yearly). Apple verifies your identity, which can take a while.
2. In Xcode, open Settings › Accounts and sign in. Find your Team ID at developer.apple.com/account under Membership details.
3. In [App Store Connect](https://appstoreconnect.apple.com), choose Apps › + › New App. Platform **macOS**, bundle ID `io.github.mhtjsh.saccade` (register it under Certificates, Identifiers & Profiles if it isn't listed), SKU `saccade-mac`, and the name below. The name is only confirmed as free when this step succeeds.
4. Check the package, then upload it:
   ```bash
   TEAM_ID=ABCDE12345 ./scripts/appstore.sh
   TEAM_ID=ABCDE12345 ./scripts/appstore.sh --upload
   ```
5. **Test with TestFlight first.** Try at least five people, including someone with glasses and someone in dim light. So far one person has used the app.
6. Fill in the page with the text below, add `screenshot-1.jpg` to `screenshot-4.jpg`, attach a short screen recording for the reviewer, choose a price, and submit.

For every later upload, raise `CURRENT_PROJECT_VERSION` in `macos/project.yml`.

## Store text

**Name** (30 max): Saccade: Eye Cursor

**Subtitle** (30 max): Point with your eyes

**Primary category:** Productivity. **Secondary:** Utilities

**Keywords** (100 max):
`gaze,tracking,mouse,pointer,trackpad,webcam,head,hands,accessibility,look,control,productivity`

**Promotional text** (170 max):
Look at something, nudge the trackpad, and the cursor is there. Saccade uses your Mac's built-in camera, and everything stays on your Mac.

**Description:**

> Your eyes get there first. Now your cursor can too.
>
> Look at something, nudge the trackpad, and the cursor jumps near it. Your finger does the last bit. No more dragging the pointer across the screen.
>
> TWO WAYS TO USE IT
> • Jump: the cursor stays put until you nudge the trackpad, then jumps to where you're looking.
> • Follow: the cursor goes where you look and rests there. Turn or tilt your head slightly to fine-tune it.
>
> YOUR HAND ALWAYS WINS
> Saccade never moves the cursor while you're moving it or holding a button.
>
> LEARNS YOUR EYES
> Follow a dot for about a minute. Saccade tries dozens of models on your Mac, keeps the one that works best for you, and tells you how accurate it is. It keeps improving as you click.
>
> PRIVATE
> Video is analysed on your Mac and never saved. Saccade has no network access, no account and no ads.
>
> GOOD TO KNOW
> A built-in camera is not as precise as dedicated eye-tracking hardware. Expect the cursor to land near what you look at, often within a few centimetres. Good light on your face and sitting a little closer help. Saccade is not a medical device.
>
> Requires a Mac with Apple silicon and a camera.

**Support URL:** https://github.com/mhtjsh/eye_cursor-tracker/issues

**Privacy policy URL:** https://github.com/mhtjsh/eye_cursor-tracker/blob/Primary/PRIVACY.md

**Copyright:** 2026 MoJo (use your legal name if you enrol as an individual)

## Questions you'll be asked

| Question | Answer |
|---|---|
| App privacy | **Data Not Collected.** Everything is processed and stored on the Mac, and nothing reaches you. |
| Age rating | Answer No or None to everything. |
| Encryption | Already answered in the app (uses none). |
| Sign-in required | No |
| EU trader status | Your decision: "trader" if you sell this as a business. Apple shows a trader's contact details publicly in the EU. |
| Third-party content | Yes: Google MediaPipe models under Apache 2.0. The notice ships inside the app. |

## Notes for App Review

> Saccade is a menu bar app. It moves the cursor to where the user looks, using the built-in camera. It needs a Mac with a camera and a person in front of it. No account is needed.
>
> To test:
> 1. Open Saccade. Click Allow and approve the camera.
> 2. Click Start, then press Space. Follow the dot with your eyes for about a minute, with light on your face. Click Use this.
> 3. Look at a far corner of the screen and push the pointer towards it on the trackpad. The cursor jumps there.
> 4. Click the eye icon in the menu bar to switch to Follow, where the cursor goes where you look. Control-Option-G turns tracking and the camera on or off.
>
> Face data: frames are analysed in memory on the Mac to find the position of the face, eyes and head, then discarded. Calibration saves numeric eye and head measurements and, for some users, 32 × 16 pixel greyscale eye images in the app's sandbox container. They are used only to work out where the user looks. They are kept until the user chooses Delete my calibration, and are never shared. The app has no network entitlement.
>
> The app moves the cursor with CGWarpMouseCursorPosition. It does not simulate clicks or keys and does not request Accessibility access.
