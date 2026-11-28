# Phase 7 phone checks: Git on your phone

**Status:** ready for the owner, prepared in Phase 7 W7 (PHASE_7_PLAN W7, *The exit*). About 25 minutes on one phone, and you need a GitHub account (or GitLab, Codeberg, Bitbucket — anything with tokens). It can be done in the same sitting as [PHASE_3_PHONE_CHECKLIST.md](PHASE_3_PHONE_CHECKLIST.md), [PHASE_4_PHONE_CHECKLIST.md](PHASE_4_PHONE_CHECKLIST.md), [PHASE_5_PHONE_CHECKLIST.md](PHASE_5_PHONE_CHECKLIST.md) and [PHASE_6_PHONE_CHECKLIST.md](PHASE_6_PHONE_CHECKLIST.md), with this checklist's APK, which has everything theirs has. Results go into [PHASE_7_REPORT.md](PHASE_7_REPORT.md) §8. Non-blocking for Phase 7's acceptance unless the owner decides otherwise.

Git has passed on five emulators (Android 8.0 to 16) and on Test Lab's Pixel 8a, including a clone, a push and a conflicting pull, and the budgets on a 10,000-file repository (PHASE_7_REPORT §4, §7). Your phone adds what those can't:
- **A real host over the real internet.** Every automated clone and push so far has been to a server running on the device itself, over HTTP on 127.0.0.1. GitHub over HTTPS, with a real token, is only proven here.
- **SSH against a real host.** CI proves the client — a key made with a passphrase only the Keystore holds, and GitHub's handshake refused at an unknown host key — but never an authenticated clone (PHASE_7_REPORT §9.2). This is the one path no gate covers.
- **Your keyboard in the commit box,** and a diff on a phone-sized screen under your own finger.

## 0. What you need

- An arm64 Android phone with Android 8.0 or newer and about 1 GB free.
- A GitHub account, and **a personal access token** with the `repo` scope (GitHub → Settings → Developer settings → Personal access tokens → Fine-grained or classic; give it read and write to one small test repository). Make the test repository first, with a README in it, and keep it small.
- Gboard, or your usual keyboard (say which).
- **The APK:** on GitHub, signed in, **Actions →** the exit-gate run **→ Artifacts → `codeforge-phone-profile-arm64`**. It is a zip holding one APK, the profile build with the arm64 runtime, about 176 MB. Unzip it, open the APK on the phone, and allow "install unknown apps" for your browser or file manager when asked. With adb: `adb install codeforge-phone-profile-arm64.apk`.
- Uninstall any earlier CodeForge build first: every CI build is signed with its own throwaway key, so Android refuses to install over another one.
- **A word of care:** the token you type is sealed on the device with a key that cannot leave it, and CodeForge never sends it anywhere but the host it belongs to. Still, use a token you can revoke, and revoke it when you are done.

## 1. Install, and your identity (3 minutes)

1. Install the APK, open CodeForge, and wait on Home until the runtime chip is green.
2. **Settings → Source control.** Type your name and your email — the ones you want on your commits — and leave the screen.
   - **Check:** coming back to the screen shows them again.
   - **Write down:** whether anything about the screen was unclear.

## 2. Clone from GitHub over HTTPS (6 minutes)

1. Home → **Clone repository**. Paste your repository's HTTPS URL (`https://github.com/<you>/<repo>.git`). The project's name fills itself in from the URL; change it if you like.
2. Tap **Clone**.
   - **Check:** a dialog asks for the host (`github.com`), a user name and a token, with *Remember on this device* on. Type your GitHub user name and paste the token.
   - **Check:** a progress sheet counts the objects, with *Stop* beside it. On a phone network this may take a few seconds.
   - **Check:** the project opens, and its files are there.
   - **Write down:** roughly how long from *Clone* to the files, and whether the progress ever looked stuck.
3. Open the *Source control* panel (the branch chip in the status strip, or the activity bar).
   - **Check:** the header names your branch and `origin/<branch>`, with no changes under it.
4. **Try a wrong token once, on purpose** (it is the only way to see the refusal): Settings → Source control → *Accounts* → remove the `github.com` entry, then **Pull** from the panel and type a token with one character changed.
   - **Check:** it is refused with a message about authentication, not a crash or a hang, and *Accounts* does not keep the wrong one.
   - Pull again with the right token and let it be remembered.

