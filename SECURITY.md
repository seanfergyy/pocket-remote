# Security

A paired phone with touch control on can do nearly anything you can do at the Mac, including typing into Terminal. Treat a paired, unlocked phone like an unlocked Mac.

## How access works

1. Remote listens on `127.0.0.1` only. Tailscale Serve provides HTTPS inside your tailnet.
2. Every request must carry the Tailscale identity of this Mac's own user, on this Mac's own address. Other people on the tailnet, shared users, tagged devices, Tailscale Funnel and other public tunnels are refused. With no confirmed owner, everything is refused.
3. A phone must pair with an 8-character code shown on the Mac. It works once, expires in 5 minutes and is cancelled after 5 wrong tries.
   - **iPhone app:** the Secure Enclave makes a private key that cannot leave the iPhone and needs Face ID, Touch ID or the passcode each time it signs. The Mac stores only the public key. To connect, the app signs a random challenge that works once and lasts 60 seconds, together with this Mac's address, and gets a random token kept in memory. The session ends after 10 idle minutes, 12 hours, or 2 minutes with the app in the background. The app connects only to `https://<mac>.<tailnet>.ts.net:8443`, never follows redirects, and hides the picture in the app switcher.
   - **Web page:** Safari keeps a random 256-bit token without asking for Face ID, so it is weaker. Turn off **Allow web page** once the app is paired.
4. Screen sharing and touch control are separate switches, off at each start. Touch control turns off after 30 minutes without input. The menu bar shows **Viewing** while a phone is receiving the screen.
5. Everything stops while the Mac is locked. **Pause Remote** cuts access at once, and any phone can be removed individually.

Remote runs no server of its own, has no analytics, and does not store frames, audio or instructions. Skydive's own data handling is up to OpenAI.

## iPhone control

This part is switched off in this version, because it needs a helper app that isn't published yet. The app has no address for a helper, so it can't start or contact one. This is how the app's side of it is meant to work.

The iPhone side is separate from the Mac side. Starting a task on the iPhone first ends the Mac session, so nothing on the iPhone can reach the Mac through this app.

- **What Claude gets:** your request, and the names, text and values of controls in apps you allowed, sent to Anthropic's API with your own key. Password and one-time code fields are removed first. No pictures are sent.
- **Which apps:** each app needs your permission once or always. Banking, password and similar apps start switched off. Skydive Remote and the helper can never be controlled.
- **What needs a yes:** anything that looks like sending, posting, sharing, calling, buying, booking, deleting, signing in, agreeing or installing, every switch, and every step on sensitive Settings pages. The app decides this from the screen itself. Claude can make a step count as riskier, never as safer. After your yes the screen is read again, and nothing happens if it changed. A no ends the task.
- **Limits:** 40 steps, 10 working minutes and $0.50 for one task, and a monthly limit you choose.
- **The helper:** the app only talks to a helper on this same iPhone, after a pairing you allow there, and encrypts and signs every request.
- **Your key and the pairing** are in the iPhone's Keychain, only readable while it is unlocked and never copied to backups or other devices.

### Known limits of iPhone control

- The words that mark a risky step are English. In another language every tap asks first.
- **A button can lie about itself.** An app or web page that labels a "Buy" button "Next" can get past the word check. Keep important apps off the list, and watch.
- **Text on screen can mislead Claude.** The rules above don't trust Claude, but steps that look harmless happen without asking.
- **Developer Mode is on** for as long as you use an app you built yourself. It makes the iPhone easier to attack for someone who has it unlocked in their hands with a computer.

## Review (December 2026)

The code was reviewed before this release and the problems found were fixed here. It was a source review with automated tests, not an independent audit or penetration test.

## Known limits

- **Remember paired iPhones** is off by default. It saves public keys in the login Keychain. Another program running as you might be able to replace that list with its own key. With the switch off, phones are only held in memory.
- **The 2 minute background limit** is applied by the iPhone app. The Mac applies the 10 minute and 12 hour limits itself.
- **A stolen, unlocked phone** can use the bridge until you remove it or quit Remote.
- **Your Tailscale account** is part of the lock. Turn on two-factor sign-in with its identity provider.
- **Programs already running on your Mac as you** are not kept out. They can fake the identity header locally, though they still need a token, key or code. If Remote is not running, one could answer on its port, so choose **Turn Off Private Address** if you stop using it. Unless you turn on **Remember paired iPhones**, paired phones are kept in memory, so such a program cannot add itself.
- **Text on screen can mislead Skydive.** A web page or message may contain instructions aimed at it. Watch consequential tasks and do not approve prompts you did not expect.
- **The preview includes everything visible** on the main display, including notifications and passwords shown in plain text.
- **Voice** goes to the Mac's default input, where other apps may hear it.

## Reporting a problem

Use the repository's private vulnerability reporting on GitHub. Do not put addresses, codes or screen captures in a public issue.
