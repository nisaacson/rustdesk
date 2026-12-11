#!/usr/bin/env python3
"""Run macOS codesign + create-dmg in mini's logged-in Aqua session so the keychain can sign."""
import os
from pathlib import Path
import plistlib
import shlex
import subprocess
import sys
import time


def main() -> int:
    if len(sys.argv) != 5:
        sys.exit("usage: macos-sign-on-mini.py <snapshot-dir> <app-path> <dmg-path> <identity>")

    snapshot = Path(sys.argv[1]).resolve()
    app_path = Path(sys.argv[2]).resolve()
    dmg_path = Path(sys.argv[3]).resolve()
    identity = sys.argv[4]

    domain = f"gui/{os.getuid()}"
    label = f"com.nisaacson.rustdesk.sign.{os.getpid()}"
    status = snapshot / "sign-macos.status"
    log = snapshot / "sign-macos.log"
    job = snapshot / "sign-job.plist"
    runner = snapshot / "sign-runner.sh"

    if subprocess.run(
        ["launchctl", "print", domain],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    ).returncode != 0:
        sys.exit("Log into mini's desktop before signing a macOS app.")

    status.unlink(missing_ok=True)
    log.unlink(missing_ok=True)

    entitlements = snapshot / "flutter/macos/Runner/Release.entitlements"
    sign_script = snapshot / ".github/scripts/sign-macos-app.sh"
    dmg_sign_cmd = ""
    if identity != "-":
        dmg_sign_cmd = (
            f"codesign --force --options runtime --timestamp "
            f"-s {shlex.quote(identity)} --deep --strict {shlex.quote(str(dmg_path))}\n"
        )

    runner.write_text(
        "#!/usr/bin/env bash\n"
        "set -euo pipefail\n"
        'export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"\n'
        "finish() {\n"
        "  rc=$?\n"
        f"  printf '%s\\n' \"$rc\" > {shlex.quote(str(status))}.tmp\n"
        f"  mv {shlex.quote(str(status))}.tmp {shlex.quote(str(status))}\n"
        "}\n"
        "trap finish EXIT\n"
        f"cd {shlex.quote(str(snapshot))}\n"
        f"bash {shlex.quote(str(sign_script))} {shlex.quote(str(app_path))} {shlex.quote(identity)} {shlex.quote(str(entitlements))}\n"
        f"rm -f {shlex.quote(str(dmg_path))}\n"
        "create-dmg \\\n"
        "  --skip-jenkins \\\n"
        '  --volname "RustDesk Installer" \\\n'
        '  --icon "RustDesk.app" 200 190 \\\n'
        '  --hide-extension "RustDesk.app" \\\n'
        "  --window-size 800 400 \\\n"
        "  --app-drop-link 600 185 \\\n"
        f"  {shlex.quote(str(dmg_path))} \\\n"
        f"  {shlex.quote(str(app_path))}\n"
        + dmg_sign_cmd
    )
    runner.chmod(0o755)

    job.write_bytes(
        plistlib.dumps(
            {
                "Label": label,
                "ProgramArguments": ["/bin/bash", str(runner)],
                "RunAtLoad": True,
                "LimitLoadToSessionType": "Aqua",
                "StandardOutPath": str(log),
                "StandardErrorPath": str(log),
            }
        )
    )

    try:
        subprocess.run(["launchctl", "bootstrap", domain, str(job)], check=True, timeout=15)
        subprocess.run(["launchctl", "kickstart", f"{domain}/{label}"], check=True, timeout=15)
        deadline = time.monotonic() + 300
        while not status.exists():
            if time.monotonic() >= deadline:
                sys.exit(f"macOS signing timed out; see {log} on mini.")
            time.sleep(0.25)
        if log.exists():
            sys.stdout.write(log.read_text())
        return int(status.read_text().strip())
    finally:
        subprocess.run(
            ["launchctl", "bootout", f"{domain}/{label}"],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=15,
        )


if __name__ == "__main__":
    sys.exit(main())
