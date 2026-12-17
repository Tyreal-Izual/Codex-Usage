# Privacy and limitations

[Quick start](../README.md) · [中文快速开始](../README.zh-CN.md)

- The native app talks to its Python helper over private pipes and opens no HTTP port.
- Local Codex/Claude files are read for usage metadata; conversation contents are not
  displayed/exported, and transcripts are not modified. Exports may contain local paths.
- Adding an SSH host enables read-only session collection for the enabled Codex and Claude sources using your existing OpenSSH configuration. The remote worker runs from the command line, returns session UUIDs, model names, dates, counters and file change signatures, and requires no remote installation. Claude sends hashed request identities and usage metadata; conversation text, project paths and credentials stay on the host. Private per-host cache files under `CODEX_USAGE_CACHE_DIR/ssh-usage` and `CODEX_USAGE_CACHE_DIR/claude-ssh-usage` retain the last successful snapshot for offline use. The host report in JSON exports includes configured host names.
- Codex online queries reuse the local signed-in account for read-only requests.
  Subscription endpoints are unofficial and may change. Admin API access is optional.
  Both Codex transports omit raw HTTP error bodies and invalid JSON response excerpts
  from diagnostics and exports. HTTP status codes and parse errors remain available.
- Claude capture writes sanitized limit snapshots and its own configuration/support
  files. Both the optional schedule and a manual refresh with a configured trusted
  project can run the Claude CLI and `/usage` without a prompt. Client startup
  may run configured hooks or network requests.
- Radar/Isambard fetch public pages without sending account or transcript data.
  HTTPS always verifies certificates and hostnames using the configured CA roots.
- Demo mode uses synthetic data. Setup checks do not read credentials; optional
  HTTPS diagnostics contact public endpoints without account credentials.
- The [legacy web server](../WEB_DASHBOARD.md) retains its loopback default and authentication.

Review exports before sharing, and keep credentials, private caches and account
screenshots out of Git. See [data boundaries](development.md#data-boundaries)
for accuracy boundaries; displayed values are operational information, not billing statements.
