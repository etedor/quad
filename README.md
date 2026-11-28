# Quad

Quad shows four live streams on one screen. The server selects the channels and relays them to the clients. The clients play the streams and show a glow around them.

- `server/`: the daemon, the LL-HLS relay, the web UI and the API. See `server/README.md`.
- `apple/`: the client for macOS. Clients for tvOS and iOS come later.
- `api/`: the contract between the server and the clients.
