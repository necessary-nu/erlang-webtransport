-module(webtransport_session_h3_flow_tests).

-include_lib("eunit/include/eunit.hrl").

%% Handler callbacks used by the test session.
-export([init/3, handle_stream/4, handle_datagram/2, terminate/2]).

init(_Session, _Request, #{parent := Parent}) ->
    {ok, #{parent => Parent}}.

handle_stream(StreamId, _Type, Data, #{parent := Parent} = State) ->
    Parent ! {received_stream, StreamId, Data},
    {ok, State}.

handle_datagram(_Data, State) ->
    {ok, State}.

terminate(_Reason, _State) ->
    ok.

start_fake_quic(Parent) ->
    spawn_link(fun() -> fake_quic_loop(Parent) end).

fake_quic_loop(Parent) ->
    receive
        stop ->
            ok;
        {'$gen_call', From, {send_data, StreamId, Data, Fin}} ->
            Parent ! {sent_quic, StreamId, Data, Fin},
            gen_statem:reply(From, ok),
            fake_quic_loop(Parent);
        _ ->
            fake_quic_loop(Parent)
    end.

start_fake_h3(QuicConn) ->
    spawn_link(fun() -> fake_h3_loop(QuicConn) end).

fake_h3_loop(QuicConn) ->
    receive
        stop ->
            ok;
        {'$gen_call', From, get_quic_conn} ->
            gen_statem:reply(From, QuicConn),
            fake_h3_loop(QuicConn);
        {'$gen_call', From, get_peer_settings} ->
            gen_statem:reply(From, #{}),
            fake_h3_loop(QuicConn);
        {'$gen_cast', close} ->
            ok;
        _ ->
            fake_h3_loop(QuicConn)
    end.

collect_sent(StreamId, 0, Acc) ->
    {StreamId, lists:reverse(Acc)};
collect_sent(StreamId, N, Acc) ->
    receive
        {sent_quic, StreamId, Data, _Fin} ->
            collect_sent(StreamId, N - 1, [Data | Acc])
    after 1000 ->
        error({timeout_waiting_sent, N, length(Acc)})
    end.

collect_received(StreamId, 0, Acc) ->
    {StreamId, lists:reverse(Acc)};
collect_received(StreamId, N, Acc) ->
    receive
        {received_stream, StreamId, Data} ->
            collect_received(StreamId, N - 1, [Data | Acc])
    after 1000 ->
        error({timeout_waiting_received, N, length(Acc)})
    end.

%% On HTTP/3, QUIC handles stream flow control natively (there are no
%% WT_MAX_STREAM_DATA capsules). Sending and receiving > 64 KiB on a single
%% stream must forward every chunk without stalling at the 65,536-byte h2
%% initial stream window.
h3_stream_exceeds_64kb_without_stalling_test() ->
    QuicConn = start_fake_quic(self()),
    H3Conn = start_fake_h3(QuicConn),
    H3State = webtransport_h3:new(H3Conn, 0),
    {ok, Session} = webtransport_session:start_link(
        h3,
        H3State,
        ?MODULE,
        #{is_server => true, handler_opts => #{parent => self()}}
    ),

    StreamId = 8,
    ok = webtransport_session:handle_stream_opened(Session, StreamId, bidi),

    ChunkSize = 8192,
    Count = 16, %% 128 KiB total (> 2x the 64 KiB h2 default stream window)
    Chunks = [binary:copy(<<I>>, ChunkSize) || I <- lists:seq(1, Count)],

    lists:foreach(
        fun(Chunk) ->
            ?assertEqual(ok, webtransport_session:send(Session, StreamId, Chunk, false))
        end,
        Chunks
    ),
    {StreamId, SentChunks} = collect_sent(StreamId, Count, []),
    ?assertEqual(iolist_to_binary(Chunks), iolist_to_binary(SentChunks)),

    lists:foreach(
        fun(Chunk) ->
            ok = webtransport_session:handle_stream_data(Session, StreamId, Chunk, false)
        end,
        Chunks
    ),
    {StreamId, RecvChunks} = collect_received(StreamId, Count, []),
    ?assertEqual(iolist_to_binary(Chunks), iolist_to_binary(RecvChunks)),

    gen_statem:stop(Session),
    H3Conn ! stop,
    QuicConn ! stop.
