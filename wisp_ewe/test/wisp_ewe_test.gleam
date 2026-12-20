import ewe
import gleam/http
import gleam/http/request
import gleam/httpc
import gleam/int
import gleam/otp/actor
import gleeunit
import wisp
import wisp_ewe

pub fn main() -> Nil {
  gleeunit.main()
}

/// Start a server for the handler on a free port, returning the port.
pub fn start(handler: fn(wisp.Request) -> wisp.Response) -> Int {
  let assert Ok(actor.Started(data: ewe.TcpSocketAddress(port:, ..), ..)) =
    wisp_ewe.handler(handler, wisp.random_string(64))
    |> ewe.new
    |> ewe.quiet
    |> ewe.listening_random
    |> ewe.start
  port
}

pub fn url(port: Int, path: String) -> String {
  "http://localhost:" <> int.to_string(port) <> path
}

pub fn handler_test() {
  let port =
    start(fn(_req) {
      wisp.ok()
      |> wisp.string_body("Hello, world!")
    })

  let assert Ok(req) = request.to(url(port, "/"))
  let assert Ok(resp) = httpc.send(req)

  assert resp.status == 200
  assert resp.body == "Hello, world!"
}

pub fn post_body_test() {
  let port =
    start(fn(req) {
      use body <- wisp.require_string_body(req)
      wisp.ok()
      |> wisp.string_body(body)
    })

  let assert Ok(req) = request.to(url(port, "/"))
  let req =
    req
    |> request.set_method(http.Post)
    |> request.set_body("hello")
  let assert Ok(resp) = httpc.send(req)

  assert resp.status == 200
  assert resp.body == "hello"
}

pub fn file_test() {
  let port =
    start(fn(_req) {
      wisp.ok()
      |> wisp.file_download(named: "fixture.txt", from: "test/fixture.txt")
    })

  let assert Ok(req) = request.to(url(port, "/"))
  let assert Ok(resp) = httpc.send(req)

  assert resp.status == 200
  assert resp.body == "Hello from a file\n"
}
