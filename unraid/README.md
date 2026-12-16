# Toodle-Do on Unraid

Use a current Unraid release with Docker enabled and the `appdata` share on
local storage. This is an API and MCP service, not a browser dashboard.
The template follows the tested `latest` image on GitHub Container Registry.

## One-time installation

1. Check that Unraid can download the prebuilt image:

   ```sh
   docker pull ghcr.io/jaburges/toodle-do:latest
   ```

   If GHCR denies access, see the [local fallback](https://github.com/jaburges/Toodle-Do/blob/main/docs/hosting.md#unraid).

2. Extract the [repository ZIP](https://github.com/jaburges/Toodle-Do/archive/refs/heads/main.zip)
   on Unraid and run `bash unraid/install.sh` from its root as root. Alternatively
   run `bash install.sh` from the **Toodle-Do-Unraid** [Actions artifact](https://github.com/jaburges/Toodle-Do/actions/workflows/backend-image.yml).
   This adds the user template,
   caches the Daybreak logo and creates `/mnt/user/appdata/toodle-do` for
   `10001:10001` if missing. It does not overwrite an existing template.

3. In **Docker → Add Container → User templates**, select **Toodle-Do**.
   Leave Repository set to `ghcr.io/jaburges/toodle-do:latest`. Set the time
   zone and a separate **Owner token** generated with `openssl rand -hex 32`.
   Keep it in a password manager. The saved Unraid template masks it in the
   UI but stores it in plaintext. Protect the flash drive and backups.
   Click **Apply**. Enable **Autostart** if desired.
4. On Unraid, run `curl -fsS http://127.0.0.1:8765/health` and expect
   `{"status":"ok"}`. The port is deliberately host-only. For other devices
   use a trusted HTTPS proxy with access to host loopback. Set **MCP proxy
   hosts** under Advanced if using `/mcp` behind that proxy.

## Updates

Stop Toodle-Do and back up the entire appdata folder before upgrading. Use
**Docker → Check for Updates → Update** on the Toodle-Do row. Keep the same
data mapping and owner token. The template does not need reinstalling. If
the version reads "not available", check the `docker pull` above.
For a specific release use `ghcr.io/jaburges/toodle-do:sha-<full-commit-SHA>`
or its digest. Restore compatible data if reverting a database migration.

An existing manual installation can use **Edit** to switch its Repository
to the `:latest` image and set the Advanced icon URL to
`http://127.0.0.1:8765/icon.png`. Keep existing settings. Docker Manager
fetches this logo from the running server without access to GitHub.
