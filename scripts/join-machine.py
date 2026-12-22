#!/usr/bin/env python3
"""Add this computer to your other Inbox servers through the local Inbox service.

On the server you already have:   join-machine.py invite
On the new machine:               join-machine.py preview      (then paste the invite)
                                  join-machine.py join         (paste it again, look, type "join")

The invite is a one-time inbox://join/... link that expires in 5 minutes. It is read from
stdin (hidden while you type or paste in a terminal, or piped: `join-machine.py join < file`),
never from the command line, and this script never writes it to a file or a log. The service's
secret, from the profile's service.json, is never printed.

The script only talks to the Inbox service on 127.0.0.1 (the URL in service.json). It sends no
proxy settings and follows no redirects. A join never removes or replaces an account on this
machine: if the preview finds an account that clashes, the script stops and you fix it in the app.

The profile is --profile, then $INBOX_PROFILE, then the platform default:
  macOS    ~/Library/Application Support/ly.anoma.inbox/profile
  Windows  %APPDATA%\\ly.anoma.inbox\\profile
  Linux    $XDG_DATA_HOME (or ~/.local/share)/ly.anoma.inbox/profile

Exit codes: 0 ok, 1 refused or failed, 2 bad usage, 3 cancelled at confirmation.
"""
import argparse
import getpass
import http.client
import json
import os
import re
import stat
import sys
from pathlib import Path

APP_ID = "ly.anoma.inbox"
INVITE_MAX = 4096                      # upstream join.rs INVITE
INVITE_RE = re.compile(r"\Ainbox://join/[A-Za-z0-9_-]+\Z")
URL_RE = re.compile(r"\Ahttp://127\.0\.0\.1:([0-9]{1,5})\Z")
SECRET_RE = re.compile(r"\A[A-Za-z0-9_-]{43}\Z")
ANSWER_MAX = 1024 * 1024
CONFIRM_WORD = "join"

# The service's constant refusal words (inbox-server mesh/join.rs), said plainly.
REFUSALS = {
    "wrong": "That invite isn't a valid one. Make a new one on the other server.",
    "used": "That invite was already used. Make a new one on the other server.",
    "expired": "That invite has expired (they last 5 minutes). Make a new one.",
    "unreachable": "The other server couldn't be reached from here.",
    "already": "This machine is already joined to that server.",
    "in_another": "This machine is already in a group with other servers; it isn't joined to another.",
    "problem": "An account here clashes with one on the other server. Fix it in the app first.",
    "unsent_work": "An account here still has drafts or unsent changes. Let them finish first.",
    "unconfirmed": "That invite came from a connection whose code wasn't confirmed here.",
    "removed": "This machine was removed from that group.",
    "not_reachable": "This server isn't reachable by your other servers yet (turn on reach in the app).",
    "off": "Joining other servers is off on this machine.",
    "unauthorized": "The service refused this script's credential (service.json is stale?).",
}


class Fail(Exception):
    """A message for the person; never carries the secret or the invite."""

    def __init__(self, message, code=1):
        super().__init__(message)
        self.code = code


def clean(text, limit=120):
    """A remote-provided string made safe to print on a terminal."""
    text = "".join(ch if ch.isprintable() else " " for ch in str(text))
    return " ".join(text.split())[:limit]


def default_profile(platform=None, env=None, home=None):
    platform = platform or sys.platform
    env = os.environ if env is None else env
    home = Path(home) if home else Path.home()
    if env.get("INBOX_PROFILE"):
        return Path(env["INBOX_PROFILE"])
    if platform == "darwin":
        return home / "Library" / "Application Support" / APP_ID / "profile"
    if platform.startswith("win"):
        base = env.get("APPDATA")
        if not base:
            raise Fail("%APPDATA% isn't set; pass --profile.", 2)
        return Path(base) / APP_ID / "profile"
    base = env.get("XDG_DATA_HOME") or str(home / ".local" / "share")
    return Path(base) / APP_ID / "profile"


