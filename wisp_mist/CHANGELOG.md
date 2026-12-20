# Changelog

## v2.0.0 - Unreleased

- **Breaking:** Requires Wisp v3.
- WebSocket responses created with `wisp.websocket` are now upgraded and run.
  Headers set on the response are not sent, as Mist writes the upgrade
  response itself.
- Mist does not limit the size of WebSocket messages, including compressed
  messages that expand when decompressed. A client can make the server hold
  very large messages in memory.
