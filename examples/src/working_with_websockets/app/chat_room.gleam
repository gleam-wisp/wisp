import gleam/erlang/process.{type Subject}
import gleam/list
import gleam/otp/actor
import gleam/result

// The chat room is a process that keeps track of who is connected, and sends
// every line of chat to all of them.
//
// Each member is represented by a subject that the member's WebSocket
// receives lines of chat on.

pub type Message {
  Join(member: Subject(String))
  Leave(member: Subject(String))
  Broadcast(line: String)
}

pub fn start() -> Result(Subject(Message), actor.StartError) {
  actor.new([])
  |> actor.on_message(handle_message)
  |> actor.start
  |> result.map(fn(started) { started.data })
}

fn handle_message(
  members: List(Subject(String)),
  message: Message,
) -> actor.Next(List(Subject(String)), Message) {
  case message {
    Join(member:) -> actor.continue([member, ..members])
    Leave(member:) ->
      actor.continue(list.filter(members, fn(m) { m != member }))
    Broadcast(line:) -> {
      list.each(members, process.send(_, line))
      actor.continue(members)
    }
  }
}
