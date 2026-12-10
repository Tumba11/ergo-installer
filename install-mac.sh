#!/usr/bin/env bash
# Ergo stack installer for macOS. No Docker, no sudo, no Homebrew.
#
# What it sets up (everything lives under one folder, default ~/ergo-stack):
#   Open WebUI (chat window, 127.0.0.1:8080) -> LiteLLM (translator, 127.0.0.1:4000) -> Amazon Bedrock
# Both run as user-level launchd agents that start at login and restart if they stop.
#
# It does NOT create an AWS account, users, keys, or budgets. Do those first (see README.md).
# It sends nothing to AWS unless you say yes to the one small test message, asked right after you
# enter your keys so a bad key or a blocked account stops the script before the long install.
#
# Usage:  bash install-mac.sh [--dry-run] [--yes] [--test | --no-test] [--verify-only] [--uninstall]
#   --dry-run      print what would happen, change nothing
#   --yes          do not ask questions; needs AWS keys and admin email in the environment.
#                  It never sends the paid test message unless you also pass --test
#   --test         send the one tiny test message (costs a fraction of a cent) without asking
#   --no-test      skip the paid test message
#   --verify-only  only run the health checks and (if you agree) the test message
#   --uninstall    stop and remove the launchd agents; keeps your data and keys
#
# Optional environment overrides:
#   ERGO_HOME (default ~/ergo-stack), AWS_REGION (us-east-1), ERGO_MODEL_ID (global.amazon.ergo-1.0),
#   OPEN_WEBUI_VERSION (0.13.5), LITELLM_VERSION (1.112.2), OWUI_PORT (8080), LITELLM_PORT (4000)
#   AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY, WEBUI_ADMIN_EMAIL (used on first run only)
#
# macOS gotcha this script avoids: running /usr/bin/python3, git, or make on a fresh Mac pops up the
# Command Line Developer Tools install dialog. We use only uv-managed Python, curl, openssl, launchctl.

set -euo pipefail
umask 077

ERGO_HOME="${ERGO_HOME:-$HOME/ergo-stack}"
AWS_REGION="${AWS_REGION:-us-east-1}"
ERGO_MODEL_ID="${ERGO_MODEL_ID:-global.amazon.ergo-1.0}"
OPEN_WEBUI_VERSION="${OPEN_WEBUI_VERSION:-0.13.5}"
LITELLM_VERSION="${LITELLM_VERSION:-1.112.2}"
BOTO3_VERSION=1.44.22
UV_VERSION=0.13.13
KEYCHAIN_SERVICE="com.ergo.aws"
OWUI_PORT="${OWUI_PORT:-8080}"
LITELLM_PORT="${LITELLM_PORT:-4000}"
LABEL_LITELLM="com.ergo.litellm"
LABEL_OWUI="com.ergo.openwebui"
AGENT_DIR="$HOME/Library/LaunchAgents"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

DRY_RUN=0 ASSUME_YES=0 RUN_TEST=ask VERIFY_ONLY=0 UNINSTALL=0
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=1 ;;
    --yes) ASSUME_YES=1 ;;
    --test) RUN_TEST=yes ;;
    --no-test) RUN_TEST=no ;;
    --verify-only) VERIFY_ONLY=1 ;;
    --uninstall) UNINSTALL=1 ;;
    -h|--help) sed -n '2,28p' "${BASH_SOURCE[0]}"; exit 0 ;;
    *) echo "Unknown option: $arg (try --help)"; exit 2 ;;
  esac
done

