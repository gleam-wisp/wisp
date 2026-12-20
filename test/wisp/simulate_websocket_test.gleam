import gleam/erlang/process.{type Subject}
import gleam/http
import gleam/int
import wisp
import wisp/simulate
import wisp/websocket

// An echo endpoint that stops when it receives "bye", and reports its state
// (the number of frames echoed) to `closed` when it closes.
fn echo_endpoint(closed: Subject(Int)) -> wisp.Response {
  wisp.websocket(
    simulate.request(http.Get, "/echo"),
    on_init: fn(_conn, selector) { #(0, selector) },
    handler: fn(conn, count, message) {
      case message {
        websocket.Text("bye") -> websocket.stop()
        websocket.Text(text) -> {
          let assert Ok(Nil) = websocket.send_text(conn, text)
          websocket.continue(count + 1)
        }
        websocket.Binary(data) -> {
          let assert Ok(Nil) = websocket.send_binary(conn, data)
          websocket.continue(count + 1)
        }
        websocket.Custom(Nil) -> websocket.continue(count)
      }
    },
    on_close: fn(count) { process.send(closed, count) },
  )
}

pub fn echo_test() {
  let assert Ok(socket) =
    simulate.websocket(echo_endpoint(process.new_subject()))

  let socket = simulate.send_text(socket, "hi")

  assert simulate.sent_frames(socket) == [simulate.TextFrame("hi")]
}

pub fn binary_echo_test() {
  let assert Ok(socket) =
    simulate.websocket(echo_endpoint(process.new_subject()))

  let socket = simulate.send_binary(socket, <<1, 2, 3>>)

  assert simulate.sent_frames(socket) == [simulate.BinaryFrame(<<1, 2, 3>>)]
}

pub fn frames_are_oldest_first_test() {
  let assert Ok(socket) =
    simulate.websocket(echo_endpoint(process.new_subject()))

  let socket =
    socket
    |> simulate.send_text("one")
    |> simulate.send_text("two")

  assert simulate.sent_frames(socket)
    == [simulate.TextFrame("one"), simulate.TextFrame("two")]
}

pub fn custom_message_test() {
  let inboxes = process.new_subject()
  let response =
    wisp.websocket(
      simulate.request(http.Get, "/ws"),
      on_init: fn(_conn, selector) {
        let inbox = process.new_subject()
        process.send(inboxes, inbox)
        #(Nil, process.select(selector, inbox))
      },
      handler: fn(conn, state, message) {
        case message {
          websocket.Custom(n) -> {
            let assert Ok(Nil) =
              websocket.send_text(conn, "got " <> int.to_string(n))
            websocket.continue(state)
          }
          websocket.Text(_) | websocket.Binary(_) -> websocket.continue(state)
        }
      },
      on_close: fn(_state) { Nil },
    )

  let assert Ok(socket) = simulate.websocket(response)
  let assert Ok(inbox) = process.receive(inboxes, 0)
  process.send(inbox, 42)

  let assert Ok(socket) = simulate.receive_message(socket, within: 100)

  assert simulate.sent_frames(socket) == [simulate.TextFrame("got 42")]
}

pub fn receive_message_times_out_test() {
  let assert Ok(socket) =
    simulate.websocket(echo_endpoint(process.new_subject()))

  let assert Error(Nil) = simulate.receive_message(socket, within: 10)
}

pub fn not_a_websocket_test() {
  let assert Error(Nil) = simulate.websocket(wisp.ok())
}

pub fn stop_closes_and_runs_on_close_test() {
  let closed = process.new_subject()
  let assert Ok(socket) = simulate.websocket(echo_endpoint(closed))

  let socket =
    socket
    |> simulate.send_text("one")
    |> simulate.send_text("bye")

  assert simulate.is_closed(socket)
  let assert Ok(1) = process.receive(closed, 0)
  let assert Error(Nil) = process.receive(closed, 0)
}

pub fn send_after_stop_is_ignored_test() {
  let closed = process.new_subject()
  let assert Ok(socket) = simulate.websocket(echo_endpoint(closed))

  let socket =
    socket
    |> simulate.send_text("bye")
    |> simulate.send_text("again")

  assert simulate.is_closed(socket)
  assert simulate.sent_frames(socket) == []
  let assert Ok(0) = process.receive(closed, 0)
  let assert Error(Nil) = process.receive(closed, 0)
}

pub fn close_runs_on_close_once_test() {
  let closed = process.new_subject()
  let assert Ok(socket) = simulate.websocket(echo_endpoint(closed))
  let socket = simulate.send_text(socket, "one")

  assert !simulate.is_closed(socket)
  let socket = simulate.close(socket)

  assert simulate.is_closed(socket)
  let assert Ok(1) = process.receive(closed, 0)
  let assert Error(Nil) = process.receive(closed, 0)
}

pub fn close_twice_runs_on_close_once_test() {
  let closed = process.new_subject()
  let assert Ok(socket) = simulate.websocket(echo_endpoint(closed))

  let _socket =
    socket
    |> simulate.close
    |> simulate.close

  let assert Ok(0) = process.receive(closed, 0)
  let assert Error(Nil) = process.receive(closed, 0)
}

pub fn frames_after_close_are_ignored_test() {
  let assert Ok(socket) =
    simulate.websocket(echo_endpoint(process.new_subject()))

  let socket =
    socket
    |> simulate.close
    |> simulate.send_text("after close")

  assert simulate.sent_frames(socket) == []
}

pub fn frames_before_close_are_kept_test() {
  let assert Ok(socket) =
    simulate.websocket(echo_endpoint(process.new_subject()))

  let socket =
    socket
    |> simulate.send_text("before")
    |> simulate.close

  assert simulate.sent_frames(socket) == [simulate.TextFrame("before")]
}

// Two endpoints with different state and message types, served by one router.

type ChatRoom {
  ChatRoom(name: String, received: Int)
}

type Broadcast {
  Broadcast(text: String)
}

fn router(
  request: wisp.Request,
  chat_inboxes: Subject(Subject(Broadcast)),
) -> wisp.Response {
  case wisp.path_segments(request) {
    // state: Int, message: Nil
    ["echo"] ->
      wisp.websocket(
        request,
        on_init: fn(_conn, selector) { #(0, selector) },
        handler: fn(conn, count, message) {
          case message {
            websocket.Text(text) -> {
              let assert Ok(Nil) = websocket.send_text(conn, text)
              websocket.continue(count + 1)
            }
            websocket.Binary(_) | websocket.Custom(Nil) ->
              websocket.continue(count)
          }
        },
        on_close: fn(_count) { Nil },
      )

    // state: ChatRoom, message: Broadcast
    ["chat"] ->
      wisp.websocket(
        request,
        on_init: fn(_conn, selector) {
          let inbox = process.new_subject()
          process.send(chat_inboxes, inbox)
          #(
            ChatRoom(name: "lobby", received: 0),
            process.select(selector, inbox),
          )
        },
        handler: fn(conn, room, message) {
          case message {
            websocket.Custom(Broadcast(text:)) -> {
              let assert Ok(Nil) =
                websocket.send_text(conn, room.name <> ": " <> text)
              websocket.continue(ChatRoom(..room, received: room.received + 1))
            }
            websocket.Text(_) | websocket.Binary(_) -> websocket.continue(room)
          }
        },
        on_close: fn(_room) { Nil },
      )

    _ -> wisp.not_found()
  }
}

pub fn different_state_types_in_one_router_test() {
  let chat_inboxes = process.new_subject()

  let assert Ok(echo_socket) =
    router(simulate.request(http.Get, "/echo"), chat_inboxes)
    |> simulate.websocket
  let echo_socket = simulate.send_text(echo_socket, "hi")
  assert simulate.sent_frames(echo_socket) == [simulate.TextFrame("hi")]

  let assert Ok(chat_socket) =
    router(simulate.request(http.Get, "/chat"), chat_inboxes)
    |> simulate.websocket
  let assert Ok(inbox) = process.receive(chat_inboxes, 0)
  process.send(inbox, Broadcast("hello"))
  let assert Ok(chat_socket) =
    simulate.receive_message(chat_socket, within: 100)
  assert simulate.sent_frames(chat_socket)
    == [simulate.TextFrame("lobby: hello")]
}
