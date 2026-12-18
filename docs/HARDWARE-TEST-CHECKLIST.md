# Hardware test checklist (Ray-Ban Meta)

Unit tests cover the task engine, the protocol and the session logic with
mocks. What follows needs real glasses, a real iPhone and a real network. Run
it after installing a build; note the result and the Settings → Log for
anything that fails.

Use an iPhone on iOS 18+ and charged, updated glasses paired in iOS Bluetooth
settings **and** linked in Meta AI with Developer Mode on. Check the hardware
in section 1 for both providers. Start with section 6 for GPT-Live, the default,
using a [private broker](../server/README.md). Select Gemini Live in Settings
and add a Gemini API key before running sections 2–5.
Keep secrets, private transcripts and task details out of shared test reports.

## 1. Glasses and audio route

- [ ] *Connect glasses*: the Button pill turns green; the Camera pill lights up for a moment, then goes grey (the camera pauses while GENIO is off).
- [ ] Leave the glasses connected and GENIO off for a few minutes: still *Connected*, the button still starts GENIO (the session survives with the camera paused).
- [ ] Settings → Test audio and camera → *Start the audio test*:
  - [ ] Microphone shows the glasses (Bluetooth HFP), not "iPhone Microphone".
  - [ ] Speaking into the glasses moves the bar; tapping the glasses' frame does too.
  - [ ] The chime is heard on the glasses, not the phone.
- [ ] *Take a frame*: a fresh image (< 2 s) of what the glasses see.
- [ ] Audio test again **while the camera is streaming**: route and level unchanged (HFP and DAT video at the same time).

## 2. Session

- [ ] Press the capture button: chime, "Ciao, sono Genio. Cosa facciamo oggi?", status "Live" in Settings → Log, microphone pill green, Camera pill still grey (off).
- [ ] Ask "guarda questo" or start a task: Genio says it is turning the camera on, the Camera pill turns green, then it answers about what it sees.
- [ ] Finish or drop the task: the Camera pill goes grey again.
- [ ] Say "Genio stop": GENIO switches off (Log: "Heard \"Genio stop\": switching off"); Camera pill goes grey. (The capture button takes a photo while GENIO is on: the glasses keep it.)
- [ ] With GENIO on, the glasses' end-call gesture on the touchpad switches GENIO off (Log: "Call: ended from the system").
- [ ] Say "ciao": Genio answers in the chosen Gemini voice, on the glasses.
- [ ] Check the conversation entries in Settings → Log.
- [ ] Talk over Genio while it speaks: it stops at once (barge-in) and listens.
- [ ] Genio does not hear itself (no answers to its own words) with the volume up.

## 3. Task flow

- [ ] "Aiutami a [task with 4+ steps]": Genio says a title, the number of steps and step 1; the task card shows the plan.
- [ ] "Fatto": step 2. "Torna indietro": step 1 again. "Fatto" again.
- [ ] Finish a step **without saying anything**, keep it in view: Genio moves on by itself after a few seconds (two consistent looks), not instantly.
- [ ] Look away / cover the camera while a step is unfinished: no advance.
- [ ] Do a step wrong (wrong part, wrong orientation): a short, cautious warning; not repeated every few seconds.
- [ ] Questions: "quale vite devo usare?", "è giusto così?", "non trovo il pulsante": answers use what the camera shows.
- [ ] Close look: "cosa c'è scritto sull'etichetta?" on a small label. Genio asks you to hold still, the Log shows "Close look: photo requested", then "Close look: photo … KB" (or "using the sharpest frame") and the answer; Genio reads the text exactly. The video stream goes on afterwards (frames sent keeps growing, no camera restart).
- [ ] Close look on something unreadable (too far, dark): Genio says it cannot see it well and how to show it better, instead of guessing.
- [ ] Warnings: while Genio is warning you about a mistake, talk over it. The Log shows "Warning not heard, saying it again" and Genio repeats it once when you stop; a warning Genio did say shows "Warning heard".
- [ ] "Ho un modello diverso" / "non ho quell'attrezzo": the remaining steps change (task card updates); completed steps stay.
- [ ] Stay silent and keep working on a long step: Genio stays quiet (no narration).
- [ ] "Nuovo compito": the task is dropped and Genio asks what's next.
- [ ] Last step done: congratulations, task card shows Done.

## 4. Interruptions and recovery

