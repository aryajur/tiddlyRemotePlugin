# Muhoort-Wiki - deployment guide

This guide installs the Muhoort-Wiki server on a Linux server (VPS), step by step:
from the GitHub zip to a checked, working wiki that only members of your company's
private **Tailscale** network can reach. No prior knowledge of the project is needed.

**How to use this guide**
- Do the parts **in order**. Each step says **where** to type the command, **what** to
  type, **what you should see**, and **why**.
- Every command is **one line**. Copy it whole, replace the `<PLACEHOLDERS>` with your
  values from [section 1](#1-your-values---fill-this-in-first), and press Enter.
- If the result is different from "Expected", stop and look in [Problems](#problems-and-fixes).
- Tick the [record sheet](#record-sheet) at the end as you go.

**Time:** about 1 hour the first time (plus about 15 minutes if OpenResty has to be built).

---

## Contents

0. [The picture](#0-the-picture)
1. [Your values - fill this in first](#1-your-values---fill-this-in-first)
2. [What you need](#2-what-you-need)
- [Part A - Tailscale: account and your PC](#part-a---tailscale-account-and-your-pc)
- [Part B - Prepare the server](#part-b---prepare-the-server)
- [Part C - Get the code onto the server](#part-c---get-the-code-onto-the-server)
- [Part D - Deploy](#part-d---deploy)
- [Part E - Restart the server outside tmux](#part-e---restart-the-server-outside-tmux)
- [Part F - Checks on the server](#part-f---checks-on-the-server)
- [Part G - Checks from your PC](#part-g---checks-from-your-pc)
- [Part H - Give people access](#part-h---give-people-access)
- [Part I - Everyday commands](#part-i---everyday-commands)
- [Part J - Update to a new version](#part-j---update-to-a-new-version)
- [Part K - Remove everything (start over)](#part-k---remove-everything-start-over)
- [Part L - Use the company's own address (optional)](#part-l---use-the-companys-own-address-optional)
- [Problems and fixes](#problems-and-fixes)
- [Record sheet](#record-sheet)

---

## 0. The picture

```
 Users' PCs (Tailscale on)                         Linux server (VPS)
 ┌───────────────────────────┐   Tailscale VPN     ┌────────────────────────────────┐
 │ Browser (Chrome / Edge)   │  (private network,  │ Wiki server (OpenResty)        │
 │  - Muhoort-Wiki.html      │   encrypted)        │  listens ONLY on 127.0.0.1     │
 │  - admin panel  /admin    │ ──────────────────► │  and on its Tailscale address  │
 │  - download page /wiki/   │                     │ PostgreSQL (all shared data)   │
 └───────────────────────────┘                     └────────────────────────────────┘
   The public internet cannot reach the wiki at all.
```

- **Tailscale** is a private network (a "tailnet"). Only devices logged in to **your
  company's Tailscale account** can reach the server. This is the first protection layer.
- **The wiki server** keeps shared ("remote") tiddlers, users and groups in PostgreSQL.
  It backs up its database every night and starts by itself after a reboot.
- **Users** download a ready-made wiki file from the server, open it in Chrome or Edge,
  and log in.

**Who does what.** One person can do everything, but often the jobs are split:

| Role | Does | Needs |
|---|---|---|
| **Tailscale owner** | Part A: the account, MagicDNS, inviting people, approving the server | the company's Tailscale login |
| **Deployer** | Parts B-G: installs and checks the server | SSH login to the server with `sudo` |
| **Server owner** | gives the deployer the SSH login and the PostgreSQL admin password | - |
| **Wiki administrator** | Part H: creates wiki users and groups in the admin panel | the wiki admin password (chosen in Part D) |

**Where each command runs.** Every step is labelled with one of these:

| Label | Meaning | How to open it |
|---|---|---|
| **[SERVER]** | in an SSH session on the Linux server | PowerShell: `ssh <SSH_USER>@<SERVER_IP>` |
| **[PC-PowerShell]** | Windows PowerShell on your PC | Start menu -> type `PowerShell` -> Enter |
| **[PC-Browser]** | a browser (Chrome or Edge) on your PC | |

Tips:
- To paste into PowerShell or an SSH session, **right-click** in the window (Ctrl+V may not work).
- Inside tables, a command may show `\|`. That is a normal `|` (the table needs it written that way).

---

## 1. Your values - fill this in first

Every `<...>` in this guide is a placeholder. Write your values in the last column
**before** you start, then use them in every command.

| Placeholder | What it is | How to find it | Example | Your value |
|---|---|---|---|---|
| `<SERVER_IP>` | The server's public address, used for SSH | Given by the server provider or owner. It is the address in your `ssh` command | `203.0.113.25` | |
| `<SSH_USER>` | Your login name on the server (must be allowed to use `sudo`) | Given by the server owner. It is the part before `@` in `ssh user@address`. On the server: `whoami` | `wikiadmin` | |
| `<BRANCH>` | The GitHub branch to install | GitHub -> the repository -> branch drop-down at the top left. For real use: `main` | `main` | |
| `<ZIP>` | The **file name** of the downloaded zip, **with** `.zip` | Part C2 shows it. Windows Explorer hides `.zip`, so use the command there | `tiddlyRemotePlugin-main.zip` | |
| `<ZIPFOLDER>` | The **folder** inside the zip = `<ZIP>` without `.zip` | Part C4 shows it (`ls ~/tiddlyWiki-src`) | `tiddlyRemotePlugin-main` | |
| `<TS_NAME>` | The server's name inside Tailscale. You **choose** it in Part D (lower-case letters, digits, `-`) | Later: Tailscale console -> Machines, or **[SERVER]** `tailscale status` (first line) | `wiki` | |
| `<TAILNET>` | Your tailnet's DNS name | Tailscale console -> **DNS** -> "Tailnet name" (Part A3) | `tail1234.ts.net` | |
| `<WIKI_URL>` | The wiki's address for everybody: `http://<TS_NAME>.<TAILNET>:8080`, or `http://<OWN_NAME>:8080` after Part L | Printed at the end of the deploy. Later: **[SERVER]** `grep PUBLIC_SERVER_URL ~/tiddlyWiki/backend/.env` | `http://wiki.tail1234.ts.net:8080` | |
| `<OWN_NAME>` | Optional: the company's own name for the wiki (Part L) | Whoever manages the company domain creates it | `wiki.example.com` | |
| PostgreSQL admin password | Password of the database admin user `postgres` | Ask the server owner. On a new server you set it yourself (Part B5) | - | (do not write it here) |
| Wiki admin password | The wiki administrator's password. You **choose** it in Part D | At least 8 characters, long, not used anywhere else. Store it in a password manager | - | (do not write it here) |

Notes:
- `<WIKI_URL>` always starts with `http://` (not https), ends with `:8080`, and has **no** `/` at the end.
  `<WIKI_URL>/admin` means for example `http://wiki.tail1234.ts.net:8080/admin`.
- If port 8080 is taken on the server, you choose another port in Part D. Then use that
  port instead of `8080` **everywhere** in this guide.

---

## 2. What you need

| What | Details |
|---|---|
| **A Linux server** | Ubuntu 22.04 or 24.04. SSH access with a normal user that may use `sudo`. Internet access. At least 2 GB free disk space |
| **PostgreSQL** on that server | Installed and running, and you know the `postgres` admin password. A new server: Part B5 installs it |
| **Your PC** | Windows 10/11 with PowerShell (has `ssh` and `scp` built in), and Chrome or Edge |
| **GitHub** | Read access to the repository |
| **Tailscale account** | The company's account (Part A). Free to create at https://tailscale.com |
| **Node.js** (optional) | Only to run the automated tests on a **trial** server (Part G6). https://nodejs.org, LTS version |

The deploy installs everything else itself: OpenResty (the web server) if it is missing,
its Lua libraries, Tailscale on the server, the nightly backup and log rotation.
It **does not change** other services on the server: other websites, other databases,
other cron jobs and the PostgreSQL configuration stay as they are.

---

## Part A - Tailscale: account and your PC

**Who:** the Tailscale owner. Done **once** per company, not per server.
**Why:** after the deploy the wiki can only be reached from inside the tailnet. Your PC
must be in it, or you cannot open the wiki yourself. That is the protection working.

**A1 [PC-Browser]** Open https://login.tailscale.com and sign up or log in with the
company's account (for example "Sign up with Google").

**A2 [PC-Browser]** **Add your PC:** console -> **Machines** -> **Add device** -> **Windows**
-> download and run the installer (keep the defaults). A Tailscale icon appears in the
taskbar tray (click `^` next to the clock). Tray icon -> **Log in** -> sign in with the
**same** account -> **Connect**.

**A3 [PC-Browser]** **Turn on names:** console -> **DNS**:
- **MagicDNS** must say *Enabled* (click **Enable** if not). Without it, users have to use
  numbers like `100.x.y.z` instead of a name.
- Write down the **Tailnet name** (for example `tail1234.ts.net`) as `<TAILNET>` in section 1.

**A4 [PC-PowerShell]** Check:
```
tailscale status
```
Expected: a line with `100.x.y.z`, your PC's name and your account.

**A5 - Only if someone else deploys the server and must not log in to the company account.**
The Tailscale owner creates an **auth key** that lets the server join once:
console -> **Settings** -> **Keys** -> **Generate auth key** -> leave *Reusable* and
*Ephemeral* **off** -> **Generate** -> copy the key (starts with `tskey-auth-`) and give it
to the deployer privately (not by e-mail or chat in plain text if you can avoid it).
The deployer uses it in Part D4.

Do **not** add the server in the console now. The deploy script connects it (Part D).

---

## Part B - Prepare the server

**Who:** the deployer. **Why:** the deploy script expects a normal user with `sudo`,
PostgreSQL, and a few small tools.

**B1 [PC-PowerShell]** Log in to the server:
```
ssh <SSH_USER>@<SERVER_IP>
```
The first time it asks *"Are you sure you want to continue connecting?"* -> type `yes`.
Then your password. Expected: a prompt like `<SSH_USER>@<server-name>:~$`.

**B2 [SERVER] - Only if you were given `root` and no normal user.** The deploy refuses to run as
`root`. Create a normal user with `sudo` rights, then log out and in again as that user
(`<SSH_USER>` = the new name):
```
adduser <SSH_USER> && usermod -aG sudo <SSH_USER>
```

**B3 [SERVER]** Run each check and compare with "Expected":

| # | Command | Expected | If not |
|---|---|---|---|
| 1 | `cat /etc/os-release \| head -2` | `Ubuntu 22.04...` or `Ubuntu 24.04...` | Other systems are not tested |
| 2 | `sudo -v && echo SUDO OK` | `SUDO OK` (after your password) | Ask the server owner for `sudo` rights |
| 3 | `pg_isready -h 127.0.0.1 -p 5432` | `... accepting connections` | PostgreSQL is missing or stopped: Part B5 |
| 4 | `psql -h 127.0.0.1 -U postgres -d postgres -tAc "SELECT 1"` | asks the postgres password, then prints `1` | Wrong password: ask the server owner. `command not found`: Part B5 |
| 5 | `ss -ltn \| grep -E ':8080 ' \|\| echo "8080 FREE"` | `8080 FREE` | Port taken: choose another port (for example `8081`) in Part D and use it everywhere |
| 6 | `which unzip tmux curl` | three paths | Part B4 |
| 7 | `ls -l /dev/net/tun` | a line starting with `crw` | Tailscale cannot work: ask the VPS provider to enable "TUN/TAP" |
| 8 | `df -h ~ \| tail -1` | at least 2G in the "Avail" column | Free up space or ask for more |
| 9 | `tailscale status 2>&1 \| head -2` | `command not found` **or** a line with this server and the **company's** account | If the server is already in **another** tailnet (another company account), the deploy keeps that one: ask the server owner first |
| 10 | `timedatectl \| grep "Time zone"` | any | Note the time zone: the nightly backup runs at 02:30 **server time** |

**B4 [SERVER]** Install missing small tools (only if check 6 showed something missing):
```
sudo apt-get update && sudo apt-get install -y unzip tmux curl
```

**B5 [SERVER] - Only on a new server without PostgreSQL.** Install it and give the
`postgres` admin user a password (it asks for the new password twice). **On a shared server
do not do this: ask the server owner.**
```
sudo apt-get update && sudo apt-get install -y postgresql
```
```
sudo -u postgres psql -c "\password postgres"
```
Then repeat checks 3 and 4.

No firewall change is needed: the wiki never listens on the public address.

---

## Part C - Get the code onto the server

**Why:** the repository is private, so the server cannot download it itself. You download
the zip on your PC and copy it to the server.

**C1 [PC-Browser]** GitHub -> the repository -> switch to branch `<BRANCH>` ->
green **Code** button -> **Download ZIP**. **Do not extract it.**

**C2 [PC-PowerShell]** Find the exact file name (Explorer hides `.zip`):
```
Get-ChildItem "$env:USERPROFILE\Downloads\tiddlyRemotePlugin*.zip" | Select-Object Name
```
Expected: for example `tiddlyRemotePlugin-main.zip`. That is `<ZIP>`. If there are several
(`... (1).zip`), use the newest or delete the old ones.

**C3 [PC-PowerShell]** Copy it to your home folder on the server (asks your SSH password):
```
scp "$env:USERPROFILE\Downloads\<ZIP>" <SSH_USER>@<SERVER_IP>:~/
```
Expected: a line ending in `100%`.

**C4 [SERVER]** Unpack it into a fresh folder and show what is inside:
```
rm -rf ~/tiddlyWiki-src && mkdir ~/tiddlyWiki-src && unzip -q ~/<ZIP> -d ~/tiddlyWiki-src && ls ~/tiddlyWiki-src
```
Expected: one folder name, for example `tiddlyRemotePlugin-main`. That is `<ZIPFOLDER>`.

`~/tiddlyWiki-src` is only the unpacked download. The running server is installed
separately in `~/tiddlyWiki/backend` (Part D).

---

## Part D - Deploy

**Why tmux:** the deploy takes 10-30 minutes. `tmux` keeps it running if your SSH
connection drops. (Part E then moves the server out of tmux.)

**D1 [SERVER]** Start a tmux session:
```
tmux new -s deploy
```
If the connection drops: log in again (B1) and run `tmux attach -t deploy`.

**D2 [SERVER]** Remember where the server's source is. **Repeat this line in every new SSH
session or tmux window**, because the shell forgets it:
```
SRC=~/tiddlyWiki-src/<ZIPFOLDER>/openresty-server
```
Check: `ls $SRC/deployment/deploy_server.sh` prints the path (not *No such file*).

**D3 [SERVER]** Make the scripts Linux-safe and show the plugin version:
```
sed -i 's/\r$//' $SRC/deployment/*.sh && grep -m1 "|Version|" $SRC/html/wiki/zzz_RemoteStoragePlugin.js
```
Expected: `|Version|1.17.1|` (or newer). The `sed` removes Windows line endings, which
would break the scripts.

**D4 [SERVER] - Only if you got a Tailscale auth key (A5).** Enter it without showing it on
screen (paste it, press Enter):
```
read -r -s -p "Tailscale auth key: " TS_AUTHKEY && export TS_AUTHKEY && echo " OK"
```

**D5 [SERVER]** Run the deployment:
```
bash $SRC/deployment/deploy_server.sh
```
It works in 10 numbered parts and asks these questions:

| Question on screen | What to answer | Why |
|---|---|---|
| `[sudo] password for ...` | your SSH user's password | to install packages and the log-rotation file |
| `Install folder [/home/.../tiddlyWiki]` | Enter | where the running server will live |
| `Port for the wiki server ... [8080]` | Enter (or your port from B3 #5) | |
| `Server name (only used in log lines; ...)` | `<TS_NAME>.<TAILNET>`, e.g. `wiki.tail1234.ts.net` | appears in the server's logs |
| `PostgreSQL host [127.0.0.1]` / `PostgreSQL port [5432]` | Enter, Enter | PostgreSQL on this server |
| `PostgreSQL admin user [postgres]` | Enter | |
| `Password of postgres:` | the PostgreSQL admin password (nothing shows while typing) | used **once** to create the wiki's own database login; **not stored** |
| `Create the first administrator now? (Y/n)` | Enter | |
| `Administrator username [admin]` | Enter (or another name) | the login for the admin panel |
| `New password for admin` / again | the wiki admin password (at least 8 characters; nothing shows) | **store it safely** - you need it in Part G |
| `Set up Tailscale access now? (y/N)` | `y` | makes the wiki reachable inside your tailnet |
| `Name of this server in Tailscale ... [internal]` | your `<TS_NAME>`, e.g. `wiki` | the first part of `<WIKI_URL>` |

What the 10 parts do: **1** checks and installs tools - **2** OpenResty (built from source if
missing, about 15 min; reused if present) - **3** settings - **4** creates the database login
`tiddlywiki` - **5** copies the server to `~/tiddlyWiki/backend` - **6** creates the database
tables - **7** nightly backup, start at boot, log rotation - **8** starts the server -
**9** the first administrator - **10** Tailscale.

**D6 - Tailscale login (part 10).** Without an auth key the script prints:
```
To authenticate, visit:
        https://login.tailscale.com/a/xxxxxxxxxxxx
```
**[PC-Browser]** open that link, log in with the **company's Tailscale account** (the same
as in Part A), click **Connect**. The script then continues by itself. (With an auth key
this step is skipped.)

**D7 - The end.** Expected on screen:
- `[SUCCESS] Tailscale address: 100.x.y.z  (name: <TS_NAME>.<TAILNET>)`
- `Send the users this link ...:  <WIKI_URL>/wiki/`
- `DEPLOYMENT COMPLETE`, then a summary where **every line starts with `ok`**

Write the printed `<WIKI_URL>` into section 1. A line starting with `!` or an `[ERROR]`:
stop and see [Problems](#problems-and-fixes).

Optional: save the whole screen output to a file **[SERVER]** (inside tmux):
```
tmux capture-pane -p -J -S - > ~/deploy_output.txt
```

**D8 [SERVER]** If you used an auth key, remove it from the session:
```
unset TS_AUTHKEY
```

**D9 [PC-Browser]** Tailscale console -> **Machines**: your PC and `<TS_NAME>` are both
*Connected*. For the server: click `...` next to `<TS_NAME>` -> **Disable key expiry**.
Otherwise the server drops out of the tailnet after about 6 months and the wiki becomes
unreachable.

---

## Part E - Restart the server outside tmux

**Why:** the deploy started the server **inside tmux**. On Ubuntu 24.04, everything started
inside tmux is stopped about 10 seconds after your **last** SSH session closes, so the wiki
would go down when you log out. A server started from a normal SSH session keeps running.

**E1 [SERVER]** Leave tmux:
```
exit
```
**E2 [SERVER]** In the normal SSH session (no tmux), restart the server:
```
cd ~/tiddlyWiki/backend && ./stopNginX.sh && ./startNginXBackground.sh
```
Expected: `Stopping nginx ...`, `Nginx stopped.`, then `Started (PID ...)`.

**Rule: never start the wiki server inside tmux.** Use tmux only for the long deploy or
update, then restart the server like this.

---

## Part F - Checks on the server

**[SERVER]**, in a normal SSH session. First:
```
cd ~/tiddlyWiki/backend
```

| # | Command | Expected | What it proves |
|---|---|---|---|
| F1 | `curl -s http://127.0.0.1:8080/health; echo` | JSON with `"status":"ok"` and `"database":"ok"` | the server runs and reaches its database |
| F2 | `grep -E "^(NGINX_LISTEN\|PUBLIC_SERVER_URL)=" .env; ls -l .env` | `NGINX_LISTEN=127.0.0.1:8080,100.x.y.z:8080`, `PUBLIC_SERVER_URL=<WIKI_URL>`, and `-rw-------` | the right addresses; the settings file (it holds the database password) is readable only by you |
| F3 | `ss -ltn \| grep 8080` | **only** `127.0.0.1:8080` and `100.x.y.z:8080` | the wiki is **not** on the public address |
| F4 | `curl -s http://127.0.0.1:8080/wiki/download \| grep -A1 'title="RemoteStorageServerUrl"' \| tail -1` | `<pre><WIKI_URL></pre>` | the users' wiki file has the right server address built in |
| F5 | `curl -s http://127.0.0.1:8080/wiki/download \| grep -m1 -o '\|Version\|[0-9.]*\|'` | `\|Version\|1.17.1\|` (same as D3) | the wiki file contains the current plugin |
| F6 | `tools/run.sh tools/db_check.lua \| grep ALL` | `ALL ... PASSED` | the database tables and rules are correct |
| F7 | `crontab -l \| sed -n '/>>> tiddlywiki/,/<<< tiddlywiki/p'` | 3 jobs: `@reboot ...startNginXBackground.sh`, `30 2 * * * ...backup_db.sh`, `0 0 * * * crontab -l ...` | start at boot, nightly backup, copy of the job list |
| F8 | `cat /etc/logrotate.d/tiddlywiki \| head -3` | a path ending in `backend/logs/*.log {` | logs do not grow forever |
| F9 | `tools/backup_db.sh && ls -lh ~/tiddlyWiki/backups` | `[OK] ...` and a `tiddlywiki_<date>.dump` file | backups work (one made now) |

---

## Part G - Checks from your PC

**G1 [PC-PowerShell]** Can your PC reach the server through Tailscale?
```
tailscale ping <TS_NAME>
```
Expected: `pong from <TS_NAME> (100.x.y.z) ... in NN ms`.

**G2 [PC-Browser]** Open `<WIKI_URL>/health`. Expected: JSON with `"database":"ok"`.

**G3 - Proof that it is NOT public [PC-Browser]:**
1. Tailscale tray icon -> **Disconnect** (switch it off).
2. `<WIKI_URL>/health` must **not** load.
3. `http://<SERVER_IP>:8080/health` must **not** load.
4. Tray icon -> **Connect** again. `<WIKI_URL>/health` loads again;
   `http://<SERVER_IP>:8080/health` still does **not** (it never will).

**G4 [PC-Browser]** Admin panel: open `<WIKI_URL>/admin` -> log in with the admin name and
password from Part D. Expected: tabs *Users, Groups, Tiddlers, Join requests*.

**G5 - As a new user would [PC-Browser]:**
1. Open `<WIKI_URL>/wiki/` -> page "Muhoort-Wiki" -> **Download the wiki** -> `Muhoort-Wiki.html`.
2. Open a private window (Ctrl+Shift+N) and drag `Muhoort-Wiki.html` into it.
3. Expected: the *Welcome to Muhoort-Wiki* page. Backstage (top right) -> **remote storage**:
   the Server URL is `<WIKI_URL>`, with "This address is built into this wiki file".
4. **My account** -> log in as the admin -> `Logged in as admin`.

**G6 - Automated tests. TRIAL SERVERS ONLY.** 326 tests of logins, tiddlers, groups and
admin functions. They create and delete test users, groups and tiddlers (names start with
`zz`) and lock a test account on purpose. **Never run them on a server with real users'
data.** Needs Node.js on your PC.
1. Extract the same zip on your PC (Explorer: right-click -> **Extract All**).
2. **[PC-PowerShell]** go to the project folder (Windows often creates the folder twice:
   use the path where `access-server` really is):
   ```
   cd "$env:USERPROFILE\Downloads\<ZIPFOLDER>\<ZIPFOLDER>"
   ```
3. **[PC-PowerShell]** run (admin password in single quotes):
   ```
   node access-server/tests/run.js --url <WIKI_URL> --admin admin --password '<admin password>'
   ```
   Expected last line: `ALL 326 TESTS PASSED (3 skipped)`.
   *"Cannot log in as administrator"* means a wrong password. After 5 wrong tries that name is
   locked for 15 minutes: wait, or restart the server (Part I).

**G7 - Survives logout:** close all SSH sessions, wait 1 minute, then **[PC-Browser]**
`<WIKI_URL>/health` must still answer.

**G8 - Survives a reboot (optional; only if a reboot is allowed on this server):**
**[SERVER]** `sudo reboot`. Wait 2-3 minutes, then **[PC-Browser]** `<WIKI_URL>/health`
must answer again (cron starts the server and waits for Tailscale).

If F1-F9 and G1-G7 are all as expected: **the deployment is complete.**

---

## Part H - Give people access

Each person needs **two** things: to be in the **tailnet** (network) and a **wiki user**
(login). **Groups** then decide which remote tiddlers they see.

**H1 - Plan your groups (once).** Admin panel `<WIKI_URL>/admin` -> **Groups** -> **Add group**,
for example `hr`, `engineering`. Visibility:

| Visibility | Who sees the group | How people join |
|---|---|---|
| `public` | every logged-in user | users **ask to join** in their wiki; an admin approves (tab *Join requests*) |
| `private` | members and admins | only an admin adds people |
| `admin` | admins only | admins only |

**H2 - Tailnet [PC-Browser] (Tailscale owner):** console -> **Users** -> **Invite users** ->
their e-mail. Check the user limit of your Tailscale plan.

**H3 - Wiki user [PC-Browser] (wiki administrator):** admin panel -> **Users** -> **Add user**:
username, a first password (at least 8 characters), their groups and default group.

**H4 - Send them** (by a private channel): the link `<WIKI_URL>/wiki/`, their username and
first password, and these steps:
1. Install Tailscale (https://tailscale.com/download), accept the invitation, log in.
2. Open `<WIKI_URL>/wiki/` -> **Download the wiki** -> save the file in a fixed place,
   for example *Documents*. Always open it from there, in Chrome or Edge.
3. **My account** -> log in -> **Change password**.
4. The first time they save, the browser asks for a file: choose **that same wiki file**.

Removing someone: admin panel -> Users -> **disable** or delete the user (their login stops
at once), and remove them in the Tailscale console -> Users.

---

## Part I - Everyday commands

**[SERVER]**, in a normal SSH session (**not** tmux). First: `cd ~/tiddlyWiki/backend`

| Task | Command | Notes |
|---|---|---|
| Is it running? | `curl -s http://127.0.0.1:8080/health; echo` | `"status":"ok"` = yes; nothing = stopped |
| Stop | `./stopNginX.sh` | finishes running requests, then stops |
| Start | `./startNginXBackground.sh` | never inside tmux |
| Restart (after changing `.env`) | `./stopNginX.sh && ./startNginXBackground.sh` | `./restartNginX.sh` only reloads `nginx.conf`, not `.env` |
| Recent errors | `tail -n 50 logs/error.log` | live view: `tail -f logs/error.log`, stop with Ctrl+C |
| Who called the server | `tail -n 50 logs/access.log` | |
| Backup now | `tools/backup_db.sh` | nightly at 02:30 anyway; kept 14 days in `~/tiddlyWiki/backups` |
| List backups | `ls -lh ~/tiddlyWiki/backups` | |
| Copy a backup to your PC | **[PC-PowerShell]** `scp <SSH_USER>@<SERVER_IP>:~/tiddlyWiki/backups/<file>.dump .` | do this regularly: a backup on the same server does not survive losing the server |
| Restore a backup | see `deployment/README.md`, section 4 | replaces **all** wiki data with the backup's state |
| Forgotten password (also the admin's) | `tools/admin_password.sh <username>` | asks the new password twice; ends that user's logins. A name that does not exist yet is created as an administrator |
| Make an existing user an administrator | `tools/admin_password.sh <username> --admin` | |
| Unlock a user (5 wrong passwords) | admin panel -> Users -> set a new password; or restart the server | the lock also ends by itself after 15 minutes |
| Change a setting | `nano .env` -> save (Ctrl+O, Enter, Ctrl+X) -> restart | settings are explained in `.env` itself |
| Tailscale state | `tailscale status` | |
| Disk space | `df -h ~` | |

Log files rotate by themselves (from 30 MB, 10 old copies kept).

---

## Part J - Update to a new version

1. **Part C** again with the new zip (C1-C4).
2. **[SERVER]** in tmux (`tmux new -s update`), repeat **D2** and **D3** (SRC and the `sed` line).
3. **[SERVER]** run the update. It backs up the database and the current files first, stops
   the server for a few seconds, copies the new files (`.env`, logs and the wiki file for
   users, `html/wiki/base.html`, are kept), runs new
   database changes and starts the server again:
   ```
   bash $SRC/deployment/update_server.sh
   ```
   Answer `y`. Expected last line: `[OK] Updated and running (...)`, with the backup paths.
4. **Part E** (leave tmux, restart the server outside it), then **F1** and **G2**.
5. If the plugin version changed (D3 shows a higher number): tell the users to update their
   wiki. The download page `<WIKI_URL>/wiki/` explains how, under "Already have the wiki?":
   - plugin **1.17.1 or newer**: backstage (top right) -> **upgrade** -> **upgrade** -> **start**.
     The wiki fetches the new version from this server and keeps the user's own tiddlers.
     If the browser asks for a file, they choose their own wiki file; one backup copy goes
     to their downloads folder.
   - **older plugin** (also 1.17.0): one last time by copy and paste (the download page shows how). After
     that, every update is backstage -> upgrade.

   They must **not** download a new wiki file: their own tiddlers are in their old file.

**To give every user a new TiddlyWiki plugin** (not a server update): change
`html/wiki/base.html` on the server - `deployment/README.md`, section 3a, "Changing things".
Updates keep that file.

Something went wrong? `deployment/README.md`, section 6 (Rollback), uses the backups the
update printed.

---

## Part K - Remove everything (start over)

Removes the wiki completely. OpenResty, PostgreSQL itself and other services stay.
**All wiki data is deleted.** Make and copy a backup first if the data matters (Part I).
**[SERVER]**, one line at a time:

| # | Command | Removes |
|---|---|---|
| K1 | `~/tiddlyWiki/backend/stopNginX.sh` | stops the wiki server |
| K2 | `bash ~/tiddlyWiki/backend/deployment/install_crontab.sh --remove` | the wiki's 3 cron jobs (other jobs stay) |
| K3 | `sudo rm -f /etc/logrotate.d/tiddlywiki` | the log-rotation file |
| K4 | `psql -h 127.0.0.1 -U postgres -d postgres -c "DROP DATABASE IF EXISTS tiddlywiki" -c "DROP ROLE IF EXISTS tiddlywiki"` | the wiki's database and its login (asks the postgres password) |
| K5 | `rm -rf ~/tiddlyWiki ~/tiddlyWiki-src ~/<ZIP>` | the installed server, its backups and the download |

Check: `crontab -l | grep -c tiddlywiki` prints `0`, and `ls ~/tiddlyWiki` says *No such file*.

**Also remove the server from Tailscale** (only if nothing else on this server uses Tailscale):
1. **[SERVER]** `sudo tailscale logout`
2. **[PC-Browser]** console -> Machines -> `<TS_NAME>` -> `...` -> **Remove**
   (otherwise a new install gets the name `<TS_NAME>-1`).

To install again, start at **Part C** (and Part B checks if anything changed).

---

## Part L - Use the company's own address (optional)

**Why:** the deploy builds the Tailscale name (`http://<TS_NAME>.<TAILNET>:8080`) into every
downloaded wiki file; the upgrade (backstage -> upgrade) and the address shown in backstage ->
tweak use it too. A company name such as `wiki.example.com` stays the same when the server is
renamed, moved to another tailnet or replaced: then only its DNS entry changes and every
wiki file keeps working. **Best done before users download their wikis.**

No code changes. One line in `.env` and a restart; it can be undone (L8).

**L1 [whoever manages the company domain]** Create a DNS **A record** `<OWN_NAME>` pointing to
the server's Tailscale address `100.x.y.z` (**[SERVER]** `tailscale ip -4`). It works only on
PCs in the tailnet, like the Tailscale name. Keep `http://` and `:8080` (the server has no
`https`).

**L2 [PC-Browser]** On **every** user's PC (Tailscale on): open `http://<OWN_NAME>:8080/health`.
Expected: JSON with `"database":"ok"`. If it fails on any PC, stop here and keep the
Tailscale name until the DNS entry works there.

**L3 [SERVER]** In a normal SSH session (not tmux), keep a copy of the settings file
(`-p` keeps it readable only by you; it holds the database password):
```
cd ~/tiddlyWiki/backend && cp -p .env .env.before_url_change
```

**L4 [SERVER]** Set the address (no slash at the end):
```
sed -i 's|^PUBLIC_SERVER_URL=.*|PUBLIC_SERVER_URL=http://<OWN_NAME>:8080|' .env
```

**L5 [SERVER]** Check. Expected: `PUBLIC_SERVER_URL=http://<OWN_NAME>:8080`
```
grep ^PUBLIC_SERVER_URL= .env
```

**L6 [SERVER]** Restart. Expected: `Nginx stopped.`, then `Started (PID ...)`
```
./stopNginX.sh && ./startNginXBackground.sh
```

**L7 [SERVER]** Check the address built into new downloads. Expected: `<pre>http://<OWN_NAME>:8080</pre>`
```
curl -s http://127.0.0.1:8080/wiki/download | grep -A1 'title="RemoteStorageServerUrl"' | tail -1
```

From now on `<WIKI_URL>` is `http://<OWN_NAME>:8080`: write it in section 1 and send it to the users.

**L8 - Undo** **[SERVER]**:
```
cp -p .env.before_url_change .env && ./stopNginX.sh && ./startNginXBackground.sh
```

**Wikis downloaded before the change** still have the old address built in. They keep
working as long as that name works. To move one to the new address (each user, once):
backstage -> **remote storage** -> Server URL `http://<OWN_NAME>:8080` -> **Save Settings** ->
log in again -> save the wiki. Afterwards backstage -> **tweak** shows
`http://<OWN_NAME>:8080/wiki/download` as the upgrade address.

**Remember:**
- An update (Part J) keeps `.env`, so the address stays.
- Running `setup_tailscale.sh` or `deploy_server.sh` again writes the Tailscale name back into
  `PUBLIC_SERVER_URL`: repeat L3-L7 afterwards.
- Moving to a new server: point `<OWN_NAME>` to the new server's `100.x.y.z` address (L1) and
  do L3-L7 there. The users change nothing.

---

## Problems and fixes

| Symptom | Cause | Fix |
|---|---|---|
| `scp: ... No such file or directory` | file name without `.zip` | C2: use the exact name including `.zip` |
| `unzip: command not found` | not installed | B4 |
| `$'\r': command not found` | Windows line endings in a script | D3's `sed` line again |
| `Do not run this as root` | logged in as `root` | B2: use a normal user |
| `Cannot log in to PostgreSQL as admin` | wrong postgres password | check with B3 #4; ask the server owner |
| `PostgreSQL does not answer` | PostgreSQL stopped or missing | `sudo systemctl start postgresql`, or B5 |
| `The new role cannot log in ... pg_hba.conf` | PostgreSQL refuses password logins from 127.0.0.1 | the server owner adds `host all all 127.0.0.1/32 scram-sha-256` to `pg_hba.conf` |
| `Role tiddlywiki already exists ... NEW password? (y/N)` | an earlier install was not fully removed | `y` is fine on a fresh install; or Part K first |
| Port question repeats "already used" | another program uses that port | answer another port, e.g. `8081`, and use it everywhere |
| Tailscale step: `tailscale up failed` | no `/dev/net/tun`, or the login link was not used | B3 #7; run `bash $SRC/deployment/setup_tailscale.sh` again |
| Wiki stops answering after you log out | the server was started inside tmux | Part E |
| `<WIKI_URL>` does not load, but F1 works | your PC's Tailscale is off, or logged in to another account | tray icon: *Connected*, same account as the server; G1 |
| Name does not resolve, but `http://100.x.y.z:8080` works | MagicDNS is off | A3 |
| `http://<OWN_NAME>:8080` does not load, the Tailscale name does | the DNS entry is missing or wrong | Part L1; until fixed, use the Tailscale name |
| New downloads have the Tailscale name again instead of `<OWN_NAME>` | `setup_tailscale.sh` or `deploy_server.sh` was run again | Part L3-L7 |
| Admin panel: *Cannot log in* | wrong password, or locked after 5 tries | forgotten: `tools/admin_password.sh admin`. Locked: wait 15 minutes, or restart the server (Part I) |
| Wiki: *Cannot reach the server* | Tailscale off on that PC, or the server stopped | tray icon; Part I "Is it running?" |
| A summary line is not `ok` | see the `[ERROR]`/`[WARN]` line above it | logs: `~/tiddlyWiki/deployment.log`, `~/tiddlyWiki/migrate.log`, `~/tiddlyWiki/backend/logs/error.log` |
| Server unreachable after months | the server's Tailscale key expired | D9 (Disable key expiry); on the server `sudo tailscale up` |

More: `openresty-server/deployment/README.md` (technical reference: settings, update,
rollback, restore, moving to another server).

---

## Record sheet

Copy this, fill it in while you go, and keep it with the server's documentation.
**Never write passwords here.**

| Step | Done | Result / note |
|---|---|---|
| Section 1 values filled in | [ ] | |
| A Tailscale account, MagicDNS, your PC | [ ] | tailnet: |
| B server checks 1-10 | [ ] | OS / PostgreSQL version: |
| C code on the server | [ ] | zip: |
| D deploy: every summary line `ok` | [ ] | date: |
| D6/D9 Tailscale login, key expiry off | [ ] | 100.x address: |
| E restarted outside tmux | [ ] | |
| F1-F9 server checks | [ ] | |
| G1-G5 checks from the PC | [ ] | `<WIKI_URL>`: |
| G6 326 tests (trial servers only) | [ ] | |
| G7 survives logout | [ ] | |
| G8 survives a reboot (optional) | [ ] | |
| H first groups and users | [ ] | |
| L own address (optional) | [ ] | `<OWN_NAME>`: |
