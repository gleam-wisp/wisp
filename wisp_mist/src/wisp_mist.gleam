import exception
import gleam/bytes_tree
import gleam/http/request.{type Request as HttpRequest}
import gleam/http/response.{type Response as HttpResponse}
import gleam/list
import gleam/option
import gleam/result
import gleam/string
import glisten/socket
import mist
import wisp
import wisp/internal
import wisp/websocket

//
// Running the server
//

/// Convert a Wisp request handler into a function that can be run with the Mist
/// web server.
///
/// # Examples
///
/// ```gleam
/// pub fn main() {
///   let secret_key_base = "..."
///   let assert Ok(_) =
///     handle_request
///     |> wisp_mist.handler(secret_key_base)
///     |> mist.new
///     |> mist.port(8000)
///     |> mist.start
///   process.sleep_forever()
/// }
/// ```
///
/// The secret key base is used for signing and encryption. To be able to
/// verify and decrypt messages you will need to use the same key each time
/// your program is run. Keep this value secret! Malicious people with this
/// value will likely be able to hack your application.
///
pub fn handler(
  handler: fn(wisp.Request) -> wisp.Response,
  secret_key_base: String,
) -> fn(HttpRequest(mist.Connection)) -> HttpResponse(mist.ResponseData) {
  fn(request: HttpRequest(_)) {
    let connection =
      internal.make_connection(mist_body_reader(request), secret_key_base)
    let wisp_request = request.set_body(request, connection)

    use <- exception.defer(fn() {
      let assert Ok(_) = wisp.delete_temporary_files(wisp_request)
    })

    wisp_request
    |> handler
    |> mist_response(request, _)
  }
}

fn mist_body_reader(request: HttpRequest(mist.Connection)) -> internal.Reader {
  case mist.stream(request) {
    Error(_) -> fn(_) { Ok(internal.ReadingFinished) }
    Ok(stream) -> fn(size) { wrap_mist_chunk(stream(size)) }
  }
}

fn wrap_mist_chunk(
  chunk: Result(mist.Chunk, mist.ReadError),
) -> Result(internal.Read, Nil) {
  chunk
  |> result.replace_error(Nil)
  |> result.map(fn(chunk) {
    case chunk {
      mist.Done -> internal.ReadingFinished
      mist.Chunk(data, consume) ->
        internal.Chunk(data, fn(size) { wrap_mist_chunk(consume(size)) })
    }
  })
}

fn mist_response(
  request: HttpRequest(mist.Connection),
  response: wisp.Response,
) -> HttpResponse(mist.ResponseData) {
  case response.body {
    wisp.Text(text) ->
      response.set_body(response, mist.Bytes(bytes_tree.from_string(text)))
    wisp.Bytes(bytes) -> response.set_body(response, mist.Bytes(bytes))
    wisp.File(path:, offset:, limit:) ->
      mist_send_file(response, path, offset, limit)
    wisp.WebSocket(upgrade) -> mist_websocket(request, response, upgrade)
  }
}

fn mist_send_file(
  response: HttpResponse(wisp.Body),
  path: String,
  offset: Int,
  limit: option.Option(Int),
) -> HttpResponse(mist.ResponseData) {
  case mist.send_file(path, offset:, limit:) {
    Ok(body) -> response.set_body(response, body)
    Error(error) -> {
      wisp.log_error(string.inspect(error))

      response.new(500)
      |> response.set_body(mist.Bytes(bytes_tree.new()))
    }
  }
}

fn mist_websocket(
  request: HttpRequest(mist.Connection),
  response: wisp.Response,
  upgrade: websocket.Upgrade,
) -> HttpResponse(mist.ResponseData) {
  let upgraded =
    mist.websocket(
      request:,
      on_init: fn(connection) {
        let session = websocket.start(upgrade, mist_transport(connection))
        #(session, option.Some(session.selector))
      },
      handler: fn(session: websocket.Session, message, _connection) {
        let step = case message {
          mist.Text(text) -> session.on_text(text)
          mist.Binary(data) -> session.on_binary(data)
          mist.Custom(run) -> run()
          // The client or the server is going away. mist calls `on_close`
          // after the handler stops.
          mist.Closed | mist.Shutdown -> websocket.Stop
        }
        case step {
          // Always continue with the new session's selector: the previous
          // one would run messages against the previous state.
          websocket.Continue(session) ->
            mist.continue(session)
            |> mist.with_selector(session.selector)
          websocket.Stop -> mist.stop()
          websocket.StopAbnormal(reason:) -> mist.stop_abnormal(reason)
        }
      },
      // mist calls this once, with the last session the handler continued
      // with, however the connection ends.
      on_close: fn(session) { session.on_close() },
    )

  // Keep any headers set by the application or its middleware, such as
  // cookies, on the upgrade response. The handshake headers belong to the web
  // server: replacing them would make browsers refuse the upgrade.
  response.headers
  |> list.filter(fn(header) { !is_handshake_header(header.0) })
  |> list.fold(upgraded, fn(upgraded, header) {
    response.set_header(upgraded, header.0, header.1)
  })
}

fn mist_transport(connection: mist.WebsocketConnection) -> websocket.Transport {
  websocket.Transport(
    send_text: fn(text) {
      mist.send_text_frame(connection, text)
      |> result.map_error(mist_send_error)
    },
    send_binary: fn(data) {
      mist.send_binary_frame(connection, data)
      |> result.map_error(mist_send_error)
    },
  )
}

fn mist_send_error(reason: socket.SocketReason) -> websocket.SendError {
  case reason {
    socket.Closed -> websocket.ConnectionClosed
    _ -> websocket.SendFailed(string.inspect(reason))
  }
}

fn is_handshake_header(name: String) -> Bool {
  case name {
    "connection" | "upgrade" | "content-length" -> True
    "sec-websocket-" <> _ -> True
    _ -> False
  }
}