say() { printf '\n==> %s\n' "$*"; }
note() { printf '    %s\n' "$*"; }
die() { printf '\nSTOPPED: %s\n' "$*" >&2; exit 1; }
run() { if [ "$DRY_RUN" = 1 ]; then printf '    [dry-run] %s\n' "$*"; else "$@"; fi; }
ask_yes() { # ask_yes "question" -> 0 if yes. Never auto-yes: used for the paid test.
  [ "$ASSUME_YES" = 1 ] && return 1
  local reply; read -r -p "$1 [y/N] " reply || true
  case "$reply" in y|Y|yes|YES) return 0 ;; *) return 1 ;; esac
}
ask_default_yes() { # ask_default_yes "question" -> 0 unless the answer is no. --yes answers no.
  [ "$ASSUME_YES" = 1 ] && return 1
  local reply; read -r -p "$1 [Y/n] " reply || true
  case "$reply" in n|N|no|NO) return 1 ;; *) return 0 ;; esac
}
write_file() { # write_file path mode  (content on stdin)
  local path="$1" mode="$2"
  if [ "$DRY_RUN" = 1 ]; then cat >/dev/null; printf '    [dry-run] would write %s\n' "$path"; return 0; fi
  cat >"$path"; chmod "$mode" "$path"
}
env_value() { # env_value file KEY -> value (no quotes handling needed, we write plain values)
  grep -E "^$2=" "$1" 2>/dev/null | head -n1 | cut -d= -f2- || true
}
wait_for() { # wait_for url seconds
  local i=0
  while [ "$i" -lt "$2" ]; do
    curl -s -o /dev/null "$1" && return 0
    i=$((i + 2)); sleep 2
  done
  return 1
}

# ---------------------------------------------------------------- uninstall
if [ "$UNINSTALL" = 1 ]; then
  say "Stopping and removing the launchd agents (your data and keys in $ERGO_HOME stay put)"
  for label in "$LABEL_OWUI" "$LABEL_LITELLM"; do
    run launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
    run rm -f "$AGENT_DIR/$label.plist"
  done
  note "To delete everything including chats and keys: rm -rf \"$ERGO_HOME\" (this cannot be undone)."
  exit 0
fi

# ---------------------------------------------------------------- 1. preflight
say "1/9 Checking this Mac"
if [ "$(uname -s)" != "Darwin" ] && [ "${ERGO_ALLOW_NON_MAC:-0}" != 1 ]; then
  die "This script is for macOS. (Set ERGO_ALLOW_NON_MAC=1 only to test the file steps on another OS.)"
fi
[ "$(id -u)" -ne 0 ] || die "Do not run this with sudo. It installs for your user only."
note "Chip: $(uname -m). Install folder: $ERGO_HOME. Region: $AWS_REGION. Model: $ERGO_MODEL_ID"
for port in "$OWUI_PORT" "$LITELLM_PORT"; do
  if [ "$VERIFY_ONLY" = 0 ] && curl -s -o /dev/null "http://127.0.0.1:$port/" 2>/dev/null; then
    if [ ! -f "$ERGO_HOME/openwebui.env" ]; then die "Port $port is already in use by something else. Free it or set OWUI_PORT / LITELLM_PORT."; fi
  fi
done
[ -f "$SCRIPT_DIR/ergo-helper.py" ] || die "ergo-helper.py must sit next to this script."

if [ "$VERIFY_ONLY" = 1 ]; then
  say "Verify only"
  wait_for "http://127.0.0.1:$LITELLM_PORT/health/liveliness" 10 || die "LiteLLM is not answering on port $LITELLM_PORT. Check $ERGO_HOME/logs/litellm.err.log"
  wait_for "http://127.0.0.1:$OWUI_PORT/" 10 || die "Open WebUI is not answering on port $OWUI_PORT. Check $ERGO_HOME/logs/openwebui.err.log"
  note "Both services are up."
  SKIP_TO_TEST=1
else
  SKIP_TO_TEST=0
fi

if [ "$SKIP_TO_TEST" = 0 ]; then
# ---------------------------------------------------------------- 2. uv
say "2/9 Installing uv (a tool that gives each app its own sealed Python)"
export PATH="$HOME/.local/bin:$PATH"
if command -v uv >/dev/null 2>&1; then
  note "uv already installed: $(uv --version)"