- [ ] "Genio stop": short goodbye, chime, GENIO off; task card shows *paused*.
- [ ] Press again: Genio resumes from the same step without repeating the whole plan.
- [ ] Force-quit the app mid-task, reopen: the task is restored (paused); press the button to resume.
- [ ] Turn on airplane mode for 10 s mid-task: status "Reconnecting", then "Live" again; the task is unchanged and Genio continues.
- [ ] Keep a session running more than 10 minutes: no audible break (goAway → resumption).
- [ ] Fold or take off the glasses: GENIO switches off; task kept.
- [ ] Phone call during a session: audio pauses; after the call Genio works again (or reconnects).
- [ ] Wrong API key: GENIO does not start; an iOS-voice line says the key is missing/invalid; no retry loop in the Log.
- [ ] GENIO on, lock the phone and put it in a pocket for 2 minutes: the conversation goes on and Genio still sees (ask "what do you see?"); frames sent keeps growing.
- [ ] GENIO off, glasses connected, app in the background (or phone locked) for 5 minutes: the glasses' button starts GENIO and Gemini answers (no "can't open the microphone").
- [ ] While GENIO is on, "Genio" shows as a call in the Dynamic Island; hanging up there switches GENIO off.
- [ ] With music playing from another app and GENIO off: the music is not interrupted by Genio's standby.

## 5. Settings

- [ ] Change the voice and the voice language: applied at the next start.
- [ ] Settings → Log while GENIO is on: frames sent grow by about one a second; tokens grow.

## 6. GPT-Live 1.2

Use a trusted HTTPS broker and a test token. Record the iPhone, iOS version,
glasses firmware and audio route. A hardware test chime alone cannot verify
the native WebRTC audio path.

- [ ] On a fresh install, confirm the home screen and **Settings → Live provider** both show **GPT-Live 1.2**. Verify **Use Gemini for visual checks** is off. Leave the Gemini key empty.
- [ ] On upgrade with no saved provider choice, verify GPT-Live is selected. On a device with an explicit Gemini Live selection, verify the upgrade preserves it. Select GPT-Live to continue these tests.
- [ ] Before setup, the home screen with connected glasses prompts for a server and token. **Session server** rejects HTTP, a missing `/api/session`, a short token and a dummy `sk-` API key.
- [ ] Enter a valid HTTPS endpoint and the private app token. Save, reopen Settings and confirm the server host appears. Change the address and check that saving requires re-entering the token. Cancel and confirm the original server still works.
- [ ] Press the glasses button. Check live status and connected seconds in the Log. Expect no start chime, Gemini token count or JPEG frame counters. Confirm the provider, credentials and other settings are locked during the call.
- [ ] Talk in both directions, interrupt an answer and check for echo. Verify that audio stays on the glasses with the camera off, after requesting a look and with the phone locked. Confirm the model sees a new object via live video only after the camera turns on.
- [ ] Start a task. Say "fatto", "torna indietro" and "nuovo compito". Check step changes against the Log. Resume the saved task and check that a remembered fact survives a new call.
- [ ] Ask about a current fact and verify delegated web search. Ask for a close-up with Gemini checks off. Confirm the app makes no Gemini requests. Repeat with a saved Gemini key while the switch stays off.
- [ ] End the call, enable **Use Gemini for visual checks** and confirm the privacy notice. With a Gemini key saved, verify periodic checks during a step and a close-up on a small label. Turn the option off again and verify the checks stop in the next session.
- [ ] Try a validly formatted but incorrect test token. Confirm startup fails cleanly and the Log contains no credentials. Restore the correct token.
- [ ] Drop the network mid-task. Confirm the session ends without automatic reconnection. Restore connectivity, start a new call and check the saved step.
- [ ] Test "Genio stop", system hang-up and glasses disconnect separately. Confirm the camera and microphone stop, with no end chime. Start again from the locked phone using the glasses button.
- [ ] Select Gemini Live, add a Gemini key if needed and choose a voice. Relaunch the app and verify the provider, saved key, voice and task still work.

## Known risks to watch

- Glasses firmware that drops HFP while DAT streams video (section 1, last item).
- The phone's microphone used instead of the glasses' (orange warning on the main screen).
- Echo with voice processing unavailable (Log: "voice processing unavailable").
- A photo taken while the stream runs (close look) pausing the stream or raising streaming errors on some firmware (Log: "Camera: restarting" right after "Close look: photo requested"). The close look then falls back to the sharpest frame.
