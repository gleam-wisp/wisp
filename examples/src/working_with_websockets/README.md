# Wisp Example: Working with WebSockets

```sh
gleam run -m working_with_websockets/app  # Run the server
```

This example shows how to upgrade a request to a WebSocket, with two
endpoints:

- `/echo` sends every text frame back to the client.
- `/chat?name=Lucy` joins a chat room, where every line is sent to everyone
  connected.

This example is based off of the ["Hello, World!" example][hello], and uses
concepts from the [routing example][routing] so read those first. The additions
are detailed here and commented in the code.

[hello]: [examples/src/hello_world](./../hello_world/)
[routing]: [examples/src/hello_world](./../routing/)

### [`gleam.toml`](../../gleam.toml) file

The `gleam_otp` package has been added as a dependency, to run the chat room
as an actor.

### `app` module

The chat room is started once in `main`, and passed to the router so that every
chat connection can join it.

### `app/router` module

The `wisp.websocket` function upgrades a request to a WebSocket. It runs after
the middleware, so the request could have its session or authentication
checked first, just like any other route.

Each call to `wisp.websocket` chooses its own state and message types. The
echo endpoint uses `Nil` for both, while the chat endpoint keeps a `Member`
record as its state and receives `String` lines of chat from the room. Both
return an ordinary `Response`, so they can be served by the same router.

Messages from the rest of the application reach a WebSocket through the
selector it returns from `on_init`, arriving at the handler as
`websocket.Custom` messages.

### `app/chat_room` module

A small actor that keeps track of the members of the chat, and sends every
line of chat to all of them.

### Unit tests [examples/test/working_with_websockets/](../../test/working_with_websockets/)

The `wisp/simulate` module can run a WebSocket in the test process. The tests
send frames with `simulate.send_text`, handle messages from the chat room with
`simulate.receive_message`, and check what was sent to the client with
`simulate.sent_frames`.
