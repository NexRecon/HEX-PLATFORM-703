# telegram_check.ps1 - apply the Telegram settings in .env and check each link.
# Usage: .\scripts\telegram_check.ps1              check everything
#        .\scripts\telegram_check.ps1 -SendTest    also send one test message to ALERT_TELEGRAM_CHAT_ID
#
# 1. the egress proxy runs (the only way out of the lab)
# 2. the token is accepted by Telegram (getMe), shown as the bot's @username
# 3. the chats the bot has seen, with their ids: copy the one you need into .env
# 4. with -SendTest, a message reaches the alert chat
# 5. the collector's last Telegram pass, and the alerter's delivery setting
# The token is never printed.
param([switch]$SendTest)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
if (-not (Test-Path ".env")) { Write-Host "No .env - run .\scripts\install.ps1 first" -ForegroundColor Red; exit 1 }
$ErrorActionPreference = "Continue"
$env:COMPOSE_IGNORE_ORPHANS = "True"

Write-Host "Applying .env: egress proxy, collectors, alerter" -ForegroundColor Cyan
docker compose --profile egress up -d egress collectors alerter 2>$null | Out-Null
if ($LASTEXITCODE -ne 0) { Write-Host "could not start the containers" -ForegroundColor Red; exit 1 }
Start-Sleep -Seconds 5

$py = @'
import os, sys, requests
from ingestion import Gateway

send_test = sys.argv[1:] == ["send"]
token = (os.environ.get("TELEGRAM_BOT_TOKEN") or "").strip()
chat = (os.environ.get("ALERT_TELEGRAM_CHAT_ID") or "").strip()
ok = True

def show(mark, text):
    print(f"  [{mark}] {text}")

def call(method, **params):
    try:
        r = requests.post(f"https://api.telegram.org/bot{token}/{method}", json=params, timeout=20)
        return r.status_code, r.json()
    except Exception as e:                       # noqa: BLE001
        return None, {"description": str(e).replace(token, "[TOKEN]") if token else str(e)}

print("Telegram")
if not token:
    show("!!", "TELEGRAM_BOT_TOKEN is empty in .env: create a bot with @BotFather and paste its token there")
    sys.exit(1)

code, me = call("getMe")
if code is None:
    show("!!", f"api.telegram.org not reachable through the egress proxy: {me['description'][:160]}")
    sys.exit(1)
if not me.get("ok"):
    show("!!", f"Telegram refused the token (HTTP {code}: {me.get('description')}): copy it again from @BotFather")
    sys.exit(1)
bot = me["result"]
show("ok", f"token accepted: the bot is @{bot['username']} ({bot['first_name']})")

# getUpdates without an offset only looks; it does not consume what the collector will read
code, upd = call("getUpdates", limit=100, timeout=0)
if not upd.get("ok"):
    show("!!", f"getUpdates: {upd.get('description')}")
    ok = False
else:
    chats = {}
    for u in upd["result"]:
        for key in ("message", "channel_post", "edited_channel_post", "my_chat_member", "edited_message"):
            c = (u.get(key) or {}).get("chat")
            if c:
                chats[c["id"]] = c
    if chats:
        show("ok", "chats the bot has seen (id  type  name):")
        for c in chats.values():
            name = c.get("title") or c.get("username") or c.get("first_name")
            print(f"         {c['id']:>16}  {c.get('type'):10} {name}" + (f"  @{c['username']}" if c.get("username") else ""))
    else:
        if os.environ.get("COLLECTOR_TELEGRAM_ENABLED", "false").lower() in ("1", "true", "yes", "on"):
            show("..", "no new updates: the collector reads them every pass, so the chat list is empty while it runs")
        else:
            show("..", "the bot has seen no chat yet: add it to your group/channel, post a message there, run this again")

print("Alerts to Telegram")
enabled = os.environ.get("ALERT_TELEGRAM_ENABLED", "false").lower() in ("1", "true", "yes", "on")
if not chat:
    show("..", "ALERT_TELEGRAM_CHAT_ID is empty: put the group's id from the list above in .env")
else:
    code, info = call("getChat", chat_id=chat)
    if info.get("ok"):
        show("ok", f"the bot can reach chat {chat} ({info['result'].get('title') or info['result'].get('username')})")
    else:
        show("!!", f"chat {chat}: {info.get('description')} (is the bot a member of it?)")
        ok = False
    if send_test and info.get("ok"):
        code, sent = call("sendMessage", chat_id=chat,
                          text="TI Lab: test message from scripts/telegram_check.ps1 - alerts can reach this chat.")
        show("ok" if sent.get("ok") else "!!",
             "test message sent - look in the chat" if sent.get("ok") else f"sendMessage: {sent.get('description')}")
        ok &= bool(sent.get("ok"))
show("ok" if enabled else "..", f"ALERT_TELEGRAM_ENABLED={'true' if enabled else 'false'}"
     + ("" if enabled else ": set it to true to send alerts"))

print("Collection from Telegram")
channels = os.environ.get("COLLECTOR_TELEGRAM_CHANNELS", "").strip()
on = os.environ.get("COLLECTOR_TELEGRAM_ENABLED", "false").lower() in ("1", "true", "yes", "on")
show("ok" if on and channels else "..",
     f"COLLECTOR_TELEGRAM_ENABLED={'true' if on else 'false'}, channels: {channels or '(none)'}")
runs = Gateway()._mongo_coll("collector_runs")
last = runs.find_one({"collector": "telegram"}, sort=[("_id", -1)]) if runs is not None else None
if last:
    detail = last.get("error") or (last.get("source_errors") or [{}])[0].get("error", "")
    show("ok" if last.get("status") == "ok" else "!!",
         f"last pass {last.get('finished_at') or last['_id'].generation_time}: status={last.get('status')} "
         f"collected={last.get('collected')} {str(detail)[:150]}")
else:
    show("..", "no Telegram pass yet (the collector runs every COLLECTOR_TELEGRAM_INTERVAL_SECONDS, 300 by default)")
sys.exit(0 if ok else 1)
'@

# the collectors container has the token and the proxy; the alert settings live in .env
function EnvValue([string]$key) {
  $hit = Get-Content .env | Where-Object { $_ -match "^$key=" } | Select-Object -Last 1
  if ($hit) { ($hit -split '=', 2)[1].Trim() } else { "" }
}
$arg = if ($SendTest) { "send" } else { "look" }
$py | docker exec -i -e "ALERT_TELEGRAM_CHAT_ID=$(EnvValue 'ALERT_TELEGRAM_CHAT_ID')" `
  -e "ALERT_TELEGRAM_ENABLED=$(EnvValue 'ALERT_TELEGRAM_ENABLED')" osint-lab-collectors-1 python - $arg
$result = $LASTEXITCODE

Write-Host "Alerter" -ForegroundColor Cyan
$line = docker logs osint-lab-alerter-1 2>&1 | Select-String "delivery=" | Select-Object -Last 1
Write-Host "  $line"
exit $result
