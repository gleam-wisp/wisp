import ewe
import exception
import gleam/http/request.{type Request}
import gleam/http/response.{type Response}
import gleam/list
import gleam/option
import gleam/result
import gleam/string
import wisp.{type Request as WispRequest, type Response as WispResponse}
import wisp/internal
import wisp/websocket

type EweRequest =
  Request(ewe.Connection)

type EweResponse =
  Response(ewe.Body)

// Wisp enforces its own body size limits as it reads, so the limit given to
// ewe only needs to be larger than any limit Wisp could be configured with.
const ewe_body_limit = 1_099_511_627_776

/// Convert a Wisp request handler into a function that can be run with the Ewe
/// web server.
///
/// # Examples
///
/// ```gleam
/// pub fn main() {
///   let secret_key_base = "..."
///   let assert Ok(_) =
///     handle_request
///     |> wisp_ewe.handler(secret_key_base)
///     |> ewe.new
///     |> ewe.listening(on: 8000)
///     |> ewe.start
/// 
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
  handler: fn(WispRequest) -> WispResponse,
  secret_key_base: String,
) -> fn(EweRequest) -> EweResponse {
  fn(req) {
    let conn = internal.make_connection(ewe_body_reader(req), secret_key_base)
    let wisp_req = request.set_body(req, conn)

    use <- exception.defer(fn() {
      let assert Ok(_) = wisp.delete_temporary_files(wisp_req)
    })

    handler(wisp_req)
    |> ewe_response(req, _)
  }
}

fn ewe_body_reader(req: EweRequest) -> internal.Reader {
  fn(size) {
    ewe.read_body_chunk(req, max_chunk_bytes: size, limit: ewe_body_limit)
    |> result.replace_error(Nil)
    |> result.map(fn(event) {
      case event {
        ewe.Chunk(data:, request: next) ->
          internal.Chunk(data, ewe_body_reader(next))
        ewe.Done(_) -> internal.ReadingFinished
      }
    })
  }
}

fn ewe_response(req: EweRequest, resp: WispResponse) -> EweResponse {
  case resp.body {
    wisp.Text(text) -> response.set_body(resp, ewe.Text(text))
    wisp.Bytes(bytes) -> response.set_body(resp, ewe.Bytes(bytes))
    wisp.File(path:, offset:, limit:) ->
      ewe_send_file(req, resp, path, offset, limit)
    wisp.WebSocket(upgrade) -> ewe_websocket(req, resp, upgrade)
  }
}

fn ewe_send_file(
  req: EweRequest,
  resp: WispResponse,
  path: String,
  offset: Int,
  limit: option.Option(Int),
) -> EweResponse {
  case ewe.file(req.body, path, offset: option.Some(offset), limit:) {
    Ok(file) -> response.set_body(resp, file)
    Error(error) -> {
      string.inspect(error)
      |> wisp.log_error()

      response.new(500) |> response.set_body(ewe.Empty)
    }
  }
}

fn ewe_websocket(
  req: EweRequest,
  resp: WispResponse,
  upgrade: websocket.Upgrade,
) -> EweResponse {
  let upgraded =
    ewe.websocket(
      req,
      on_init: fn(connection, _selector) {
        let session = websocket.start(upgrade, ewe_transport(connection))
        #(session, session.selector)
      },
      handler: fn(_connection, session, message) {
        let step = case message {
          ewe.TextFrame(text) -> session.on_text(text)
          ewe.BinaryFrame(data) -> session.on_binary(data)
          ewe.UserMessage(run) -> run()
        }
        case step {
          // Always continue with the new session's selector: the previous
          // one would run messages against the previous state.
          websocket.Continue(session) ->
            ewe.continue_with_selector(session, session.selector)
          websocket.Stop -> ewe.stop()
          websocket.StopAbnormal(reason:) -> ewe.stop_abnormal(reason)
        }
      },
      // ewe calls this once, with the last session the handler continued
      // with, however the connection ends.
      on_close: fn(session) { session.on_close() },
    )

  // Keep any headers set by the application or its middleware, such as
  // cookies, on the upgrade response. The handshake headers belong to the web
  // server: replacing them would make browsers refuse the upgrade.
  resp.headers
  |> list.filter(fn(header) { !is_handshake_header(header.0) })
  |> list.fold(upgraded, fn(upgraded, header) {
    response.set_header(upgraded, header.0, header.1)
  })
}

fn ewe_transport(connection: ewe.WebsocketConnection) -> websocket.Transport {
  websocket.Transport(
    send_text: fn(text) {
      ewe.send_text_frame(connection, text)
      |> result.map_error(ewe_send_error)
    },
    send_binary: fn(data) {
      ewe.send_binary_frame(connection, data)
      |> result.map_error(ewe_send_error)
    },
  )
}

fn ewe_send_error(error: ewe.SendError) -> websocket.SendError {
  case error {
    ewe.ConnectionClosed -> websocket.ConnectionClosed
    ewe.StreamReset | ewe.SendTimedOut | ewe.SocketError(_) ->
      websocket.SendFailed(ewe.send_error_to_string(error))
  }
}

fn is_handshake_header(name: String) -> Bool {
  case name {
    "connection" | "upgrade" | "content-length" -> True
    "sec-websocket-" <> _ -> True
    _ -> False
  }
}
