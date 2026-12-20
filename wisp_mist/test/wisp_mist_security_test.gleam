// Security tests against a real server, using a raw socket client so the
// handshake headers and frames can be controlled exactly.
import gleam/bit_array
import gleam/erlang/process.{type Subject}
import gleam/int
import gleam/string
import mist
import wisp
import wisp/websocket
import wisp_mist

// mist 6 does not report the port it was assigned, so each test uses its own
// fixed port.
fn start(port: Int, handler: fn(wisp.Request) -> wisp.Response) -> Int {
  let assert Ok(_) =
    wisp_mist.handler(handler, wisp.random_string(64))
    |> mist.new
    |> mist.port(port)
    |> mist.start
  port
}

type Socket

@external(erlang, "raw_ws", "handshake")
fn handshake(
  port: Int,
  path: String,
  headers: List(#(String, String)),
) -> #(Int, String, Socket)

@external(erlang, "raw_ws", "send_frame")
fn send_frame(socket: Socket, opcode: Int, payload: BitArray, rsv1: Bool) -> a

@external(erlang, "raw_ws", "recv_text")
fn recv_text(socket: Socket, timeout: Int) -> Result(BitArray, b)

@external(erlang, "raw_ws", "close")
fn close(socket: Socket) -> Nil

type Probes {
  Probes(
    got: Subject(Int),
    conns: Subject(websocket.Connection),
    closed: Subject(Nil),
  )
}

fn new_probes() -> Probes {
  Probes(
    got: process.new_subject(),
    conns: process.new_subject(),
    closed: process.new_subject(),
  )
}

// An echo endpoint reporting the size of each text message to `got`. The
// `/ws-header` path also sets a `connection` header on the response.
fn router(probes: Probes) -> fn(wisp.Request) -> wisp.Response {
  fn(request) {
    let socket =
      wisp.websocket(
        request,
        on_init: fn(conn, selector) {
          process.send(probes.conns, conn)
          #(Nil, selector)
        },
        handler: fn(conn, state, message) {
          case message {
            websocket.Text(text) -> {
              let size = bit_array.byte_size(<<text:utf8>>)
              process.send(probes.got, size)
              let _ = case size < 1000 {
                True -> websocket.send_text(conn, text)
                False -> Ok(Nil)
              }
              websocket.continue(state)
            }
            websocket.Binary(_) | websocket.Custom(_) ->
              websocket.continue(state)
          }
        },
        on_close: fn(_state) { process.send(probes.closed, Nil) },
      )
    case wisp.path_segments(request) {
      ["ws-header"] -> wisp.set_header(socket, "connection", "close")
      _ -> socket
    }
  }
}

pub fn cross_origin_upgrade_is_forbidden_test() {
  let port = start(8105, router(new_probes()))
  let #(status, _, socket) =
    handshake(port, "/ws", [
      #("origin", "https://evil.example"),
      #("cookie", "session=stolen"),
    ])
  close(socket)
  assert status == 403
}

pub fn same_origin_upgrade_is_accepted_test() {
  let port = start(8106, router(new_probes()))
  let origin = "http://localhost:" <> int.to_string(port)
  let #(status, _, socket) = handshake(port, "/ws", [#("origin", origin)])
  close(socket)
  assert status == 101
}

// Browsers refuse a 101 response without `connection: upgrade`, so headers
// set by the application must not replace it.
pub fn app_headers_do_not_break_handshake_test() {
  let port = start(8107, router(new_probes()))
  let #(status, head, socket) = handshake(port, "/ws-header", [])
  assert status == 101
  assert string.contains(head, "connection: upgrade")
  assert !string.contains(head, "connection: close")
  send_frame(socket, 1, <<"hi">>, False)
  let echoed = recv_text(socket, 1000)
  close(socket)
  assert echoed == Ok(<<"hi">>)
}

pub fn send_after_disconnect_reports_connection_closed_test() {
  let probes = new_probes()
  let port = start(8108, router(probes))
  let #(status, _, socket) = handshake(port, "/ws", [])
  assert status == 101
  let assert Ok(conn) = process.receive(probes.conns, 1000)
  close(socket)
  let assert Ok(Nil) = process.receive(probes.closed, 1000)
  process.sleep(100)
  assert websocket.send_text(conn, "anyone there?")
    == Error(websocket.ConnectionClosed)
}