## 3. A commit with your keyboard, and a push (6 minutes)

1. Open the README, type a line of your own at the end, and save.
2. In the panel's *Changes*: **Check:** the file is listed, with `M` in its colour, and the explorer shows it in the same colour.
3. Tap the file. **Check:** the editor shows the diff — your line as an addition, against the last commit — with *Revert this change* on it and a banner saying what it is compared with.
   - Tap **Revert this change**. **Check:** your line goes.
   - **Undo** (the palette's *Undo*, or Ctrl+Z on a keyboard). **Check:** your line is back, and the diff still shows it as an addition.
   - **Write down:** how the diff reads on your screen — the colours, whether the changed lines are findable, whether anything is cut off.
4. Tap **Stage** on the file, then write a commit message in the box **with Gboard**.
   - **Check:** the box takes a long message, and Gboard's suggestion strip does not hide the *Commit* button.
   - **Write down:** whether Enter in the box makes a new line (it should; *Commit* is the button).
5. Tap **Commit**.
   - **Check:** *Changes* is empty, the header says 1 ahead, and *History* has your commit at the top with your name and the message.
6. Tap **Push**.
   - **Check:** progress, then the header says neither ahead nor behind.
   - **Open the repository on github.com in a browser. Check:** your commit is there, with the name and email from §1, and the README has your line.
   - **Write down:** how long the push took, roughly.

## 4. A branch, and the terminal's git (3 minutes)

1. In the panel's *Branches*, create a branch (any name) and switch to it.
   - **Check:** the status strip's branch chip changes, and the header names the new branch with *No upstream: Push sets one*.
2. Open a terminal in the project and run `git status` and `git log -1`.
   - **Check:** git agrees with the panel: the same branch, the same last commit, the same author.
   - **Write down:** anything that disagreed. (CodeForge's git and the terminal's git are the same binary on the same files; this is the check that they stay the same person and the same repository.)
3. Switch back to the first branch in the panel.

## 5. SSH, the path no gate covers (5 minutes)

1. **Settings → Source control → SSH key → Create a key.**
   - **Check:** a key appears with its public half (`ssh-ed25519 AAAA… codeforge`), and a button to copy it. The passphrase is never shown: only the Keystore holds it.
2. Copy the public key and add it on GitHub (Settings → SSH and GPG keys → New SSH key).
3. Home → **Clone repository**, this time with the SSH URL (`git@github.com:<you>/<repo>.git`), under a new project name.
   - **Check:** the first time, CodeForge shows github.com's host key fingerprint and asks whether to trust it. Compare it with GitHub's published fingerprint (`SHA256:+DiY3wvvV6TuJJhbpZisF/zLDA0zPMSvHdkr4UvCOqU` for ed25519) and accept.
   - **Check:** the clone runs and the project opens, with no prompt for a passphrase — the app answers that itself.
   - **Write down:** anything that failed here, with the message. **This is the most valuable check in the list:** an authenticated SSH clone against a real host has never run outside a person's hands.
4. Make a small change, commit and **Push** over SSH. **Check:** it lands on the website.

## 6. A big repository, if you have the patience (2 minutes)

1. Clone something large over HTTPS — a few thousand files (for example a documentation repository you know). Watch the progress and the app while it runs.
   - **Check:** the app stays responsive: you can scroll Home, open Settings, and the clone goes on.
   - **Write down:** whether anything stuttered. On the Pixel 8a, with a 10,000-file repository from the device itself, 1.7 % of frames took over 32 ms and none was frozen.
2. Open it and look at the panel's *Changes* with the repository clean.
   - **Write down:** roughly how long the panel takes to show its first status. The budget is 500 ms at the 95th percentile and the measured figure is 136.5 ms, both on the device's own clone.

## 7. What to send back

- §2: how the clone and the credential dialog went, and what the wrong token did.
- §3: the most important part after §5: Gboard in the commit box, the diff on your screen, and the commit as GitHub shows it.
- §5: the SSH clone — whether it worked, and the exact message if it did not.
- Each **Check** that did not hold, anywhere.
- The phone's model and Android version, your keyboard, and roughly what network you were on.
- Anything that looked wrong, unclear or slow, with a screenshot if you can.
- **Revoke the token** when you are done, and remove the SSH key from GitHub if you would rather not keep it.
