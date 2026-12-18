# PTY (remote terminal) contract check (OL-28)

Date of check: 2026-12-18. Basis: the repository's OpenAPI snapshot of 2026-10-19
(`ResearchSources/opencode-v2-openapi-2026-10-19.json`; `info.version` 0.0.1 is the API document version, the
installed server is identified by `GET /api/info`). **No trial against a live server in an isolated test
environment was run for this check**, so everything below is the documented contract, not observed behaviour.

## Operations (all take `location` as a query parameter)

| Operation | Notes |
| --- | --- |
| `GET /api/pty` | Lists PTY sessions for a location, including exited ones until removed. |
| `POST /api/pty` | Creates a PTY (command, args, cwd, title, env). |
| `GET /api/pty/{ptyID}` | Status `running` / `exited`, `pid`, `exitCode` once exited. |
| `PUT /api/pty/{ptyID}` | Updates title or viewport size (resize). |
| `DELETE /api/pty/{ptyID}` | "Terminate and remove" the session. |
| `POST /api/pty/{ptyID}/connect-token` | Short-lived single-use ticket (`ticket`, `expires_in`), `x-opencode-ticket` header. |
| `GET /api/pty/{ptyID}/connect` | WebSocket, `location[directory]`, `cursor`, `ticket` query; streams output, accepts input. |

Experimental `persistent-pty` operations (`/api/experimental/persistent-pty/*`, per-session `terminal`) also exist:
create/list/get/update/remove, `snapshot`, `connect-token`, `connect`, `handoff`, `shutdown`.

## Points the plan asks about

- **Authentication:** the WebSocket is opened with a single-use ticket from `connect-token`, so the stream itself does
  not need the Basic credentials. Ticket lifetime is short; reconnecting needs a new ticket.
- **Project isolation:** every call is scoped by `location`, and the PTY has its own `cwd`. The snapshot does not
  state whether `cwd` may leave the project directory. This must be tested.
- **Stream, resize, exit:** `cursor` suggests replay from an offset after a reconnect; resize is `PUT` with a viewport
  size; `exitCode` exposes termination. Exact frame format (text/binary, control messages) is not in the OpenAPI
  document.
- **Closing the view vs ending the process:** `DELETE` terminates the process, and nothing in the contract says that
  dropping the WebSocket does. The UI must therefore never imply that closing the view ended the process, and
  must offer an explicit "End process" (DELETE) separate from "Close".
- **After a lost connection:** whether the process keeps running is the server's behaviour (the retained
  `exited`/`running` sessions suggest it does). Not verified.
- **Data protection:** terminal output can contain secrets. It must not go to logs, crash reports, previews, Live
  Activities or lock-screen content, and typed commands must not be replayed after a reconnect.

## Open questions that need a live trial

1. Wire format of the WebSocket (framing, resize/control messages, what `cursor` counts).
2. What happens to a running process when the socket drops, and for how long output is retained.
3. Whether `cwd` and `env` are constrained to the project and whether `command` can be restricted.
4. Which server versions ship `/api/pty` (the documentation snapshot is not a release).

## Decision

**Do not implement OL-29 yet.** The contract is incomplete on the points that matter for safety (isolation, what
survives a disconnect, wire format), and the plan requires a trial in an isolated test environment before building a
terminal. OL-29 stays blocked until a trial answers the four questions above and records the server versions,
available operations and results here.