def read_service(profile):
    """(port, secret) from the profile's service.json, as upstream registration.rs trusts it."""
    path = Path(profile) / "service.json"
    try:
        st = os.lstat(path)
    except FileNotFoundError:
        raise Fail("The Inbox service isn't running for that profile (no service.json).")
    except OSError:
        raise Fail("service.json can't be read.")
    if not stat.S_ISREG(st.st_mode):
        raise Fail("service.json isn't a regular file; not trusting it.")
    if os.name == "posix":
        if st.st_mode & 0o077:
            raise Fail("service.json is readable by others; not trusting it.")
        if hasattr(os, "getuid") and st.st_uid != os.getuid():
            raise Fail("service.json belongs to another user; not trusting it.")
    try:
        with open(path, "rb") as f:
            raw = f.read(64 * 1024 + 1)
        if len(raw) > 64 * 1024:
            raise ValueError
        reg = json.loads(raw)
        url, secret = reg["url"], reg["secret"]
    except (OSError, ValueError, KeyError, TypeError):
        raise Fail("service.json can't be read.")
    match = URL_RE.match(url) if isinstance(url, str) else None
    port = int(match.group(1)) if match else 0
    if not 0 < port < 65536:
        raise Fail("service.json doesn't name a loopback address (http://127.0.0.1:<port>); not using it.")
    if not isinstance(secret, str) or not SECRET_RE.match(secret):
        raise Fail("service.json's secret isn't in the expected form.")
    return port, secret


class Service:
    """The local Inbox service: plain HTTP to 127.0.0.1 only, no proxy, no redirects."""

    def __init__(self, port, secret, connect=http.client.HTTPConnection):
        self._port, self._secret, self._connect = port, secret, connect

    def __repr__(self):
        return "Service(127.0.0.1:%d)" % self._port

    def post(self, path, body, timeout):
        data = json.dumps(body).encode()
        headers = {
            "Host": "127.0.0.1:%d" % self._port,
            "Authorization": "Bearer " + self._secret,
            "Content-Type": "application/json",
            "Accept": "application/json",
            "Connection": "close",
        }
        conn = self._connect("127.0.0.1", self._port, timeout=timeout)
        try:
            conn.request("POST", path, body=data, headers=headers)
            resp = conn.getresponse()
            status = resp.status
            raw = resp.read(ANSWER_MAX + 1)
        except (OSError, http.client.HTTPException):
            raise Fail("The Inbox service didn't answer on 127.0.0.1:%d." % self._port)
        finally:
            conn.close()
        if len(raw) > ANSWER_MAX:
            raise Fail("The service's answer was too large.")
        try:
            answer = json.loads(raw) if raw else None
        except ValueError:
            answer = None
        if status == 200:
            if not isinstance(answer, dict):
                raise Fail("The service's answer wasn't understood.")
            return answer
        if 300 <= status < 400:
            raise Fail("The service answered with a redirect (%d); not following it." % status)
        word = answer.get("error") if isinstance(answer, dict) else None
        word = word if isinstance(word, str) and re.fullmatch(r"[a-z_]{1,40}", word) else None
        if status == 403 and word is None:
            raise Fail("The service only allows this from a program on the same computer.")
        if status == 421:
            raise Fail("The service refused the request's host name.")
        raise Fail(REFUSALS.get(word, "The service refused (%d%s)." % (status, ", " + word if word else "")))


def check_invite(text):
    text = (text or "").strip()
    if not text:
        raise Fail("No invite was given.", 2)
    if len(text) > INVITE_MAX or not INVITE_RE.match(text):
        raise Fail("That doesn't look like an invite (inbox://join/...).", 2)
    return text


def read_invite(stdin=None, prompt=getpass.getpass):
    """The invite from stdin: hidden prompt on a terminal, otherwise the first line piped in."""
    stdin = stdin or sys.stdin
    if stdin.isatty():
        text = prompt("Paste the invite (hidden), then Enter: ")
    else:
        text = stdin.readline(INVITE_MAX + 2)
    return check_invite(text)


def open_tty():
    """The terminal itself, for the confirmation, even when stdin is piped."""
    name = "CONIN$" if os.name == "nt" else "/dev/tty"
    try:
        return open(name, "r")
    except OSError:
        return None


def confirm(out, tty_open=open_tty):
    tty = tty_open()
    if tty is None:
        raise Fail("Joining needs you to confirm at a terminal; none is available.", 3)
    try:
        out.write('Type "%s" to join this machine to that server (anything else cancels): ' % CONFIRM_WORD)
        out.flush()
        answer = tty.readline(64)
    finally:
        tty.close()
    if answer.strip() != CONFIRM_WORD:
        raise Fail("Cancelled; nothing was changed.", 3)


ACTIONS = {"copy_here": "copied to this machine", "copy_there": "copied to the other server", "same": "on both already"}
PROBLEMS = {"other_name": "same mailbox, another id there", "name_taken": "id used for another mailbox there",
            "unsent_work": "drafts or unsent changes here"}


