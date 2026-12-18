# Reordering queued prompts: server support check (OL-27)

Date of check: 2026-12-18. Basis: the repository's OpenAPI snapshot of 2026-10-19
(`ResearchSources/opencode-v2-openapi-2026-10-19.json`, 144 operations). No live server was used.

## Finding

The v2 API has **no operation that reorders, moves or edits queued prompts**. The only prompt operations are:

| Operation | Use |
| --- | --- |
| `POST /api/session/{sessionID}/prompt` (`session.prompt`) | Add a prompt (it queues when the session is busy). |
| cancel / steer actions already used by OpenLens | Remove a queued prompt, or deliver it at the next step. |

There is no `PUT`/`PATCH` on a queued prompt, no position field, and no "move" action in the snapshot, and no
event that reports a queue order change made elsewhere.

## Decision

Reordering is **not implemented**. The existing actions (cancel, Steer at next step) are unchanged.

Not done on purpose: emulating a move by cancelling prompts and sending them again. That would change prompt ids,
could duplicate or lose a prompt that started on another device in between, and is not idempotent.

## What would make it possible

A server operation that takes the prompt id and a target position (or an ordered id list), keeps ids stable, and
rejects the move when the prompt already started. When it exists:

1. Offer "Move to front" only when the connected server advertises it (probe through server info, never by trying
   the mutation).
2. After the move, reload the queue from the server so the displayed order is the server's order.
3. If the server answers that the prompt already started, refresh and say so.

Until then the queue order shown in the app is the order the server reports, which is the order prompts were sent.
