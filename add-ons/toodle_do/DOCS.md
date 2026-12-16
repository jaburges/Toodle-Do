# Toodle-Do server

Install this app only if Home Assistant OS will host your database. Use the
separate **Toodle-Do integration** for Home Assistant to-do entities, including
when you already run Toodle-Do on Docker or Unraid.

1. Set `token` to a private random owner token (at least 32 visible ASCII
   characters, no spaces). Save a copy outside Home Assistant.
2. Start the app. Port 8765 must be free. Host networking shares Core's
   loopback; the API listens **only** on `127.0.0.1:8765`, not on the LAN.
3. Install the integration, enter `http://127.0.0.1:8765` and a token, and
   select only the lists you wish to share. Prefer a separate write token
   with deletion explicitly granted if needed.

The service uses the Supervisor time zone. SQLite lives in
`/data/db/toodle.db`. Include this app in encrypted backups; Supervisor stops
it during backup. Other devices need a trusted HTTPS reverse proxy with
access to host loopback. No ingress or web interface is included.

The app uses `ghcr.io/jaburges/toodle-do:latest` as its base. If the registry is
unavailable, see [local installation](https://github.com/jaburges/Toodle-Do/blob/main/docs/hosting.md#home-assistant-os-app).
