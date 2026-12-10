# Client API contract

This folder holds the contract between the server and the clients: endpoints, payloads and live updates. Only `quad-coordinator` edits it. The server implements the contract, and the clients consume it. Each side keeps tests against it.

The contract uses the routes that the web UI uses. It names only the fields that clients use. The server can send more fields. A client must ignore fields that it does not know.

Fixture: `fixtures/state.json` is one valid state payload. The server tests that its payload has every field that this contract names, with the named type, and that the slots are 0 to 3. The clients test that they decode the fixture. The fixture has other fields too, which clients must ignore.

## Version

The state payload has `"v": 3`. When the server changes a field that this contract names, it increases `v`, and this contract changes first.

## Access

The routes below need no page token when the request has no `Origin` header and no `Sec-Fetch-Site` header. A native client sends neither header.

A browser request still needs the page token, and all other web UI checks stay the same. The host check applies to all requests.

A POST request must have the content type `application/json`.

## Routes

| Method | Path | Use |
|---|---|---|
| GET | `/api/state` | the current state, one JSON object |
| GET | `/api/events` | live state, as server-sent events |
| POST | `/api/actions` | change the wall; the response is the new state |

The base URL is the server's host, for example `https://quadlink.et42.net`.

## Discovery

A client finds servers by DNS service discovery (DNS-SD, RFC 6763) for the service type `_quad._tcp`. The records are unicast DNS-SD in the network's search domain, so a client on any subnet or on the VPN finds them. Apple's Bonjour browse APIs read them with no multicast.

| Record | Value |
|---|---|
| SRV | host name and port of the server, for example `quadlink.et42.net` port 443 |
| TXT `scheme` | `https` or `http` |
| TXT `path` | the base path, `/` when the API is at the root |

The base URL is `<scheme>://<SRV host>:<SRV port><path>`; clients leave out the default port for the scheme. A client must also let the user type a base URL, for networks without the records.

### `GET /api/events`

The response is `text/event-stream`. Each event has one `data:` line that holds the full state, the same as `GET /api/state`. The first event comes immediately after the client connects. After that, an event comes only when the state changes, and two events come at least 0.25 s apart.

When there are no changes for 15 s, the server sends a comment line (`: keepalive`). If the connection stops, the client connects again after 2 s.

### `POST /api/actions`

The body is one JSON object:

| Action | Body | Result |
|---|---|---|
| swap | `{"action": "swap", "a": 0, "b": 2}` | slots `a` and `b` change places, and both get a soft lock |
| place | `{"action": "place", "channel": "shroud", "slot": 1}` | the channel plays in the slot, with a hard lock |
| lock | `{"action": "lock", "slot": 1, "soft": false}` | the slot keeps its channel; `soft: false` is a hard lock, `soft: true` a soft lock |
| unpin | `{"action": "unpin", "slot": 1}` | the slot's lock ends; the slot follows the normal rules again |

If the action succeeds, the status is 200 and the body is the new state. If the action is not valid, the status is 400 and the body is `{"error": "<text>"}`. Show the error text to the user.

## State payload

```
{
  "v": 3,
  "slots":    [ Slot, Slot, Slot, Slot ],
  "channels": [ Channel, ... ]
}
```

### Slot

`slots` always has four entries, slots 0 to 3 in order. The API numbers slots from 0, and stream URLs number them from 1: slot N plays at `/streams/ll/N+1`. Clients show slot N as tile N+1. Every `slot`, `a` and `b` in the API uses the 0-based number.

| Field | Type | Meaning |
|---|---|---|
| `slot` | int | 0 to 3 |
| `channel` | string or null | the channel key; null when the slot is empty |
| `display_name` | string or null | the streamer name to show |
| `category` | string or null | the game or category |
| `hold` | string or null | `hard` or `soft` when the slot is locked; null when it is not |

Clients call a slot with a `hold` "locked". The two strengths:

- A soft lock keeps the slot's channel in place against reordering: channels already on the wall don't take its slot. A new channel with a higher score can still replace it.
- A hard lock keeps the slot's channel until that channel goes offline or a client unpins the slot. Nothing replaces it.

The server orders the slots that have no lock by score, highest first. Clients show "Lock" (a hard lock) for a slot without a hard lock, and "Unlock" (unpin) for a slot with any lock.

### Channel

`channels` holds every channel in the server's config, and the channels added from Explore. Each channel has one entry, also when the config lists it in more than one group.

| Field | Type | Meaning |
|---|---|---|
| `channel` | string | the channel key, for `place` |
| `display_name` | string | the streamer name to show |
| `category` | string or null | the game or category |
| `state` | string | `in quad` when a slot plays it; else `live`, `offline`, `no video`, `rejected` or `lookup failed` |
| `slot` | int or null | the slot that plays it; null when no slot plays it |
| `extra` | bool | true when it comes from Explore, not from the config |
| `priority` | number or null | higher is better |

## Candidates

A candidate is a channel that a client can place in a slot. The Apple "More" menu shows the candidates. The web UI rail uses the same rule, and its filters can also show offline channels. The rule:

1. Use only entries with `extra` false, `slot` null and `state` `live`.
2. Sort them by `priority`, highest first. A null priority goes last. Equal priorities keep payload order.

In the fixture, the candidates are `echo`, `delta` and `hotel`, in that order.

A planned change adds fallback channels. Clients then show a fallback channel only when fewer than four channels that are not fallback channels are live. This contract changes before that work starts.
