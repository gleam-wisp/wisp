import gleam/erlang/process.{type Subject}
import gleam/list
import gleam/result
import wisp.{type Request, type Response}
import wisp/websocket
import working_with_websockets/app/chat_room
import working_with_websockets/app/web

pub fn handle_request(
  req: Request,
  room: Subject(chat_room.Message),
) -> Response {
  // Middleware runs before the connection is upgraded to a WebSocket, so it
  // could check sessions or authentication here too.
  use req <- web.middleware(req)

  case wisp.path_segments(req) {
    ["echo"] -> echo_socket(req)
    ["chat"] -> chat_socket(req, room)
    _ -> wisp.not_found()
  }
}

// Each WebSocket endpoint chooses its own state and message types. The echo
// endpoint has no state and receives no messages from the rest of the
// application, so it uses `Nil` for both.
fn echo_socket(req: Request) -> Response {
  wisp.websocket(
    req,
    on_init: fn(_connection, selector) { #(Nil, selector) },
    handler: fn(connection, state, message) {
      case message {
        websocket.Text(text) -> {
          let _ = websocket.send_text(connection, text)
          websocket.continue(state)
        }
        websocket.Binary(_) | websocket.Custom(Nil) -> websocket.continue(state)
      }
    },
    on_close: fn(_state) { Nil },
  )
}

// The state of a chat connection: who is chatting, and the subject the chat
// room sends them lines of chat on.
type Member {
  Member(name: String, inbox: Subject(String))
}

// The chat endpoint has a `Member` as its state, and receives `String` lines
// of chat from the chat room.
fn chat_socket(req: Request, room: Subject(chat_room.Message)) -> Response {
  let name =
    wisp.get_query(req)
    |> list.key_find("name")
    |> result.unwrap("anonymous")

  wisp.websocket(
    req,
    on_init: fn(_connection, selector) {
      // Join the room, and add the subject the room sends chat on to the
      // selector so the handler receives it as `websocket.Custom` messages.
      let inbox = process.new_subject()
      process.send(room, chat_room.Join(inbox))
      #(Member(name:, inbox:), process.select(selector, inbox))
    },
    handler: fn(connection, member, message) {
      case message {
        // A line from this client is sent to everyone in the room.
        websocket.Text(text) -> {
          process.send(room, chat_room.Broadcast(member.name <> ": " <> text))
          websocket.continue(member)
        }
        // A line from the room is sent to this client.
        websocket.Custom(line) -> {
          let _ = websocket.send_text(connection, line)
          websocket.continue(member)
        }
        websocket.Binary(_) -> websocket.continue(member)
      }
    },
    on_close: fn(member) { process.send(room, chat_room.Leave(member.inbox)) },
  )
}
