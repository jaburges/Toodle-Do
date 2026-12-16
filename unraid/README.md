# Toodle-Do on Unraid

Use a current Unraid release with Docker enabled and the `appdata` share on
local storage. This is an API and MCP service, not a browser dashboard.
The template uses a private prebuilt image. Without registry access, see
[building from source](https://github.com/jaburges/Toodle-Do/blob/main/docs/hosting.md#unraid).

## One-time installation

1. Sign in to GitHub with an account that can read the [private package](https://github.com/users/jaburges/packages/container/package/toodle-do).
   Create a [classic personal access token](https://github.com/settings/tokens/new?scopes=read:packages)
   with just `read:packages`. In the Unraid terminal as root, run:

   ```sh
   docker login ghcr.io -u jaburges
   docker pull ghcr.io/jaburges/toodle-do:latest
   ```

   Use your GitHub username if different. Paste the token at Docker's password
   prompt only. Docker Manager reads root's Docker login for private pulls and
   version checks. Don't put the GitHub token in the XML or in the container.
   The login may not survive a reboot on Unraid's RAM filesystem. If needed,
   sign in again after reboot or token expiry. Protect any stored Docker config.

2. Download **Toodle-Do-Unraid** from a successful [Actions run](https://github.com/jaburges/Toodle-Do/actions/workflows/backend-image.yml).
   Extract the ZIP and copy its contents to a temporary folder on the Unraid
   server. In that folder, run `bash install.sh`. This adds the user template,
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
the version reads "not available", check the login and `docker pull` above.
For a specific release use `ghcr.io/jaburges/toodle-do:sha-<full-commit-SHA>`
or its digest. Restore compatible data if reverting a database migration.

An existing manual installation can use **Edit** to switch its Repository
to the `:latest` image and set the Advanced icon URL to
`http://127.0.0.1:8765/icon.png`. Keep existing settings. Docker Manager
fetches this logo from the running server without access to GitHub.