else
  note "Downloading uv $UV_VERSION from astral.sh into ~/.local/bin (user level, no sudo)."
  if [ "$DRY_RUN" = 1 ]; then note "[dry-run] curl -LsSf https://astral.sh/uv/$UV_VERSION/install.sh | sh"; else curl -LsSf "https://astral.sh/uv/$UV_VERSION/install.sh" | sh; fi
  command -v uv >/dev/null 2>&1 || [ "$DRY_RUN" = 1 ] || die "uv did not install. Open a new Terminal window and run this script again."
fi

# ---------------------------------------------------------------- 3. folders
say "3/9 Creating folders"
for d in "$ERGO_HOME" "$ERGO_HOME/data" "$ERGO_HOME/logs" "$ERGO_HOME/bin"; do run mkdir -p "$d"; done
run chmod 700 "$ERGO_HOME"

# ---------------------------------------------------------------- 4. AWS keys, checked before the long install
say "4/9 Checking your AWS keys before the long install"
have_aws_env=0
if [ -f "$ERGO_HOME/aws.env" ]; then
  note "aws.env already exists, keeping it."
  have_aws_env=1
  key_id="$(env_value "$ERGO_HOME/aws.env" AWS_ACCESS_KEY_ID)"
  key_secret="$(env_value "$ERGO_HOME/aws.env" AWS_SECRET_ACCESS_KEY)"
  if [ -z "$key_secret" ] && [ "$DRY_RUN" = 0 ]; then
    key_secret="$(security find-generic-password -s "$KEYCHAIN_SERVICE" -a "$key_id" -w 2>/dev/null)" \
      || die "aws.env has no secret key and the Keychain has none for $key_id. Delete aws.env and run this script again."
  fi
else
  key_id="${AWS_ACCESS_KEY_ID:-}"; key_secret="${AWS_SECRET_ACCESS_KEY:-}"
  if [ "$DRY_RUN" = 1 ]; then key_id="${key_id:-DRYRUN}"; key_secret="${key_secret:-DRYRUN}"; fi
  if [ -z "$key_id" ] || [ -z "$key_secret" ]; then
    [ "$ASSUME_YES" = 0 ] || die "--yes needs AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY in the environment."
    note "Paste the access key from your Bedrock-only IAM user. Typing is hidden and nothing is echoed."
    read -r -p "    Access key ID: " key_id
    read -r -s -p "    Secret access key: " key_secret; echo
  fi
  [ -n "$key_id" ] && [ -n "$key_secret" ] || die "Both AWS values are required."
fi

do_check=0
if [ "$RUN_TEST" = no ]; then note "Skipping the key check (--no-test)."
elif [ "$DRY_RUN" = 1 ]; then note "[dry-run] would offer one tiny test message to check the keys (costs a fraction of a cent)"
elif [ "$RUN_TEST" = yes ]; then do_check=1
elif ask_yes "Check these keys with ONE tiny test message to Ergo now? It costs a fraction of a cent and catches key or account problems before the 5 to 10 minute install."; then do_check=1
fi
if [ "$do_check" = 1 ]; then
  if ! AWS_ACCESS_KEY_ID="$key_id" AWS_SECRET_ACCESS_KEY="$key_secret" AWS_REGION="$AWS_REGION" ERGO_MODEL_ID="$ERGO_MODEL_ID" \
    uv run --quiet --no-project --python 3.11 --with "boto3==$BOTO3_VERSION" "$SCRIPT_DIR/ergo-helper.py" check-aws; then
    if [ "$have_aws_env" = 1 ]; then
      note "To enter different keys, delete $ERGO_HOME/aws.env and the Keychain item (see README), then run this script again."
    else
      note "Nothing was saved, so the script will ask for your keys again next time."
    fi
    die "The key check failed (reason above). Stopped before the long install."
  fi
fi

