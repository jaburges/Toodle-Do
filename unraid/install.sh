#!/bin/bash
# Run once on the Unraid host from the extracted template kit or repository.
set -euo pipefail
cd -- "$(dirname -- "$0")"
[[ -f /etc/unraid-version && $EUID == 0 ]] || {
  echo "Run from the Unraid terminal as root." >&2
  exit 1
}
template=/boot/config/plugins/dockerMan/templates-user/my-Toodle-Do.xml
data=/mnt/user/appdata/toodle-do
logo=icon.png
[[ -f $logo ]] || logo=../backend/toodle/icon.png
[[ -s $logo && -s toodle-do.xml ]] || {
  echo "Missing template or logo. Extract the entire Toodle-Do-Unraid kit first." >&2
  exit 1
}
if [[ -e $template ]]; then
  echo "Template already exists; keeping your settings. Use Docker > Check for Updates."
  exit 0
fi
if [[ ! -d /mnt/user/appdata ]] || ! docker info >/dev/null; then
  echo "Start the array and Docker, and create the appdata share first." >&2
  exit 1
fi
if [[ ! -e $data ]]; then
  install -d -m 0700 -o 10001 -g 10001 "$data"
elif [[ ! -d $data || $(stat -c '%u:%g' "$data") != 10001:10001 ]]; then
  echo "Check ownership of $data (expected 10001:10001). No data changed." >&2
  exit 1
fi
install -D -m 0644 "$logo" /var/lib/docker/unraid/images/Toodle-Do-icon.png
install -D -m 0600 toodle-do.xml "$template"
echo "Open Docker > Add Container > User templates > Toodle-Do."
