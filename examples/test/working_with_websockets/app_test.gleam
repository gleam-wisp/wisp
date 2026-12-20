import gleam/http
import wisp/simulate
import working_with_websockets/app/chat_room
import working_with_websockets/app/router

pub fn echo_test() {
  let assert Ok(room) = chat_room.start()
  let assert Ok(socket) =
    simulate.request(http.Get, "/echo")
    |> router.handle_request(room)
    |> simulate.websocket

  let socket = simulate.send_text(socket, "hi")

  assert simulate.sent_frames(socket) == [simulate.TextFrame("hi")]
}

pub fn chat_broadcast_test() {
  let assert Ok(room) = chat_room.start()
  let assert Ok(ana) =
    simulate.request(http.Get, "/chat?name=ana")
    |> router.handle_request(room)
    |> simulate.websocket
  let assert Ok(bo) =
    simulate.request(http.Get, "/chat?name=bo")
    |> router.handle_request(room)
    |> simulate.websocket

  let _ana = simulate.send_text(ana, "hello")

  // The room sends the message to every member, including the sender.
  let assert Ok(bo) = simulate.receive_message(bo, within: 1000)
  assert simulate.sent_frames(bo) == [simulate.TextFrame("ana: hello")]
}

pub fn chat_name_defaults_to_anonymous_test() {
  let assert Ok(room) = chat_room.start()
  let assert Ok(socket) =
    simulate.request(http.Get, "/chat")
    |> router.handle_request(room)
    |> simulate.websocket

  let socket = simulate.send_text(socket, "hi")

  let assert Ok(socket) = simulate.receive_message(socket, within: 1000)
  assert simulate.sent_frames(socket) == [simulate.TextFrame("anonymous: hi")]
}