if [ "$have_aws_env" = 0 ]; then
  secret_line="AWS_SECRET_ACCESS_KEY=$key_secret"
  if [ "$(uname -s)" = "Darwin" ] && [ "$DRY_RUN" = 0 ] && ask_default_yes "Store the secret key in the macOS Keychain instead of a file?"; then
    # Sent through stdin so the secret never appears in the process list.
    printf 'add-generic-password -U -s "%s" -a "%s" -l "Ergo AWS secret key" -w "%s"\n' "$KEYCHAIN_SERVICE" "$key_id" "$key_secret" | security -i >/dev/null
    security find-generic-password -s "$KEYCHAIN_SERVICE" -a "$key_id" >/dev/null 2>&1 || die "Could not save the secret key to the Keychain."
    secret_line="# AWS_SECRET_ACCESS_KEY is in the macOS Keychain, service $KEYCHAIN_SERVICE"
    note "Secret key saved in your login Keychain as $KEYCHAIN_SERVICE (visible in Keychain Access)."
  fi
  write_file "$ERGO_HOME/aws.env" 600 <<EOF
AWS_ACCESS_KEY_ID=$key_id
$secret_line
AWS_REGION=$AWS_REGION
AWS_DEFAULT_REGION=$AWS_REGION
EOF
fi
unset key_id key_secret secret_line

# ---------------------------------------------------------------- 5. venvs
say "5/9 Installing Open WebUI $OPEN_WEBUI_VERSION and LiteLLM $LITELLM_VERSION (a few minutes the first time)"
if [ -x "$ERGO_HOME/venv-owui/bin/python" ]; then note "Open WebUI environment exists, reusing."; else
  run uv venv --python 3.11 "$ERGO_HOME/venv-owui"
fi
run uv pip install --quiet --python "$ERGO_HOME/venv-owui/bin/python" "open-webui==$OPEN_WEBUI_VERSION"
if [ -x "$ERGO_HOME/venv-litellm/bin/python" ]; then note "LiteLLM environment exists, reusing."; else
  run uv venv --python 3.11 "$ERGO_HOME/venv-litellm"
fi
run uv pip install --quiet --python "$ERGO_HOME/venv-litellm/bin/python" "litellm[proxy]==$LITELLM_VERSION" "boto3==$BOTO3_VERSION"

# ---------------------------------------------------------------- 6. config
say "6/9 Writing config and locked key files (only you can read them)"
if [ "$DRY_RUN" = 0 ]; then cp "$SCRIPT_DIR/ergo-helper.py" "$ERGO_HOME/bin/ergo-helper.py"; chmod 700 "$ERGO_HOME/bin/ergo-helper.py"; fi

write_file "$ERGO_HOME/litellm-config.yaml" 600 <<EOF
model_list:
  - model_name: ergo
    litellm_params:
      model: bedrock/converse/$ERGO_MODEL_ID
      aws_region_name: $AWS_REGION
      aws_access_key_id: os.environ/AWS_ACCESS_KEY_ID
      aws_secret_access_key: os.environ/AWS_SECRET_ACCESS_KEY
general_settings:
  master_key: os.environ/LITELLM_MASTER_KEY
litellm_settings:
  drop_params: true
  telemetry: false
EOF

if [ -f "$ERGO_HOME/litellm.env" ]; then note "litellm.env already exists, keeping it."; else
  write_file "$ERGO_HOME/litellm.env" 600 <<EOF
LITELLM_MASTER_KEY=sk-$(openssl rand -hex 24)
EOF
fi

if [ -f "$ERGO_HOME/openwebui.env" ]; then note "openwebui.env already exists, keeping it."; else
  admin_email="${WEBUI_ADMIN_EMAIL:-}"
  if [ -z "$admin_email" ]; then
    [ "$ASSUME_YES" = 0 ] || [ "$DRY_RUN" = 1 ] || die "--yes needs WEBUI_ADMIN_EMAIL in the environment."
    if [ "$DRY_RUN" = 1 ]; then admin_email="admin@example.com"; else read -r -p "    Email to use for your local Open WebUI admin login: " admin_email; fi
  fi
  [ -n "$admin_email" ] || die "An admin email is required (any address works, it never leaves this Mac)."
  write_file "$ERGO_HOME/openwebui.env" 600 <<EOF
