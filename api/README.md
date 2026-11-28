# Client API contract

This folder holds the contract between the server and the clients: endpoints, payloads and live updates. Only `quad-coordinator` edits it. The server implements the contract, and the clients consume it. Each side keeps tests against it.

The contract does not exist yet. The first version describes the read-only wall state and its live updates. The Apple client's number menu needs this data to list the live streams.
