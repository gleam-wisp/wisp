import gleam/erlang/process
import mist
import wisp
import wisp_mist
import working_with_websockets/app/chat_room
import working_with_websockets/app/router

pub fn main() {
  wisp.configure_logger()
  let secret_key_base = wisp.random_string(64)

  // The chat room is started once and shared by every chat connection.
  let assert Ok(room) = chat_room.start()

  let assert Ok(_) =
    wisp_mist.handler(router.handle_request(_, room), secret_key_base)
    |> mist.new
    |> mist.port(8000)
    |> mist.start

  process.sleep_forever()
}