WEBUI_SECRET_KEY=$(openssl rand -hex 32)
WEBUI_ADMIN_NAME=Admin
WEBUI_ADMIN_EMAIL=$admin_email
WEBUI_ADMIN_PASSWORD=$(openssl rand -base64 18 | tr -d '/+=' | cut -c1-20)
EOF
  note "Your Open WebUI login password is saved in $ERGO_HOME/openwebui.env. Copy it into your password manager, then close the file."
fi

# ---------------------------------------------------------------- 7. start scripts
say "7/9 Writing the two start scripts"
write_file "$ERGO_HOME/bin/start-litellm.sh" 700 <<EOF
#!/usr/bin/env bash
# Started by launchd. Loads keys from locked files, then runs LiteLLM on localhost only.
set -a
. "$ERGO_HOME/aws.env"
. "$ERGO_HOME/litellm.env"
set +a
if [ -z "\${AWS_SECRET_ACCESS_KEY:-}" ]; then
  AWS_SECRET_ACCESS_KEY="\$(/usr/bin/security find-generic-password -s $KEYCHAIN_SERVICE -a "\$AWS_ACCESS_KEY_ID" -w)" \\
    || { echo "Could not read the AWS secret key from the Keychain." >&2; exit 1; }
  export AWS_SECRET_ACCESS_KEY
fi
export LITELLM_LOCAL_MODEL_COST_MAP=True
exec "$ERGO_HOME/venv-litellm/bin/litellm" --config "$ERGO_HOME/litellm-config.yaml" --host 127.0.0.1 --port $LITELLM_PORT
EOF

write_file "$ERGO_HOME/bin/start-openwebui.sh" 700 <<EOF
#!/usr/bin/env bash
# Started by launchd. Open WebUI on localhost only, talking to LiteLLM.
set -a
. "$ERGO_HOME/litellm.env"
. "$ERGO_HOME/openwebui.env"
set +a
export DATA_DIR="$ERGO_HOME/data"
export HF_HOME="$ERGO_HOME/data/hf"
export OPENAI_API_BASE_URL="http://127.0.0.1:$LITELLM_PORT/v1"
export OPENAI_API_KEY="\$LITELLM_MASTER_KEY"
export DEFAULT_MODELS=ergo
export WEBUI_AUTH=True
export ENABLE_SIGNUP=false
export ENABLE_OLLAMA_API=false
# PDF fix for Open WebUI 0.13.x: give the model the whole file text, not just a filename tag.
export RAG_FULL_CONTEXT=true
export SCARF_NO_ANALYTICS=true DO_NOT_TRACK=true ANONYMIZED_TELEMETRY=false
cd "$ERGO_HOME/data"
exec "$ERGO_HOME/venv-owui/bin/open-webui" serve --host 127.0.0.1 --port $OWUI_PORT
EOF

# ---------------------------------------------------------------- 8. launchd
say "8/9 Setting both apps to start at login and restart if they stop"
run mkdir -p "$AGENT_DIR"
make_plist() { # label script out_log err_log
  write_file "$AGENT_DIR/$1.plist" 644 <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$1</string>
  <key>ProgramArguments</key>
  <array><string>/bin/bash</string><string>$2</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>StandardOutPath</key><string>$ERGO_HOME/logs/$3</string>
  <key>StandardErrorPath</key><string>$ERGO_HOME/logs/$4</string>
</dict>
</plist>
EOF
}
make_plist "$LABEL_LITELLM" "$ERGO_HOME/bin/start-litellm.sh" litellm.out.log litellm.err.log
make_plist "$LABEL_OWUI" "$ERGO_HOME/bin/start-openwebui.sh" openwebui.out.log openwebui.err.log
if [ "$(uname -s)" = "Darwin" ]; then
  for label in "$LABEL_LITELLM" "$LABEL_OWUI"; do
    # bootout first so re-running this script reloads the agent instead of failing
    run launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
    run launchctl bootstrap "gui/$(id -u)" "$AGENT_DIR/$label.plist"
    run launchctl kickstart -k "gui/$(id -u)/$label"
  done
