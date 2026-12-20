import gleam/http
import gleam/http/request
import wisp
import wisp/simulate
import wisp/websocket

// `simulate.request` sets the host header to "wisp.example.com".

fn upgrade(request: wisp.Request) -> wisp.Response {
  wisp.websocket(
    request,
    on_init: fn(_conn, selector) { #(Nil, selector) },
    handler: fn(_conn, state, _message) { websocket.continue(state) },
    on_close: fn(_state) { Nil },
  )
}

fn from(origin: String) -> wisp.Request {
  simulate.request(http.Get, "/ws")
  |> request.set_header("origin", origin)
}

fn is_upgraded(response: wisp.Response) -> Bool {
  case response.body {
    wisp.WebSocket(_) -> True
    wisp.Text(_) | wisp.Bytes(_) | wisp.File(..) -> False
  }
}

pub fn default_is_same_origin_test() {
  assert wisp.get_websocket_origins(simulate.request(http.Get, "/ws"))
    == websocket.SameOrigin
}

pub fn set_websocket_origins_test() {
  let request =
    simulate.request(http.Get, "/ws")
    |> wisp.set_websocket_origins(websocket.AnyOrigin)
  assert wisp.get_websocket_origins(request) == websocket.AnyOrigin
}

pub fn missing_origin_is_upgraded_test() {
  assert is_upgraded(upgrade(simulate.request(http.Get, "/ws")))
}

pub fn same_origin_is_upgraded_test() {
  assert is_upgraded(upgrade(from("https://wisp.example.com")))
}

pub fn same_origin_with_default_port_is_upgraded_test() {
  let request =
    from("http://wisp.example.com")
    |> request.set_header("host", "wisp.example.com:80")
  assert is_upgraded(upgrade(request))
}

pub fn same_origin_is_case_insensitive_test() {
  assert is_upgraded(upgrade(from("https://WISP.example.com")))
}

pub fn cross_origin_is_forbidden_test() {
  let response = upgrade(from("https://evil.example"))
  assert response.status == 403
  assert !is_upgraded(response)
}

pub fn null_origin_is_forbidden_test() {
  assert upgrade(from("null")).status == 403
}

pub fn lookalike_origin_is_forbidden_test() {
  assert upgrade(from("https://wisp.example.com.evil.example")).status == 403
}

pub fn subdomain_origin_is_forbidden_test() {
  assert upgrade(from("https://evil.wisp.example.com")).status == 403
}

pub fn different_port_is_forbidden_test() {
  assert upgrade(from("https://wisp.example.com:8443")).status == 403
}

pub fn listed_origin_is_upgraded_test() {
  let request =
    from("https://partner.example")
    |> wisp.set_websocket_origins(
      websocket.SameOriginAnd(["https://partner.example"]),
    )
  assert is_upgraded(upgrade(request))
}

pub fn listed_origins_still_allow_same_origin_test() {
  let request =
    from("https://wisp.example.com")
    |> wisp.set_websocket_origins(
      websocket.SameOriginAnd(["https://partner.example"]),
    )
  assert is_upgraded(upgrade(request))
}

pub fn listed_origin_must_match_scheme_test() {
  let request =
    from("http://partner.example")
    |> wisp.set_websocket_origins(
      websocket.SameOriginAnd(["https://partner.example"]),
    )
  assert upgrade(request).status == 403
}

pub fn unlisted_origin_is_forbidden_test() {
  let request =
    from("https://other.example")
    |> wisp.set_websocket_origins(
      websocket.SameOriginAnd(["https://partner.example"]),
    )
  assert upgrade(request).status == 403
}

pub fn any_origin_allows_cross_origin_test() {
  let request =
    from("https://anywhere.example")
    |> wisp.set_websocket_origins(websocket.AnyOrigin)
  assert is_upgraded(upgrade(request))
}

pub fn any_origin_allows_null_origin_test() {
  let request =
    from("null")
    |> wisp.set_websocket_origins(websocket.AnyOrigin)
  assert is_upgraded(upgrade(request))
}
