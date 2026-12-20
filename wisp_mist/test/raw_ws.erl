%% A minimal WebSocket client over a raw TCP socket, for tests that need to
%% control the handshake headers and frames exactly.
-module(raw_ws).
-export([handshake/3, send_frame/4, send_close/1, recv_text/2, wait_closed/2,
         deflate/1, zeros/1, peak_memory_growth/1, close/1, sleep/1]).

%% Open a TCP connection and send a WebSocket handshake with extra headers.
%% Returns {StatusCode, ResponseHeadText, Socket}.
handshake(Port, Path, Headers) ->
    {ok, S} = gen_tcp:connect("localhost", Port,
                              [binary, {active, false}, {packet, raw}]),
    Extra = [[K, <<": ">>, V, <<"\r\n">>] || {K, V} <- Headers],
    Req = [<<"GET ">>, Path, <<" HTTP/1.1\r\nHost: localhost:">>,
           integer_to_binary(Port),
           <<"\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n"
             "Sec-WebSocket-Version: 13\r\n"
             "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n">>,
           Extra, <<"\r\n">>],
    ok = gen_tcp:send(S, Req),
    Head = recv_head(S, <<>>),
    [StatusLine | _] = binary:split(Head, <<"\r\n">>),
    [_, Code | _] = binary:split(StatusLine, <<" ">>, [global]),
    {binary_to_integer(Code), string:lowercase(Head), S}.

recv_head(S, Acc) ->
    case binary:match(Acc, <<"\r\n\r\n">>) of
        {Pos, 4} -> binary:part(Acc, 0, Pos);
        nomatch ->
            case gen_tcp:recv(S, 0, 2000) of
                {ok, Data} -> recv_head(S, <<Acc/binary, Data/binary>>);
                {error, _} -> Acc
            end
    end.

%% Send one final client frame. The mask key is all zeros, which is valid and
%% leaves the payload bytes unchanged. Rsv1 marks a compressed message.
send_frame(S, Opcode, Payload, Rsv1) ->
    R = case Rsv1 of true -> 1; false -> 0 end,
    Len = byte_size(Payload),
    LenBits = if Len < 126 -> <<1:1, Len:7>>;
                 Len < 65536 -> <<1:1, 126:7, Len:16>>;
                 true -> <<1:1, 127:7, Len:64>>
              end,
    gen_tcp:send(S, [<<1:1, R:1, 0:2, Opcode:4>>, LenBits, <<0:32>>, Payload]).

send_close(S) -> send_frame(S, 8, <<1000:16>>, false).

%% Receive one unfragmented, uncompressed text frame from the server.
recv_text(S, Timeout) ->
    case gen_tcp:recv(S, 2, Timeout) of
        {ok, <<_:4, 1:4, 0:1, Len0:7>>} ->
            Len = case Len0 of
                      126 -> {ok, <<L:16>>} = gen_tcp:recv(S, 2, Timeout), L;
                      127 -> {ok, <<L:64>>} = gen_tcp:recv(S, 8, Timeout), L;
                      _ -> Len0
                  end,
            case Len of
                0 -> {ok, <<>>};
                _ -> gen_tcp:recv(S, Len, Timeout)
            end;
        {ok, Other} -> {error, {unexpected, Other}};
        {error, R} -> {error, R}
    end.

%% True if the server closes the TCP connection (or sends a close frame)
%% within the timeout.
wait_closed(S, Timeout) ->
    case gen_tcp:recv(S, 0, Timeout) of
        {error, closed} -> true;
        {error, timeout} -> false;
        {ok, <<_:4, 8:4, _/binary>>} -> true;
        {ok, _} -> wait_closed(S, Timeout)
    end.

close(S) -> gen_tcp:close(S), nil.

sleep(Ms) -> timer:sleep(Ms), nil.

%% permessage-deflate payload: raw deflate with the trailing 00 00 ff ff
%% removed, as RFC 7692 requires.
deflate(Data) ->
    Z = zlib:open(),
    ok = zlib:deflateInit(Z, best_compression, deflated, -15, 9, default),
    Out = iolist_to_binary(zlib:deflate(Z, Data, sync)),
    zlib:close(Z),
    binary:part(Out, 0, byte_size(Out) - 4).

zeros(N) -> binary:copy(<<0>>, N).

%% Run Fun while sampling total VM memory; return the peak growth in bytes.
peak_memory_growth(Fun) ->
    erlang:garbage_collect(),
    Base = erlang:memory(total),
    Self = self(),
    Sampler = spawn(fun() -> sample(Self, Base) end),
    Fun(),
    Sampler ! stop,
    receive {peak, Peak} -> Peak - Base after 5000 -> -1 end.

sample(Parent, Max) ->
    receive stop -> Parent ! {peak, Max}
    after 1 -> sample(Parent, max(Max, erlang:memory(total)))
    end.