def show_preview(preview, out):
    server = preview.get("server") or {}
    plan = preview.get("plan") or []
    out.write("Other server: %s (%s, version %s)\n" % (
        clean(server.get("name") or "unnamed"), clean(server.get("kind") or "?"), clean(server.get("version") or "?", 40)))
    if server.get("key"):
        out.write("  key: %s...\n" % clean(server["key"], 16))
    out.write("Accounts:\n" if plan else "Accounts: none on either side\n")
    problems = 0
    for line in plan:
        if not isinstance(line, dict):
            continue
        action = ACTIONS.get(line.get("action"), clean(line.get("action") or "?"))
        problem = line.get("problem")
        if problem:
            problems += 1
        out.write("  %s %s: %s%s\n" % (
            "!" if problem else "-", clean(line.get("address") or line.get("account") or "?"), action,
            "  [blocked: %s]" % PROBLEMS.get(problem, clean(problem)) if problem else ""))
    return problems


def cmd_invite(service, out, err):
    answer = service.post("/api/mesh/invite", {}, timeout=30)
    invite = answer.get("invite")
    if not isinstance(invite, str) or not INVITE_RE.match(invite):
        raise Fail("The service's invite wasn't understood.")
    expires = answer.get("expires_in")
    err.write("One-time invite for another machine%s. Treat it like a password; paste it into "
              "`join-machine.py preview` / `join` there:\n" % (
                  ", valid %d min" % max(1, int(expires) // 60) if isinstance(expires, int) else ""))
    err.flush()
    out.write(invite + "\n")
    out.flush()
    return 0


def preview_of(service, invite):
    return service.post("/api/mesh/join/preview", {"invite": invite, "use_theirs": []}, timeout=60)


def cmd_preview(service, invite, out):
    problems = show_preview(preview_of(service, invite), out)
    if problems:
        out.write("This join would be refused until the blocked accounts are sorted out in the app.\n")
        return 1
    out.write("Nothing was changed. Run `join-machine.py join` to join.\n")
    return 0


def cmd_join(service, invite, out, tty_open=open_tty):
    problems = show_preview(preview_of(service, invite), out)
    if problems:
        raise Fail("Not joining: blocked accounts above. This script never removes or replaces an account; "
                   "sort them out in the app, then make a new invite.")
    confirm(out, tty_open)
    # use_theirs stays empty: the service then removes no account here.
    view = service.post("/api/mesh/join", {"invite": invite, "use_theirs": []}, timeout=180)
    servers = [s for s in view.get("servers") or [] if isinstance(s, dict)]
    out.write("Joined. Servers now: %s\n" % (", ".join(clean(s.get("name") or "unnamed", 60) for s in servers) or "?"))
    return 0


def parser():
    p = argparse.ArgumentParser(
        prog="join-machine.py",
        description="Join this machine to your other Inbox servers via the local Inbox service.",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog=(
            "steps:\n"
            "  1. on a server you have:  join-machine.py invite      (prints a 5-minute one-time invite)\n"
            "  2. on the new machine:    join-machine.py preview     (paste it; shows what joining would do)\n"
            "  3. on the new machine:    join-machine.py join        (paste again; type \"join\" to confirm)\n"
            "The invite is read from stdin only (hidden at a terminal, or `< file`), never as an argument.\n"
            "Only 127.0.0.1 from service.json is contacted; no redirects; no account is ever removed.\n"
            "Profile: --profile, else $INBOX_PROFILE, else the platform's ly.anoma.inbox/profile."),
    )
    p.add_argument("--profile", type=Path, help="Inbox profile folder holding service.json")
    p.add_argument("command", choices=["invite", "preview", "join"])
    return p


def main(argv=None, stdin=None, out=None, err=None, connect=http.client.HTTPConnection, tty_open=open_tty):
    out, err = out or sys.stdout, err or sys.stderr
    args = parser().parse_args(argv)
    try:
        profile = args.profile or default_profile()
        service = Service(*read_service(profile), connect=connect)
        if args.command == "invite":
            return cmd_invite(service, out, err)
        invite = read_invite(stdin)
        if args.command == "preview":
            return cmd_preview(service, invite, out)
        return cmd_join(service, invite, out, tty_open)
    except Fail as fail:
        err.write("join-machine: %s\n" % fail)
        return fail.code
    except KeyboardInterrupt:
        err.write("\njoin-machine: cancelled; nothing was changed.\n")
        return 3


if __name__ == "__main__":
    sys.exit(main())