import gleam/erlang/process.{type Subject}
import gleam/http/request
import gleam/httpc
import gleam/int
import gleam/otp/actor
import mist
import stratus
import wisp
import wisp/websocket
import wisp_mist

// Start a server for the handler on the given port. mist 6 does not report
// the port it was assigned, so each test uses its own fixed port.
fn start(port: Int, handler: fn(wisp.Request) -> wisp.Response) -> Int {
  let assert Ok(_) =
    wisp_mist.handler(handler, wisp.random_string(64))
    |> mist.new
    |> mist.port(port)
    |> mist.start
  port
}

fn url(port: Int, path: String) -> String {
  "http://localhost:" <> int.to_string(port) <> path
}

// What a test asks the WebSocket client to do.
type ClientCommand {
  SendText(String)
  CloseConnection
}

// Connect a stratus client to the path, forwarding each text frame it
// receives to the returned subject. Returns a function to command the client.
fn connect(
  port: Int,
  path: String,
) -> #(fn(ClientCommand) -> Nil, Subject(String)) {
  let received = process.new_subject()
  let assert Ok(req) =
    request.to("http://localhost:" <> int.to_string(port) <> path)

  let assert Ok(actor.Started(data: client, ..)) =
    stratus.new(request: req, state: Nil)
    |> stratus.on_message(fn(state, message, conn) {
      case message {
        stratus.Text(text) -> {
          process.send(received, text)
          stratus.continue(state)
        }
        stratus.User(SendText(text)) -> {
          let assert Ok(Nil) = stratus.send_text_message(conn, text)
          stratus.continue(state)
        }
        stratus.User(CloseConnection) -> {
          let _ = stratus.close(conn, because: stratus.Normal(<<>>))
          stratus.stop()
        }
        stratus.Binary(_) -> stratus.continue(state)
      }
    })
    |> stratus.start

  let command = fn(command) {
    process.send(client, stratus.to_user_message(command))
  }
  #(command, received)
}

// An echo endpoint that counts the frames it echoes, reporting the count to
// `closed` when it closes. Any other path responds with "home".
fn router(closed: Subject(Int)) -> fn(wisp.Request) -> wisp.Response {
  fn(request) {
    case wisp.path_segments(request) {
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
          on_close: fn(count) { process.send(closed, count) },
        )
      _ -> wisp.ok() |> wisp.string_body("home")
    }
  }
}

pub fn echo_test() {
  let port = start(8101, router(process.new_subject()))
  let #(command, received) = connect(port, "/echo")

  command(SendText("hi"))

  let assert Ok("hi") = process.receive(received, 1000)
}

pub fn server_push_test() {
  let inboxes = process.new_subject()
  let port =
    start(8102, fn(request) {
      wisp.websocket(
        request,
        on_init: fn(_conn, selector) {
          let inbox = process.new_subject()
          process.send(inboxes, inbox)
          #(Nil, process.select(selector, inbox))
        },
        handler: fn(conn, state, message) {
          case message {
            websocket.Custom(text) -> {
              let assert Ok(Nil) = websocket.send_text(conn, text)
              websocket.continue(state)
            }
            websocket.Text(_) | websocket.Binary(_) -> websocket.continue(state)
          }
        },
        on_close: fn(_state) { Nil },
      )
    })
  let #(_command, received) = connect(port, "/push")

  let assert Ok(inbox) = process.receive(inboxes, 1000)
  process.send(inbox, "pushed")

  let assert Ok("pushed") = process.receive(received, 1000)
}

pub fn client_disconnect_runs_on_close_once_test() {
  let closed = process.new_subject()
  let port = start(8103, router(closed))
  let #(command, received) = connect(port, "/echo")

  command(SendText("one"))
  command(SendText("two"))
  let assert Ok("one") = process.receive(received, 1000)
  let assert Ok("two") = process.receive(received, 1000)
  command(CloseConnection)

  let assert Ok(2) = process.receive(closed, 1000)
  let assert Error(Nil) = process.receive(closed, 200)
}

pub fn non_upgrade_request_test() {
  let port = start(8104, router(process.new_subject()))

  let assert Ok(req) = request.to(url(port, "/echo"))
  let assert Ok(resp) = httpc.send(req)
  assert resp.status == 400

  let assert Ok(req) = request.to(url(port, "/"))
  let assert Ok(resp) = httpc.send(req)
  assert resp.status == 200
  assert resp.body == "home"
}
