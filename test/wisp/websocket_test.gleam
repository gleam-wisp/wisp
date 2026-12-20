import gleam/erlang/process.{type Subject}
import gleam/http
import gleam/int
import wisp
import wisp/simulate
import wisp/websocket

// A transport that forwards every outgoing frame to a subject owned by the
// test process, so tests can assert on what the handler sent.
fn recording_transport(frames: Subject(String)) -> websocket.Transport {
  websocket.Transport(
    send_text: fn(text) { Ok(process.send(frames, text)) },
    send_binary: fn(_data) { Ok(process.send(frames, "<binary>")) },
  )
}

fn echo_upgrade() -> websocket.Upgrade {
  websocket.upgrade(
    on_init: fn(_conn, selector) { #(Nil, selector) },
    handler: fn(conn, state, message) {
      case message {
        websocket.Text("bye") -> websocket.stop()
        websocket.Text("boom") -> websocket.stop_abnormal("boom")
        websocket.Text(text) -> {
          let assert Ok(Nil) = websocket.send_text(conn, text)
          websocket.continue(state)
        }
        websocket.Binary(_) | websocket.Custom(_) -> websocket.continue(state)
      }
    },
    on_close: fn(_state) { Nil },
  )
}

pub fn echo_text_test() {
  let frames = process.new_subject()
  let session = websocket.start(echo_upgrade(), recording_transport(frames))

  let assert websocket.Continue(_) = session.on_text("hi")
  let assert Ok("hi") = process.receive(frames, 0)
}

pub fn state_threads_through_custom_messages_test() {
  let frames = process.new_subject()
  let inbox_reply = process.new_subject()

  let upgrade =
    websocket.upgrade(
      on_init: fn(_conn, selector) {
        let inbox = process.new_subject()
        process.send(inbox_reply, inbox)
        #(0, process.select(selector, inbox))
      },
      handler: fn(conn, total, message) {
        case message {
          websocket.Custom(n) -> {
            let total = total + n
            let assert Ok(Nil) = websocket.send_text(conn, int.to_string(total))
            websocket.continue(total)
          }
          websocket.Text(_) | websocket.Binary(_) -> websocket.continue(total)
        }
      },
      on_close: fn(_state) { Nil },
    )

  let session = websocket.start(upgrade, recording_transport(frames))
  let assert Ok(inbox) = process.receive(inbox_reply, 0)
  process.send(inbox, 1)
  process.send(inbox, 2)
  process.send(inbox, 3)

  let session = run_next_message(session)
  let session = run_next_message(session)
  let _session = run_next_message(session)

  let assert Ok("1") = process.receive(frames, 0)
  let assert Ok("3") = process.receive(frames, 0)
  let assert Ok("6") = process.receive(frames, 0)
}

fn run_next_message(session: websocket.Session) -> websocket.Session {
  let assert Ok(run) = process.selector_receive(session.selector, 100)
  let assert websocket.Continue(session) = run()
  session
}

pub fn continue_with_selector_replaces_selector_test() {
  let frames = process.new_subject()
  let subjects = process.new_subject()

  let upgrade =
    websocket.upgrade(
      on_init: fn(_conn, selector) {
        let a = process.new_subject()
        process.send(subjects, a)
        #(Nil, process.select(selector, a))
      },
      handler: fn(_conn, state, message) {
        case message {
          websocket.Text("swap") -> {
            let b = process.new_subject()
            process.send(subjects, b)
            websocket.continue_with_selector(
              state,
              process.new_selector() |> process.select(b),
            )
          }
          websocket.Text(_) | websocket.Binary(_) | websocket.Custom(_) ->
            websocket.continue(state)
        }
      },
      on_close: fn(_state) { Nil },
    )

  let session = websocket.start(upgrade, recording_transport(frames))
  let assert Ok(a) = process.receive(subjects, 0)
  let assert websocket.Continue(session) = session.on_text("swap")
  let assert Ok(b) = process.receive(subjects, 0)

  process.send(a, "old")
  let assert Error(Nil) = process.selector_receive(session.selector, 50)

  process.send(b, "new")
  let assert Ok(_run) = process.selector_receive(session.selector, 50)
}

pub fn stop_test() {
  let frames = process.new_subject()
  let session = websocket.start(echo_upgrade(), recording_transport(frames))

  let assert websocket.Stop = session.on_text("bye")
}

pub fn stop_abnormal_test() {
  let frames = process.new_subject()
  let session = websocket.start(echo_upgrade(), recording_transport(frames))

  let assert websocket.StopAbnormal("boom") = session.on_text("boom")
}

pub fn on_close_gets_last_continued_state_test() {
  let frames = process.new_subject()
  let closed = process.new_subject()

  let upgrade =
    websocket.upgrade(
      on_init: fn(_conn, selector) { #(0, selector) },
      handler: fn(_conn, count, _message) { websocket.continue(count + 1) },
      on_close: fn(count) { process.send(closed, count) },
    )

  let session = websocket.start(upgrade, recording_transport(frames))
  let assert websocket.Continue(session) = session.on_text("one")
  let assert websocket.Continue(session) = session.on_binary(<<"two">>)
  session.on_close()

  let assert Ok(2) = process.receive(closed, 0)
}

pub fn body_is_websocket_test() {
  let response =
    wisp.websocket(
      simulate.request(http.Get, "/ws"),
      on_init: fn(_conn, selector) { #(Nil, selector) },
      handler: fn(_conn, state, _message) { websocket.continue(state) },
      on_close: fn(_state) { Nil },
    )

  let assert wisp.WebSocket(_) = response.body
}

// `wisp.log_request` logs this status, so it should say what happens.
pub fn upgrade_status_is_101_test() {
  let response =
    wisp.websocket(
      simulate.request(http.Get, "/ws"),
      on_init: fn(_conn, selector) { #(Nil, selector) },
      handler: fn(_conn, state, _message) { websocket.continue(state) },
      on_close: fn(_state) { Nil },
    )

  assert response.status == 101
}
