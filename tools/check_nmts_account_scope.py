"""Run only in GitHub Actions: prove the approved integration keeps old files intact."""
import os
import subprocess

if os.environ.get("GITHUB_ACTIONS") != "true":
    raise SystemExit("This scope check must run on a GitHub hosted runner")

baseline = "acaa0f511b881a32690dc37781e12e5b8b358007"
allowed = {
    "android_app/lib/ios_style/mine_screen.dart",
    "ios/tingshu/tingshu/UI/Mine/MineScreen.swift",
}
changes = subprocess.check_output(
    ["git", "diff", "--name-status", "--no-renames", baseline, "HEAD"], text=True
)
violations = []
for line in changes.splitlines():
    status, path = line.split("\t", 1)
    if status == "A":
        continue
    if status == "M" and path in allowed:
        continue
    violations.append(line)
if violations:
    raise SystemExit("Unapproved changes to pre-existing files:\n" + "\n".join(violations))
print("PASS: only the two approved existing My screens changed; other paths are new files.")