elif [ "$DRY_RUN" = 0 ]; then
  note "Not macOS (test mode): starting both apps in the background instead of launchd."
  nohup bash "$ERGO_HOME/bin/start-litellm.sh" >"$ERGO_HOME/logs/litellm.out.log" 2>"$ERGO_HOME/logs/litellm.err.log" &
  nohup bash "$ERGO_HOME/bin/start-openwebui.sh" >"$ERGO_HOME/logs/openwebui.out.log" 2>"$ERGO_HOME/logs/openwebui.err.log" &
fi

# ---------------------------------------------------------------- 9. verify
say "9/9 Checking that both apps came up (the first start of Open WebUI can take a minute or two)"
if [ "$DRY_RUN" = 1 ]; then note "[dry-run] would wait for ports $LITELLM_PORT and $OWUI_PORT"; else
  wait_for "http://127.0.0.1:$LITELLM_PORT/health/liveliness" 90 || die "LiteLLM did not start. Read $ERGO_HOME/logs/litellm.err.log"
  note "LiteLLM is up on port $LITELLM_PORT."
  wait_for "http://127.0.0.1:$OWUI_PORT/" 240 || die "Open WebUI did not start. Read $ERGO_HOME/logs/openwebui.err.log"
  note "Open WebUI is up on port $OWUI_PORT."
  # Make the Ergo model entry carry the File Context capability (PDF fix). Needs the admin to exist.
  (
    set -a
    # shellcheck source=/dev/null
    . "$ERGO_HOME/openwebui.env"
    set +a
    OWUI_URL="http://127.0.0.1:$OWUI_PORT" "$ERGO_HOME/venv-owui/bin/python" "$ERGO_HOME/bin/ergo-helper.py" configure-model || true
  )
fi
fi # end SKIP_TO_TEST

# ---------------------------------------------------------------- paid end-to-end test (--verify-only, only if you agree)
if [ "$VERIFY_ONLY" = 1 ]; then
  do_test=0
  if [ "$RUN_TEST" = no ]; then do_test=0
  elif [ "$DRY_RUN" = 1 ]; then note "[dry-run] would offer one tiny test message (costs a fraction of a cent)"
  elif [ "$RUN_TEST" = yes ]; then do_test=1
  elif [ "$RUN_TEST" = ask ] && ask_yes "Send ONE tiny test message through LiteLLM to Ergo now? It costs a fraction of a cent."; then do_test=1
  fi
  if [ "$do_test" = 1 ]; then
    (
      set -a
      # shellcheck source=/dev/null
      . "$ERGO_HOME/litellm.env"
      set +a
      LITELLM_URL="http://127.0.0.1:$LITELLM_PORT" "$ERGO_HOME/venv-litellm/bin/python" "$ERGO_HOME/bin/ergo-helper.py" test-chat
    ) || die "The test failed (reason above). Common causes: brand-new AWS account still activating, wrong key, model not available in $AWS_REGION. See the troubleshooting section of README.md."
  fi
fi

say "Done"
note "Open http://localhost:$OWUI_PORT and sign in with the email and password in $ERGO_HOME/openwebui.env."
note "To make it feel like an app: Chrome menu, Cast, Save and Share, Install page as app. Or Safari: File, Add to Dock."
note "Logs: $ERGO_HOME/logs. Stop and remove the auto-start: bash install-mac.sh --uninstall"
