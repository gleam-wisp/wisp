//// Types and functions for working with WebSocket connections.
////
//// Create a WebSocket response with `wisp.websocket`, and use the functions in
//// this module inside its callbacks to send frames and decide what happens
//// next.
////
//// Each call to `wisp.websocket` chooses its own state and message types, so
//// different endpoints in the same application can use completely different
//// types.

import gleam/erlang/process.{type Selector}
import gleam/option.{type Option, None, Some}

// NOTE: this module must not import `wisp`, as `wisp` imports this module to
// define the `WebSocket` variant of its `Body` type.

//
// Public API
//

/// An open WebSocket connection, used to send frames to the client.
///
pub opaque type Connection {
  Connection(transport: Transport)
}

/// A message received by a WebSocket handler.
///
pub type Message(message) {
  /// A text frame sent by the client.
  Text(String)
  /// A binary frame sent by the client.
  Binary(BitArray)
  /// A message sent by your application to one of the subjects in the
  /// handler's selector.
  Custom(message)
}

/// What a WebSocket handler does once it has handled a message.
///
/// Create one with `continue`, `continue_with_selector`, `stop`, or
/// `stop_abnormal`.
///
pub opaque type Next(state, message) {
  NextContinue(state: state, selector: Option(Selector(message)))
  NextStop
  NextStopAbnormal(reason: String)
}

/// Which web pages may open a WebSocket to an endpoint.
///
/// Browsers send the `origin` header with every WebSocket handshake, but they
/// apply no CORS rules to WebSockets, and they include the user's cookies. If
/// any page could connect then a malicious site could open a WebSocket as a
/// logged-in user. This is known as cross-site WebSocket hijacking.
///
/// Set this for a request with `wisp.set_websocket_origins`. The default is
/// `SameOrigin`.
///
/// Handshakes without an `origin` header come from clients that are not web
/// browsers, and are always accepted. Handshakes from origins that are not
/// allowed are refused by `wisp.websocket` with status 403: Forbidden.
///
pub type AllowedOrigins {
  /// Only pages served by this application: the origin's host and port must
  /// match the request's `host` header.
  SameOrigin
  /// Pages served by this application, and pages from these origins. Each
  /// origin is a scheme, host, and optional port, such as
  /// `"https://app.example.com"`, and must match exactly.
  SameOriginAnd(List(String))
  /// Pages on any site. Only use this for endpoints that do not rely on
  /// cookies or other ambient credentials to authenticate the client.
  AnyOrigin
}

/// The reason a frame could not be sent to the client.
///
pub type SendError {
  /// The client has gone away.
  ConnectionClosed
  /// The frame could not be sent for some other reason, described by the
  /// web server.
  SendFailed(reason: String)
}

/// Send a text frame to the client.
///
pub fn send_text(
  connection: Connection,
  text: String,
) -> Result(Nil, SendError) {
  connection.transport.send_text(text)
}

/// Send a binary frame to the client.
///
pub fn send_binary(
  connection: Connection,
  data: BitArray,
) -> Result(Nil, SendError) {
  connection.transport.send_binary(data)
}

/// Carry on handling messages with the given state, using the same selector.
///
pub fn continue(state: state) -> Next(state, message) {
  NextContinue(state:, selector: None)
}

/// Carry on handling messages with the given state, using the given selector
/// from now on in place of the previous one.
///
pub fn continue_with_selector(
  state: state,
  selector: Selector(message),
) -> Next(state, message) {
  NextContinue(state:, selector: Some(selector))
}

/// Close the connection. The `on_close` callback is then called with the last
/// state the handler continued with.
///
pub fn stop() -> Next(state, message) {
  NextStop
}

/// Close the connection, exiting its process abnormally with the given
/// reason.
///
pub fn stop_abnormal(reason: String) -> Next(state, message) {
  NextStopAbnormal(reason:)
}

//
// Adapter API
//
// Web server adapters (such as `wisp_mist` and `wisp_ewe`) and `wisp/simulate`
// use these to run a WebSocket. Application code does not need them.
//
// The user's `state` and `message` types do not appear in any of these types:
// they are captured inside closures instead. This lets the `Body` type hold a
// WebSocket without a type parameter and without any unsafe casting.
//

/// A WebSocket upgrade, as stored in the body of a response created with
/// `wisp.websocket`.
///
pub opaque type Upgrade {
  Upgrade(start: fn(Transport) -> Session)
}

/// The functions a web server adapter provides to send frames.
///
@internal
pub type Transport {
  Transport(
    send_text: fn(String) -> Result(Nil, SendError),
    send_binary: fn(BitArray) -> Result(Nil, SendError),
  )
}

/// A running WebSocket, with the user's current state captured inside its
/// callbacks.
///
/// Every message the selector receives is a function that runs the handler
/// against the state this session was built with.
///
@internal
pub type Session {
  Session(
    selector: Selector(fn() -> Step),
    on_text: fn(String) -> Step,
    on_binary: fn(BitArray) -> Step,
    on_close: fn() -> Nil,
  )
}

/// What an adapter should do after the handler has run.
///
/// Adapters must always continue with the selector of the new session, as the
/// previous session's selector holds the previous state.
///
@internal
pub type Step {
  Continue(Session)
  Stop
  StopAbnormal(reason: String)
}

/// Capture the user's callbacks in an `Upgrade`. Use `wisp.websocket` instead.
///
@internal
pub fn upgrade(
  on_init on_init: fn(Connection, Selector(message)) ->
    #(state, Selector(message)),
  handler handler: fn(Connection, state, Message(message)) ->
    Next(state, message),
  on_close on_close: fn(state) -> Nil,
) -> Upgrade {
  use transport <- Upgrade
  let connection = Connection(transport:)
  let #(state, selector) = on_init(connection, process.new_selector())
  session(connection, state, selector, handler, on_close)
}

/// Start a WebSocket, running the user's `on_init` callback.
///
@internal
pub fn start(upgrade: Upgrade, transport: Transport) -> Session {
  upgrade.start(transport)
}

fn session(
  connection: Connection,
  state: state,
  selector: Selector(message),
  handler: fn(Connection, state, Message(message)) -> Next(state, message),
  on_close: fn(state) -> Nil,
) -> Session {
  let step = fn(message) {
    case handler(connection, state, message) {
      NextContinue(state:, selector: None) ->
        Continue(session(connection, state, selector, handler, on_close))
      NextContinue(state:, selector: Some(selector)) ->
        Continue(session(connection, state, selector, handler, on_close))
      NextStop -> Stop
      NextStopAbnormal(reason:) -> StopAbnormal(reason:)
    }
  }

  Session(
    // The user's selector is mapped afresh for every session rather than
    // mapping the previous session's selector. This way mappings never stack
    // up, and a message is turned into a function by whichever selector is
    // current when it is received, so it always runs with the latest state.
    selector: process.map_selector(selector, fn(message) {
      fn() { step(Custom(message)) }
    }),
    on_text: fn(text) { step(Text(text)) },
    on_binary: fn(data) { step(Binary(data)) },
    on_close: fn() { on_close(state) },
  )
}
