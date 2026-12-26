<p align="center">
  <img src="docs/logo.png" width="128" alt="Pocket Remote logo: the face of an otter">
</p>

# Pocket Remote

See and control your Mac from your iPhone. The app inside is currently called **Skydive Remote**.

- **Mac:** see and control your Mac, and send requests to [Skydive](https://learn.chatgpt.com/docs/features/skydive) in the ChatGPT Mac app.
- **iPhone, not available yet:** the app also has a side meant to carry out plain-word requests on the iPhone itself, with Claude choosing each step. It is switched off in this version.

There is no account with us and no server of ours. You build the Mac app and the iPhone app yourself.

**Independent and experimental.** Not affiliated with OpenAI, Anthropic or Apple. It finds Skydive's English controls through Accessibility, so a Skydive update can break those parts.

**About iPhone control**

- **It isn't available in this version.** Its code is here, but it is switched off, because it needs a helper app that isn't published yet.
- **This version has not run on a real iPhone yet.** So far it has been tested in the iPhone simulator, with a script answering in Claude's place.
- **It decides what needs your yes mostly from the words on a button.** A "Buy" button labelled "Next" can get past it. See [SECURITY.md](SECURITY.md).

## What you need

- A Mac with macOS 26 or later.
- An iPhone with iOS 26 or later for the app. The older web page only needs Safari.
- [Tailscale](https://tailscale.com/download) from its website or the App Store, on both devices, signed in to the same account.
- ChatGPT for Mac with Skydive, for Skydive requests. Seeing the screen and touch control work without it.

## Install

```sh
git clone https://github.com/seanfergyy/pocket-remote
cd pocket-remote
```

There are no ready-made downloads. For the Mac app you need Xcode or the Command Line Tools with Swift 6.2 or later. Run

```sh
scripts/install.sh
```

It builds the app, installs it in your own Applications folder and opens it. Run it again to update; the version it replaces is kept beside it as a zip. A copy built from source is signed only for your Mac, so macOS may ask for permissions again after an update. Never turn off Gatekeeper to open someone else's build.

## iPhone app

You need Xcode with iOS support, an Apple Account added in **Xcode → Settings → Apple Accounts**, and Developer Mode on the iPhone (**Settings → Privacy & Security → Developer Mode**). Connect the iPhone with a cable, unlock it, and run

```sh
scripts/install-iphone.sh
```

It signs with your own account and installs **Skydive Remote**. The first time, trust your account on the iPhone in **Settings → General → VPN & Device Management**.

On the Mac choose **Remote → Set Up & Pair iPhone → Pair iPhone**, and scan the code in the app.

With a free Apple Account the app stops opening after 7 days. Run `scripts/install-iphone.sh` again. A paid membership lasts a year.

## Set up once, with the web page

1. Click **Remote** next to the clock and choose **Set Up & Pair iPhone**.
2. Allow **Screen Recording** to see the display and **Accessibility** to control the Mac.
3. Choose **Connect** to create your private address. Tailscale may ask you to approve HTTPS once.
4. Scan the QR code. In Safari choose **Share → Add to Home Screen**, then open Skydive Remote from there.
5. Choose **Pair iPhone** on the Mac and enter it on the phone.

The phone stays paired until you unpair it, quit Remote, or leave it unused for a week. After Remote restarts, pair again and turn on sharing and touch control again. That is deliberate. See [SECURITY.md](SECURITY.md).

## Use it

- **Show screen** shows the main display.
- **Ask Skydive** sends typed text to Skydive. Keep Skydive open in typing mode with an empty box.
- **Touch control** (hand icon) sends your touches to the Mac. Tap to click, tap twice to double-click, drag to scroll, hold to right-click, hold then drag to move something. In full screen, tap a black bar or use two fingers to bring the controls back.
- **Type on Mac** types into the active Mac app.
- **Stop Skydive** asks Skydive to stop. Hiding the screen or closing the page does not stop a task.
- **Tap to talk** is optional and needs [BlackHole 2ch](https://existential.audio/blackhole/) selected as the Mac's input. Audio goes one way, from phone to Mac. Other Mac apps using the default input can hear it too. Choose your normal input again when you finish.

Keep the Mac awake and unlocked. Remote stops working while it is locked.

## If something is wrong

- **The page does not load:** check that Tailscale is on for both devices and that Remote is running.
- **“Sign in to Tailscale with the same account”:** the phone is on a different Tailscale user. Shared users are refused on purpose.
- **“Pair this phone again”:** Remote restarted or the phone was removed. Get a new code.
- **A permission is on but Remote says it is off:** remove the old Skydive Remote entry in System Settings, then allow it again.

To uninstall, choose **Turn Off Private Address** in the menu, quit Remote, move the app to the Trash and remove it from Screen Recording and Accessibility.

## Development

```sh
CONFIG=debug scripts/build-mac.sh
scripts/test-gate.sh
scripts/test-listener.sh
scripts/test-address.sh
scripts/test-app.sh
python3 scripts/test-mac.py
swift test --package-path Mac
scripts/test-phone.sh
scripts/test-off.sh
scripts/install-iphone.sh --check
```

`scripts/stand-in.py` answers in Claude's place for simulator tests, and only debug builds for the simulator can use it.

`scripts/test-web.cjs` drives the phone page with Playwright. `Remote --demo` runs a simulated Mac that never reads the display or sends input. Its pairing code is **demo**. See [RELEASING.md](RELEASING.md) to publish a signed build.

## License

[Apache License 2.0](LICENSE). Based on [sreedharsreeram/skydive-remote-control](https://github.com/sreedharsreeram/skydive-remote-control) at commit ffce22e (MIT). See [NOTICE](NOTICE) and [ThirdParty.txt](ThirdParty.txt).
