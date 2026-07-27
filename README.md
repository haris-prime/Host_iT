# add-app-rules.sh — Publish a Container/VM App Through the Proxmox Firewall

Automates the three iptables rules you add by hand every time you deploy an app on a
container or VM behind the Proxmox NAT — and makes them **permanent**.

---

## Table of Contents

- [The problem this solves](#the-problem-this-solves)
- [Installation](#installation)
- [Quick start](#quick-start)
- [Interactive mode walkthrough](#interactive-mode-walkthrough)
- [Command reference](#command-reference)
- [What gets added to nat-firewall.sh](#what-gets-added-to-nat-firewallsh)
- [Managed blocks explained](#managed-blocks-explained)
- [Safety features](#safety-features)
- [Common workflows](#common-workflows)
- [Troubleshooting](#troubleshooting)
- [Important caveats](#important-caveats)
- [Companion script: hostit.sh](#companion-script-hostitsh)

---

## The problem this solves

Every time you deploy an app on a CT/VM, you manually add three rules:

```bash
# 1. Let the traffic reach the Proxmox host on the public port
iptables -A INPUT -p tcp --dport <PUBLIC_PORT> -j ACCEPT

# 2. Let the host forward that traffic to the guest
iptables -A FORWARD -i vmbr0 -o vmbr1 -p tcp -d <CT_IP> --dport <CT_PORT> -j ACCEPT

# 3. Translate public port -> guest IP:port
iptables -t nat -A PREROUTING -i vmbr0 -d <PUBLIC_IP> -p tcp \
         --dport <PUBLIC_PORT> -j DNAT --to-destination <CT_IP>:<CT_PORT>
```

There are two pain points:

1. **It's repetitive and error-prone** — three long commands, easy to typo an IP or reuse a port.
2. **Rules added live do not survive.** Your `nat-firewall.sh` begins with `iptables -F`,
   so the next time you run it, every ad-hoc rule is wiped. Rules must also be written
   *into the file* to be permanent.

`add-app-rules.sh` does both: it applies the rules immediately **and** writes them into
`nat-firewall.sh` so they are rebuilt on every future run.

---

## Installation

```bash
# Put it next to your firewall script
cp add-app-rules.sh /root/add-app-rules.sh
chmod +x /root/add-app-rules.sh
```

Requirements: `bash`, `iptables`, `python3` (used for precise file editing), and root.

The script defaults to `/root/nat-firewall.sh`. If yours lives elsewhere, either pass
`-f` each time or set it permanently at the top of the script:

```bash
FW_FILE="${FW_FILE:-/root/nat-firewall.sh}"
```

You can also override it per-run with an environment variable:

```bash
FW_FILE=/etc/firewall/nat-firewall.sh ./add-app-rules.sh list
```

---

## Quick start

```bash
# Interactive — it asks for everything
sudo ./add-app-rules.sh

# One-liner
sudo ./add-app-rules.sh -i 10.10.10.130 -p 5000 -P 44000 -n myapp -y

# See what's managed
sudo ./add-app-rules.sh list

# Remove an app's rules
sudo ./add-app-rules.sh remove 44000
```

Reading the one-liner: publish the app running on **10.10.10.130 port 5000**
to the outside world on **public port 44000**, name it `myapp`, don't ask for confirmation.

---

## Interactive mode walkthrough

Run with no arguments and it prompts for each value, validating as you go:

```
$ sudo ./add-app-rules.sh

Publish an app from a container/VM through the firewall
  Container / VM IP        : 10.10.10.130
  Container / VM port      : 5000
  Proxmox public port      : 44000
  Name / comment (optional): myapp
  Protocol [tcp/udp/both] (tcp):

Summary
  name        : myapp
  public      : 23.88.71.205:44000  (tcp)
  destination : 10.10.10.130:5000
  firewall    : /root/nat-firewall.sh

Rules to add
  iptables -A INPUT -p tcp --dport 44000 -j ACCEPT
  iptables -A FORWARD -i vmbr0 -o vmbr1 -p tcp -d 10.10.10.130 --dport 5000 -j ACCEPT
  iptables -t nat -A PREROUTING -i vmbr0 -d 23.88.71.205 -p tcp --dport 44000 -j DNAT --to-destination 10.10.10.130:5000

Apply these rules? [y/N]: y
[*] Backup: /root/nat-firewall.sh.bak.20260728-101530
[+] Rules written into /root/nat-firewall.sh (managed blocks)
[+] Syntax check passed on /root/nat-firewall.sh
[+] Applied 3 live rule(s).

Done
  Test with:  curl -I http://23.88.71.205:44000
  Verify NAT: iptables -t nat -L PREROUTING -n --line-numbers | grep 44000
  Remove it:  ./add-app-rules.sh remove 44000
```

**Nothing is changed until you answer `y`.** Answering anything else aborts cleanly.

Prompt behaviour:

| Prompt | Validation |
|---|---|
| Container / VM IP | Must be a valid IPv4. If outside `10.10.10.0/24` it warns and asks you to confirm. |
| Container / VM port | Must be 1–65535. |
| Proxmox public port | Must be 1–65535, and **must not already be used** in a `PREROUTING` rule. |
| Name / comment | Optional. Defaults to `app-<public_port>`. Spaces become dashes. |
| Protocol | `tcp` (default), `udp`, or `both`. |

Public IP is not asked for — it's read from the `PUBLIC_IP=` line in your firewall script,
falling back to auto-detection on `vmbr0`.

---

## Command reference

### Adding rules

```bash
sudo ./add-app-rules.sh [options]
```

| Option | Meaning | Default |
|---|---|---|
| `-i <ip>` | Container / VM IP | prompted |
| `-p <port>` | Container / VM port (the app's real port) | prompted |
| `-P <port>` | Proxmox public port (what the world connects to) | prompted |
| `-n <name>` | Name / comment for the rules | `app-<public_port>` |
| `-t <proto>` | `tcp`, `udp`, or `both` | `tcp` |
| `-f <path>` | Path to your `nat-firewall.sh` | `/root/nat-firewall.sh` |
| `-y` | Skip the confirmation prompt | off |
| `-N` | Write to the file but **don't** apply live | off |
| `-h` | Show help | — |

Mixing flags and prompts works — supply some values and it asks for the rest.

### Subcommands

```bash
sudo ./add-app-rules.sh list              # table of all managed rules
sudo ./add-app-rules.sh remove <pub_port> # delete live rules + file lines
```

`remove` also accepts `del` or `delete`. Subcommands work in any position, so both
of these are valid:

```bash
sudo ./add-app-rules.sh list -f /root/nat-firewall.sh
sudo ./add-app-rules.sh -f /root/nat-firewall.sh list
```

Example `list` output:

```
Managed app rules in /root/nat-firewall.sh
NAME               PUBLIC PORT  DESTINATION            PROTO
myapp              44000        10.10.10.130:5000      tcp
win-rdp            44001        10.10.10.62:3389       tcp
win-rdp            44001        10.10.10.62:3389       udp
```

---

## What gets added to nat-firewall.sh

For `-i 10.10.10.130 -p 5000 -P 44000 -n myapp`, three lines are inserted, each
tagged with a comment so `list` and `remove` can find them again:

```bash
# in the INPUT block
iptables -A INPUT -p tcp --dport 44000 -j ACCEPT   # app:myapp pub=44000 dst=10.10.10.130:5000

# in the FORWARD block
iptables -A FORWARD -i vmbr0 -o vmbr1 -p tcp -d 10.10.10.130 --dport 5000 -j ACCEPT   # app:myapp pub=44000 dst=10.10.10.130:5000

# in the NAT block
iptables -t nat -A PREROUTING -i vmbr0 -d $PUBLIC_IP -p tcp --dport 44000 -j DNAT --to-destination 10.10.10.130:5000   # app:myapp pub=44000 dst=10.10.10.130:5000
```

Note the NAT rule uses **`$PUBLIC_IP`**, not the literal address — if your public IP
ever changes, you update the variable at the top of `nat-firewall.sh` and every managed
rule follows. (The live `iptables` call uses the real expanded IP, of course.)

With `-t both`, six rules are written instead of three (tcp + udp of each).

---

## Managed blocks explained

On its **first run**, the script inserts three marker blocks into `nat-firewall.sh`:

```bash
# >>> AUTO-APP-RULES:INPUT >>>
# <<< AUTO-APP-RULES:INPUT <<<
```

Placement is deliberate, so rules land in the correct chain section and correct order:

| Block | Placed | Why |
|---|---|---|
| `AUTO-APP-RULES:INPUT` | After your INPUT section, before the FORWARD banner | Keeps INPUT rules with INPUT rules |
| `AUTO-APP-RULES:FORWARD` | Before the RustDesk section | Lands **before** the RustDesk `DROP` rules so it isn't shadowed |
| `AUTO-APP-RULES:NAT` | Before the `POSTROUTING ... MASQUERADE` lines | DNAT must precede MASQUERADE |

The script detects the banner comments and inserts **above** them, so your
`#=====` headers are never split.

After the first run the markers already exist, and later runs simply insert into them.
You can freely move a whole block if you want it somewhere else — the script finds it
by marker, not by line number.

**You can safely hand-edit inside the blocks.** Just keep the `# app:... pub=... dst=...`
comment intact if you want `list` and `remove` to keep working on that line.

---

## Safety features

| Feature | Behaviour |
|---|---|
| Timestamped backup | `nat-firewall.sh.bak.YYYYmmdd-HHMMSS` written before every modification |
| Syntax check | Runs `bash -n` on the edited file; **auto-restores the backup** if it broke |
| Duplicate port guard | Refuses a public port already used in an existing `PREROUTING` rule |
| Idempotent | Re-running the same command skips rules already in the file and already live |
| Confirmation | Shows a full summary and the exact rules before touching anything |
| Root check | Exits with a clear message if not run as root |
| Non-TTY guard | If values are missing and there's no terminal, it errors instead of hanging (safe for cron/scripts) |
| Input validation | IP octets, port ranges, and protocol are all checked before use |

Backups accumulate — clear old ones occasionally:

```bash
ls -lt /root/nat-firewall.sh.bak.*
rm /root/nat-firewall.sh.bak.2026*
```

---

## Common workflows

### Deploy a new web app

```bash
# App runs on CT 10.10.10.150 port 3000, expose publicly as 44500
sudo ./add-app-rules.sh -i 10.10.10.150 -p 3000 -P 44500 -n reports-ui -y
curl -I http://23.88.71.205:44500
```

### Expose SSH for a new container

```bash
sudo ./add-app-rules.sh -i 10.10.10.150 -p 22 -P 20020 -n ct-reports-ssh -y
ssh -p 20020 root@23.88.71.205
```

### Expose RDP (needs TCP **and** UDP)

```bash
sudo ./add-app-rules.sh -i 10.10.10.120 -p 3389 -P 33895 -n win-client -t both -y
```

### Stage rules without applying them yet

```bash
# Writes to the file only; activates on the next nat-firewall.sh run
sudo ./add-app-rules.sh -i 10.10.10.160 -p 9000 -P 44300 -n staged -N -y
```

### Decommission an app

```bash
sudo ./add-app-rules.sh remove 44500
```

### Audit everything you've published

```bash
sudo ./add-app-rules.sh list
```

---

## Troubleshooting

### The port isn't reachable from outside

Work through it in order:

```bash
# 1. Is the DNAT rule live?
iptables -t nat -L PREROUTING -n --line-numbers | grep 44000

# 2. Is the app actually listening inside the container?
#    (run this INSIDE the CT/VM — must not be bound to 127.0.0.1 only)
ss -ltnp | grep 5000

# 3. Can the host reach the guest directly?
curl -I http://10.10.10.130:5000

# 4. Is a firewall inside the guest blocking it?
#    (inside the CT) — firewalld or ufw
firewall-cmd --list-ports
```

The most common cause by far is **#2: the app is bound to `127.0.0.1` instead of `0.0.0.0`**,
so nothing outside the container can reach it no matter how correct your NAT is.

### "Public port X is already used"

Something already forwards that port. Find it:

```bash
grep -n -- "--dport 44000" /root/nat-firewall.sh
```

Pick a different public port, or `remove` the old one first.

### Rules disappeared after a reboot / after running nat-firewall.sh

If they were added by this script they're inside the managed blocks and will come back.
Confirm they're in the file:

```bash
sudo ./add-app-rules.sh list
grep -n "AUTO-APP-RULES" /root/nat-firewall.sh
```

If a rule is live but *not* in the file, it was added by hand and will be lost on the
next flush — re-add it with this script to make it permanent.

### I need to undo the last change

```bash
ls -lt /root/nat-firewall.sh.bak.* | head
cp /root/nat-firewall.sh.bak.20260728-101530 /root/nat-firewall.sh
bash /root/nat-firewall.sh    # re-apply the restored ruleset
```

### `remove` says "not active live (already gone)"

That's informational, not an error. It means the rule wasn't currently loaded (typically
because the firewall was flushed since it was added). The file lines are still removed.

---

## Important caveats

1. **Live ordering vs file ordering.** Live rules are appended to the *end* of each chain,
   while the file places them mid-chain. This only matters for traffic to `10.10.10.24`,
   since the RustDesk `DROP` rules sit near the end of FORWARD. For exact ordering,
   re-run the firewall script after adding:

   ```bash
   bash /root/nat-firewall.sh
   ```

2. **The FORWARD rule is currently redundant.** Your firewall already has a blanket
   `iptables -A FORWARD -i vmbr0 -o vmbr1 -j ACCEPT` near the top of the FORWARD chain,
   so rule #2 doesn't change behaviour today. It's still written because it matches your
   existing convention and keeps working if you ever tighten that blanket rule.

3. **This does not open ports inside the guest.** If the container runs its own firewalld
   or ufw, open the port there too.

4. **Don't delete the marker comments.** `list` and `remove` locate rules by them. If you
   remove the markers, the script will re-insert empty blocks on the next run and lose
   track of previously managed rules (the rules themselves keep working).

5. **`remove` matches on public port.** If two different apps somehow share a public port,
   removing it takes out both.

---

## Companion script: hostit.sh

`add-app-rules.sh` publishes a port. `hostit.sh` is what *runs* the app on that port
inside the container — auto-detecting whether it's static HTML, PHP, or Python.

```bash
# Inside the container: run the app in the background as a systemd service
sudo ./hostit.sh install myapp 5000 /var/www/myapp

# On the Proxmox host: publish it to the world
sudo ./add-app-rules.sh -i 10.10.10.130 -p 5000 -P 44000 -n myapp -y
```

`hostit.sh` commands:

| Command | Purpose |
|---|---|
| `hostit.sh <port> <path>` | Serve in the foreground (Ctrl+C to stop) |
| `hostit.sh install <name> <port> <path>` | Create + enable + start a systemd service |
| `hostit.sh start\|stop\|restart <name>` | Control the service |
| `hostit.sh status <name>` | Show service status |
| `hostit.sh logs <name> [-f]` | View / follow journald logs |
| `hostit.sh remove <name>` | Stop, disable, and delete the service |
| `hostit.sh list` | All hostit services and their state |

Detection: `*.php` → `php -S`; `manage.py` → Django `runserver`; `app.py`/`main.py`/`wsgi.py`
→ that entrypoint; `*.html` or anything else → `python3 -m http.server`.

For a plain Python script, the port is passed via the `PORT` and `HOST` environment
variables — your app must read them:

```python
import os
app.run(host=os.environ.get("HOST", "0.0.0.0"), port=int(os.environ.get("PORT", 5000)))
```

Django and PHP receive the port directly on the command line and always bind where told.
