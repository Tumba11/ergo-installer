# Ergo installer

A one-click installer for a private AI chat window on your own computer. No code, no Docker, no admin rights.

**You, then Open WebUI (the chat window), then LiteLLM (the translator), then Amazon Bedrock, then Ergo.**

Open WebUI and LiteLLM both listen on your computer only (127.0.0.1). Nothing is opened to the internet. You pay Amazon only when you send a message, and a short chat is usually well under a cent.

![How the Ergo installer works: browser to Open WebUI to LiteLLM to Amazon Bedrock, with the installer, helper, secrets, and IAM policy](docs/images/architecture.png)

[![Windows installer test](../../actions/workflows/windows-test.yml/badge.svg)](../../actions/workflows/windows-test.yml)

## Status

- **Mac:** the steps were run for real on a Mac. The `install-mac.sh` script that automates them was written afterward, then syntax-checked, shellchecked, and run in a Linux test mode with fake keys. It has not been executed on a Mac.
- **Windows:** passed automated testing on a clean Windows machine (GitHub Actions, fake keys). Not yet tested with a real Amazon Bedrock call. Report problems in Issues.
- **Docker (optional):** `docker-compose.yml` is untested. It parses as YAML and the reference installs ran without Docker.
- **`iam-policy.json` (tighter permissions):** written from AWS docs and never run against a live account. The AWS managed policy `AmazonBedrockFullAccess` is the one that has been run end to end.

## What you need

- An AWS account with a credit card on it (AWS is Amazon's cloud).
- A Mac, or a Windows 10 or 11 PC.
- A browser, a steady internet connection, and about 3 GB of free disk space.

## One rule before you start

Never paste your AWS keys into any chat or AI. Your keys go in one place only: the installer prompt on your own computer, where the secret part is hidden as you type. If a key ends up in a chat window by accident, delete it in AWS and make a new one.

## Step 1: Get an AWS account

Go to aws.amazon.com and create an account. Then:

1. Turn on multi-factor sign-in (MFA) for the main "root" login.
2. Do not create access keys for the root login.

A brand-new account can take a while to activate, sometimes up to a couple of hours. If your first test message fails right after signing up, that is the most common reason. Wait and try again.

## Step 2: Make a Bedrock-only user and get its keys

In the AWS console:

1. Open IAM, then Users, then Create user. Name it anything, like `ergo-user`.
2. If a console login option appears, leave it off. This user is for the installer only.
3. Give it permission to use Bedrock. Pick one:
   - Simple and proven: attach the AWS managed policy `AmazonBedrockFullAccess`.
   - Tighter: use `iam-policy.json` from this repo (it only allows what Ergo needs, but it is untested on a live account, so if you get "access denied," try the simple option).
4. Open the new user, go to Security credentials, and choose Create access key. On the "Access key best practices and alternatives" page, choose Other, then Next.
5. You will see an Access key ID and a Secret access key. The secret shows once. Keep that window open (or save it in your password manager) until the install is done, then delete any downloaded key file.

## Step 3: Set a $25 monthly budget (your smoke alarm)

1. In AWS go to Billing and Cost Management, then Budgets, then Create budget, then Use a template (simplified), then Monthly cost budget. If AWS first suggests an "AI cost budget" template, do not stay on it.
2. Set the amount to $25.
3. Make sure these three email alerts exist, and add any that are missing: 85 percent actual ($21.25), 100 percent actual ($25), and 100 percent forecasted.
4. Put your email on all three and save.

A monthly cost budget sends email only. It does not shut anything off, and AWS updates the numbers with a delay of many hours.

## Step 4: Get the installer

Click the green **Code** button on this page, then **Download ZIP**, and extract it. Windows users can also grab `Ergo-Windows-Installer.zip` from this repo (right-click, Extract All).

On a Mac you need `install-mac.sh` and `ergo-helper.py` in the same folder. On Windows you need `install-windows.ps1` and `ergo-helper.py` in the same folder.

## Step 5A: Install on a Mac

1. Open Terminal (Command and Space, type Terminal, press Return).
2. Go to the folder, for example:
   ```
   cd ~/Downloads/ergo-installer
   ```
3. Optional practice run that changes nothing:
   ```
   bash install-mac.sh --dry-run
   ```
4. The real install (do not use sudo):
   ```
   bash install-mac.sh
   ```
5. It asks for your Access key ID and your Secret access key (hidden as you type, press Return).
6. It then offers one tiny test message to Ergo to check those keys before the long install. It costs a fraction of a cent. Type `y`. If the check fails, the installer stops and shows why (wrong key, missing permission, or an account AWS has not opened Bedrock to yet), so you are not waiting through a 10 minute install for nothing.
7. It asks whether to store the secret key in the macOS Keychain instead of a file. Press Return for yes. The `aws.env` file then holds only the key ID and region.
8. It asks for an email for your local login. Any email works and it never leaves your Mac.
9. Around step 5 it installs the two programs and goes quiet for a few minutes. That is normal. Do not close the window.

If a pop-up asks you to install Command Line Developer Tools, click Cancel. Nothing here needs it.

## Step 5B: Install on Windows

1. Open normal PowerShell from the Start menu (not "Run as administrator").
2. Go to the folder, for example:
   ```
   cd $HOME\Downloads\ergo-installer
   ```
3. Optional practice run that changes nothing:
   ```
   powershell -ExecutionPolicy Bypass -File .\install-windows.ps1 -DryRun
   ```
4. The real install:
   ```
   powershell -ExecutionPolicy Bypass -File .\install-windows.ps1
   ```
5. It prints a short status note about Windows testing. That is a heads-up, not an error.
6. It asks for your Access key ID, your Secret access key (hidden), and an email for your local login.
7. At step 4 it can sit quiet for 5 to 10 minutes. Do not close the window.
8. At the end it offers the one tiny paid test message. Type `y` or `n`.

## First login

1. Open http://localhost:8080 in a browser.
2. Sign in with the email you typed and the password the installer made. The password is in `openwebui.env` inside the `ergo-stack` folder in your home folder (line starting `WEBUI_ADMIN_PASSWORD`). On Windows: `notepad $env:USERPROFILE\ergo-stack\openwebui.env`. Copy it into your password manager and do not share that file.
3. Pick Ergo in the model list and say hi. Ergo thinks before it answers, so give it a few seconds.

There is no sign-up link on purpose. Only the account you made can get in. It starts by itself when you log in to your computer and restarts if it stops.

## Optional: reach it from your phone with Tailscale

Skip this if you only want Ergo on one computer. Tailscale makes a private network between your own devices.

1. Install Tailscale on the computer running Ergo and on your phone, signed in to the same account. The Personal plan is free (up to 6 users; check their pricing page for current terms).
2. On the computer run:
   ```
   tailscale serve --bg 8080
   ```
3. Open the private `https://DEVICE.TAILNET.ts.net` link it prints on your phone. It only works while the computer is awake.

**Never use Tailscale Funnel** (`tailscale funnel`). Funnel makes the link public. To turn Serve off: `tailscale serve --bg 8080 off`.

## Uninstall

Stop it and remove auto-start, keeping your chats and keys:

- Mac: `bash install-mac.sh --uninstall`
- Windows: `powershell -ExecutionPolicy Bypass -File .\install-windows.ps1 -Uninstall`

Delete everything, including chats and saved keys (cannot be undone):

- Mac: `rm -rf ~/ergo-stack`, and if you stored the key in the Keychain: `security delete-generic-password -s com.ergo.aws`
- Windows: `Remove-Item -Recurse -Force "$env:USERPROFILE\ergo-stack"`

This does not touch AWS. To fully clean up, delete the access key (and the user) in AWS.

## Troubleshooting

The installer is safe to run again. It keeps existing key and login files.

- **Test message failed.** Usual causes: a brand-new AWS account still activating (`Access to Bedrock models is not allowed for this account`), a mistyped key, or the model not being available in your region (default `us-east-1`). On a Mac the installer checks this before the long install and prints the reason. If you pasted a wrong key, delete `aws.env` in the `ergo-stack` folder (Mac with Keychain: also run `security delete-generic-password -s com.ergo.aws`) and run the installer again. Re-check with `bash install-mac.sh --verify-only --test` (Mac) or `powershell -ExecutionPolicy Bypass -File .\install-windows.ps1 -VerifyOnly -Test` (Windows).
- **Access denied (403).** Missing permissions or a new-account hold. If you used the tighter policy, try `AmazonBedrockFullAccess`.
- **"LiteLLM did not start" or "Open WebUI did not start."** Read the logs in the `logs` folder inside `ergo-stack`. Mac: `litellm.err.log` and `openwebui.err.log`. Windows: `litellm.log` and `openwebui.log`.
- **Port 8080 in use.** Quit the other program, or use another port, for example `OWUI_PORT=8081 bash install-mac.sh`, then browse to port 8081.
- **"uv did not install."** Open a fresh Terminal or PowerShell window and run the installer again.
- **Windows refused the scheduled task.** Some work laptops block it. The installer falls back to the Startup folder, so Ergo starts at login but will not restart itself if it stops.
- **Ergo sees a file's name but not its contents.** Turn on File Context by hand: in Open WebUI go to Admin, Models, Ergo, and tick File Context.

## What is in this repo

| File | What it does |
| --- | --- |
| `install-mac.sh` | macOS installer. Installs `uv`, two Python 3.11 environments under `~/ergo-stack`, writes the LiteLLM config and locked env files, and two launchd agents that start at login. Options: `--dry-run`, `--yes`, `--test`, `--no-test`, `--verify-only`, `--uninstall`. |
| `install-windows.ps1` | The same for Windows, using Scheduled Tasks at logon. Options: `-DryRun`, `-Yes`, `-Test`, `-NoTest`, `-VerifyOnly`, `-Uninstall`. |
| `Ergo-Windows-Installer.zip` | Windows files bundled for download: script, helper, README, IAM policies, and license. |
| `ergo-helper.py` | Small helper. `configure-model` turns on File Context for Ergo. `test-chat` sends the paid test message through LiteLLM. `check-aws` sends it straight to Bedrock before the long install (needs `boto3`, which the Mac installer supplies with `uv run`). |
| `litellm-config.yaml` | LiteLLM model entry (`bedrock/converse/global.amazon.ergo-1.0`, region `us-east-1`). Reads keys from environment variables, never from the file. |
| `docker-compose.yml` | Optional Docker version (untested). Images pinned to Open WebUI `0.13.5` and LiteLLM `v1.112.2`, both bound to 127.0.0.1. |
| `.env.example` | Placeholders only, for the Docker option. The scripts write real env files themselves with owner-only permissions. |
| `iam-policy.json`, `iam-policy-nova-micro.json` | Least-privilege Bedrock policies for Ergo 1.0 and for Amazon Nova Micro (cheaper option, not yet run through this stack). |
| `.github/workflows/windows-test.yml` | The Windows test: parse check, dry run, real install with fake keys, health checks, uninstall. It makes no AWS calls. |

Defaults: model Amazon Ergo 1.0 (`global.amazon.ergo-1.0`) in `us-east-1`. To use a different model, set `ERGO_MODEL_ID` before running (for example `us.amazon.nova-micro-v1:0`) and attach the matching IAM policy.

## Notes

- Secrets live in owner-only env files (or, on a Mac if you choose, the login Keychain), load at start time, and are never printed or passed on a command line.
- Open WebUI's name and branding are left alone, per its license.
- This is an unofficial community installer. It is not affiliated with or endorsed by Amazon, LiteLLM, or Open WebUI.

## Reporting problems

Open an Issue. If you ran the Windows installer against a real Bedrock account, whether it worked or not, please say so. That is the missing test.

## License

MIT. See `LICENSE`.
